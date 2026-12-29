import Foundation
import SSHCore
import XCTest
@testable import Termex

/// The class that joins SFTP, the hash command and the rename. The server is
/// in memory; its requests and the commands go into one log, in their order.
final class LiveTransferBackendTests: XCTestCase {
    private let log = EventLog()
    private var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-backend-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testUploadIsCheckedBeforeItReplacesTheOriginal() async throws {
        let local = try makeFile("new.txt", "new text")
        let server = MemorySFTPServer(files: ["/srv/app.conf": .init("old")], log: log)
        let executor = ScriptedExecutor(log: log, answer: .digest(try DemoServer.sha256Hex(ofFileAt: local)))

        let result = try await upload(local, over: "/srv/app.conf", on: server, executor: executor)

        XCTAssertEqual(result.verification, .verified)
        let files = await server.contents
        XCTAssertEqual(files, ["/srv/app.conf": "new text"])
        let hashed = try XCTUnwrap(log.events.firstIndex(of: "command"))
        let renamed = try XCTUnwrap(log.events.firstIndex { $0.hasPrefix("rename") })
        XCTAssertLessThan(hashed, renamed)
        XCTAssertTrue(executor.commands.first?.contains("'/srv/.part'") == true, "the staged file is the one to check")
        XCTAssertEqual(executor.timeouts, [IntegrityVerifier.timeout(forSizeBytes: 8)])
    }

    func testUploadThatArrivedDamagedLeavesTheOriginalAlone() async throws {
        let local = try makeFile("new.txt", "new text")
        let server = MemorySFTPServer(files: ["/srv/app.conf": .init("old")], log: log)
        let executor = ScriptedExecutor(log: log, answer: .digest(String(repeating: "0", count: 64)))

        do {
            _ = try await upload(local, over: "/srv/app.conf", on: server, executor: executor)
            XCTFail("A damaged upload was accepted")
        } catch {
            XCTAssertTrue(error is TransferIntegrityMismatch, "\(error)")
        }

        let files = await server.contents
        XCTAssertEqual(files["/srv/app.conf"], "old")
        XCTAssertFalse(log.events.contains { $0.hasPrefix("rename") })
    }

    func testUploadWhoseCheckTimesOutIsKeptAsUnverified() async throws {
        let local = try makeFile("new.txt", "new text")
        let server = MemorySFTPServer(files: [:], log: log)
        let executor = ScriptedExecutor(log: log, answer: .failure(SSHCoreError.timeout))

        let result = try await upload(local, over: nil, on: server, executor: executor)

        XCTAssertEqual(result.verification, .toolUnavailable)
        let files = await server.contents
        XCTAssertEqual(files, ["/srv/app.conf": "new text"])
    }

    func testLostConnectionDuringAnUploadSurfacesAsSuch() async throws {
        let local = try makeFile("new.txt", "new text")
        let server = MemorySFTPServer(files: [:], losesConnectionOnWrite: true, log: log)
        let executor = ScriptedExecutor(log: log, answer: .digest(""))

        do {
            _ = try await upload(local, over: nil, on: server, executor: executor)
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? SFTPError, .connectionLost)
        }
        XCTAssertTrue(executor.commands.isEmpty)
    }

    func testDownloadGoesOnOnlyWhileTheRemoteFileIsTheSame() async throws {
        for (time, expectedOffset) in [(UInt32(100), UInt64(3)), (UInt32(200), UInt64(0))] {
            let server = MemorySFTPServer(files: ["/srv/log": .init("abcdef", mtime: time)], log: log)
            let partial = try makeFile("partial-\(time)", "abc")
            PartialDownloadFingerprint.tag(partial, size: 6, modifiedTime: 100)
            let backend = await makeBackend(server, ScriptedExecutor(log: log, answer: .digest("")))

            let staged = try await backend.stageDownloadFile(
                remote: "/srv/log", temporaryLocal: partial, resumeOffset: 3, progress: { _, _ in }
            )

            XCTAssertEqual(staged.resumedOffset, expectedOffset)
            XCTAssertEqual(try String(contentsOf: partial, encoding: .utf8), "abcdef")
            XCTAssertEqual(staged.localHash, try DemoServer.sha256Hex(ofFileAt: partial))
            XCTAssertEqual(PartialDownloadFingerprint.read(at: partial), RemoteFileMetadata(size: 6, modifiedTime: time))
        }
    }

    func testCheckOfADownloadGetsTheTimeThatItsSizeNeeds() async throws {
        let size: UInt64 = 5 * 1024 * 1024 * 1024
        let digest = String(repeating: "ab", count: 32)
        let server = MemorySFTPServer(files: ["/srv/disk.img": .init("", reportedSize: size)], log: log)
        let executor = ScriptedExecutor(log: log, answer: .digest(digest))
        let backend = await makeBackend(server, executor)

        let outcome = try await backend.verify(remotePath: "/srv/disk.img", expectedLocalHex: digest)
        let start = try await backend.verifyStart(of: "/srv/disk.img", length: size, expectedLocalHex: digest)

        XCTAssertEqual([outcome, start], [.verified, .verified])
        let expected = IntegrityVerifier.timeout(forSizeBytes: size)
        XCTAssertGreaterThan(expected, 15)
        XCTAssertEqual(executor.timeouts, [expected, expected])
    }

    func testMissingFileIsAnAnswerAndNotAnError() async throws {
        let server = MemorySFTPServer(files: ["/srv/here": .init("x")], log: log)
        let backend = await makeBackend(server, ScriptedExecutor(log: log, answer: .digest("")))

        let here = try await backend.remoteExists("/srv/here")
        let gone = try await backend.remoteExists("/srv/gone")
        let metadata = try await backend.remoteFileMetadata("/srv/gone")
        let removed = await backend.removeLeftover("/srv/gone")

        XCTAssertTrue(here)
        XCTAssertFalse(gone)
        XCTAssertNil(metadata)
        XCTAssertTrue(removed)
    }

    func testMemoryServerAndSessionAreReleasedAfterReplying() async throws {
        weak var retainedServer: MemorySFTPServer?
        weak var retainedSession: SFTPSession?
        do {
            let server = MemorySFTPServer(files: ["/srv/here": .init("example")], log: log)
            let session = await server.openSession()
            let executor = ScriptedExecutor(log: log, answer: .digest(""))
            let backend = LiveTransferBackend(commandExecutor: executor, openSession: { session })
            retainedServer = server
            retainedSession = session

            let found = try await backend.remoteExists("/srv/here")
            XCTAssertTrue(found)
            await backend.close()
        }
        for _ in 0..<100 where retainedServer != nil || retainedSession != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(retainedServer)
        XCTAssertNil(retainedSession)
    }

    func testSampleServerIsNeverDialled() async {
        let backend = LiveTransferBackend(context: TransferConnectionContext(
            host: SSHHost(hostname: DemoSamples.stagingHostname, username: "demo"),
            auth: .none,
            proxyHops: [],
            forwardAgent: false,
            agentProvider: nil,
            keepAliveInterval: nil
        ))
        do {
            _ = try await backend.homeDirectory()
            XCTFail("Expected a refusal")
        } catch {
            XCTAssertEqual(String(describing: error), DemoSamples.liveConnectionBlockedMessage)
        }
    }

    private func upload(
        _ local: URL,
        over existing: String?,
        on server: MemorySFTPServer,
        executor: ScriptedExecutor
    ) async throws -> UploadTransferResult {
        try await makeBackend(server, executor).uploadFile(
            local: local,
            remoteFinal: existing ?? "/srv/app.conf",
            temporaryRemote: "/srv/.part",
            resumeOffset: 0,
            overwrite: existing != nil,
            progress: { _, _ in }
        )
    }

    private func makeBackend(_ server: MemorySFTPServer, _ executor: ScriptedExecutor) async -> LiveTransferBackend {
        let session = await server.openSession()
        return LiveTransferBackend(commandExecutor: executor, openSession: { session })
    }

    private func makeFile(_ name: String, _ text: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }
}

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var events: [String] { lock.withLock { stored } }
    func append(_ event: String) { lock.withLock { stored.append(event) } }
}

private final class ScriptedExecutor: RemoteCommandExecuting, @unchecked Sendable {
    enum Answer {
        case digest(String)
        case failure(any Error)
    }

    private let log: EventLog
    private let answer: Answer
    private let lock = NSLock()
    private var calls: [(command: String, timeout: TimeInterval)] = []

    var commands: [String] { lock.withLock { calls.map(\.command) } }
    var timeouts: [TimeInterval] { lock.withLock { calls.map(\.timeout) } }

    init(log: EventLog, answer: Answer) {
        self.log = log
        self.answer = answer
    }

    func execute(_ command: String) async throws -> RemoteCommandResult {
        try await execute(command, timeout: 0)
    }

    func execute(_ command: String, timeout: TimeInterval) async throws -> RemoteCommandResult {
        lock.withLock { calls.append((command, timeout)) }
        log.append("command")
        switch answer {
        case .digest(let digest):
            return RemoteCommandResult(stdout: Data("\(digest)  file\n".utf8), stderr: Data(), exitStatus: 0)
        case .failure(let error):
            throw error
        }
    }
}

/// Answers each request by itself. RENAME refuses an existing target, as SFTP
/// version 3 says.
private actor MemorySFTPServer: SFTPWriter {
    struct File: Sendable {
        var data: Data
        var mtime: UInt32
        var reportedSize: UInt64?

        init(_ text: String, mtime: UInt32 = 100, reportedSize: UInt64? = nil) {
            data = Data(text.utf8)
            self.mtime = mtime
            self.reportedSize = reportedSize
        }
    }

    private var files: [String: File]
    private var handles: [Data: String] = [:]
    private var nextHandle: UInt32 = 0
    private let losesConnectionOnWrite: Bool
    private let log: EventLog
    private weak var session: SFTPSession?

    var contents: [String: String] { files.mapValues { String(decoding: $0.data, as: UTF8.self) } }

    init(files: [String: File], losesConnectionOnWrite: Bool = false, log: EventLog) {
        self.files = files
        self.losesConnectionOnWrite = losesConnectionOnWrite
        self.log = log
    }

    func openSession() -> SFTPSession {
        let session = SFTPSession(writer: self)
        self.session = session
        return session
    }

    func write(_ packet: SFTPPacket) async throws {
        let reply = answer(packet)
        await session?.receive(reply)
    }

    private func answer(_ packet: SFTPPacket) -> SFTPPacket {
        func status(_ id: UInt32, _ code: SFTPStatusCode) -> SFTPPacket {
            .status(requestID: id, code: code, message: "", language: "")
        }
        func attributes(_ id: UInt32, _ path: String?) -> SFTPPacket {
            guard let path, let file = files[path] else { return status(id, .noSuchFile) }
            return .attrs(requestID: id, attrs: SFTPFileAttributes(
                size: file.reportedSize ?? UInt64(file.data.count), permissions: 0o100644, mtime: file.mtime
            ))
        }

        switch packet {
        case .stat(let id, let path), .lstat(let id, let path):
            return attributes(id, path)
        case .fstat(let id, let handle):
            return attributes(id, handles[handle])
        case .open(let id, let path, let flags, _):
            if flags.contains(.create) {
                if flags.contains(.truncate) || files[path] == nil { files[path] = File("") }
            } else if files[path] == nil {
                return status(id, .noSuchFile)
            }
            nextHandle += 1
            let handle = withUnsafeBytes(of: nextHandle) { Data($0) }
            handles[handle] = path
            return .handle(requestID: id, handle: handle)
        case .close(let id, let handle):
            return status(id, handles.removeValue(forKey: handle) == nil ? .failure : .ok)
        case .read(let id, let handle, let offset, let length):
            guard let path = handles[handle], let file = files[path] else { return status(id, .failure) }
            guard offset < UInt64(file.data.count) else { return status(id, .eof) }
            return .data(requestID: id, data: Data(file.data.dropFirst(Int(offset)).prefix(Int(length))))
        case .write(let id, let handle, let offset, let data):
            guard !losesConnectionOnWrite else { return status(id, .connectionLost) }
            guard let path = handles[handle], let file = files[path] else { return status(id, .failure) }
            files[path]?.data = Data(file.data.prefix(Int(offset))) + data
            return status(id, .ok)
        case .rename(let id, let oldPath, let newPath):
            log.append("rename \(oldPath)")
            guard files[newPath] == nil else { return status(id, .failure) }
            guard let file = files.removeValue(forKey: oldPath) else { return status(id, .noSuchFile) }
            files[newPath] = file
            return status(id, .ok)
        case .remove(let id, let path):
            return status(id, files.removeValue(forKey: path) == nil ? .noSuchFile : .ok)
        case .setstat(let id, _, _), .opendir(let id, _), .readdir(let id, _), .realpath(let id, _),
             .mkdir(let id, _, _), .rmdir(let id, _), .extended(let id, _, _):
            return status(id, .operationUnsupported)
        case .initialize, .version, .status, .handle, .data, .name, .attrs:
            return .version(version: 3)
        }
    }
}
