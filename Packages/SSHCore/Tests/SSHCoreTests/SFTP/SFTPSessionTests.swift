import Foundation
import NIOCore
@testable import SSHCore
import XCTest

final class SFTPSessionTests: XCTestCase {
    func testInitializeSendsInitAndRequiresVersion3() async throws {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)

        async let initialized: Void = session.initialize()
        let sent = try await writer.nextPacket()
        guard case .initialize(let version) = sent else {
            return XCTFail("Expected INIT")
        }
        XCTAssertEqual(version, 3)

        await session.receive(.version(version: 3))
        try await initialized
    }

    func testOpenReturnsHandleResponse() async throws {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)

        async let handle = session.open(path: "/tmp/file", flags: [.read])
        let sent = try await writer.nextPacket()
        guard case .open(let id, let path, let flags, _) = sent else {
            return XCTFail("Expected OPEN")
        }
        XCTAssertEqual(path, "/tmp/file")
        XCTAssertEqual(flags, [.read])

        await session.receive(.handle(requestID: id, handle: Data([1, 2, 3])))
        let openedHandle = try await handle
        XCTAssertEqual(openedHandle, Data([1, 2, 3]))
    }

    func testStatusFailureMapsToError() async throws {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)

        async let result = session.stat(path: "/missing")
        let sent = try await writer.nextPacket()
        guard case .stat(let id, _) = sent else {
            return XCTFail("Expected STAT")
        }

        await session.receive(.status(requestID: id, code: .noSuchFile, message: "missing", language: ""))

        do {
            _ = try await result
            XCTFail("Expected noSuchFile")
        } catch SFTPError.noSuchFile(let path) {
            XCTAssertEqual(path, "/missing")
        }
    }

    func testListDirectoryReadsUntilEOFAndClosesHandle() async throws {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)

        async let result = session.listDirectory(path: "/srv/app")

        let open = try await writer.nextPacket()
        guard case .opendir(let openID, let openPath) = open else {
            return XCTFail("Expected OPENDIR")
        }
        XCTAssertEqual(openPath, "/srv/app")
        await session.receive(.handle(requestID: openID, handle: Data([9])))

        let firstRead = try await writer.nextPacket()
        guard case .readdir(let firstReadID, let handle) = firstRead else {
            return XCTFail("Expected READDIR")
        }
        XCTAssertEqual(handle, Data([9]))
        await session.receive(.name(requestID: firstReadID, items: [
            SFTPNameItem(filename: "app.log", longname: "-rw-r--r-- app.log", attrs: .init(size: 10, permissions: 0o100644))
        ]))

        let secondRead = try await writer.nextPacket()
        guard case .readdir(let secondReadID, _) = secondRead else {
            return XCTFail("Expected second READDIR")
        }
        await session.receive(.status(requestID: secondReadID, code: .eof, message: "", language: ""))

        let close = try await writer.nextPacket()
        guard case .close(let closeID, let closeHandle) = close else {
            return XCTFail("Expected CLOSE")
        }
        XCTAssertEqual(closeHandle, Data([9]))
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        let items = try await result
        XCTAssertEqual(items.map(\.filename), ["app.log"])
    }

    func testCreateAndRemoveDirectorySendSFTPOps() async throws {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)

        async let created: Void = session.createDirectory(path: "/srv/app/new")
        let mkdir = try await writer.nextPacket()
        guard case .mkdir(let mkdirID, let mkdirPath, _) = mkdir else {
            return XCTFail("Expected MKDIR")
        }
        XCTAssertEqual(mkdirPath, "/srv/app/new")
        await session.receive(.status(requestID: mkdirID, code: .ok, message: "", language: ""))
        try await created

        async let removed: Void = session.removeDirectory(path: "/srv/app/new")
        let rmdir = try await writer.nextPacket()
        guard case .rmdir(let rmdirID, let rmdirPath) = rmdir else {
            return XCTFail("Expected RMDIR")
        }
        XCTAssertEqual(rmdirPath, "/srv/app/new")
        await session.receive(.status(requestID: rmdirID, code: .ok, message: "", language: ""))
        try await removed
    }

    func testCancellingPendingRequestResumesWithCancellation() async throws {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)

        let task = Task {
            try await session.stat(path: "/slow")
        }
        let sent = try await writer.nextPacket()
        guard case .stat = sent else {
            return XCTFail("Expected STAT")
        }

        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // expected
        }
    }

    func testCloseRunsCloseHandlerOnlyOnce() async {
        let writer = MockSFTPWriter()
        let closeCounter = CloseCounter()
        let session = SFTPSession(writer: writer) {
            await closeCounter.increment()
        }

        await session.close()
        await session.close()

        let count = await closeCounter.count
        XCTAssertEqual(count, 1)
    }
}

private actor MockSFTPWriter: SFTPWriter {
    private var packets: [SFTPPacket] = []
    private var waiters: [CheckedContinuation<SFTPPacket, Error>] = []

    func write(_ packet: SFTPPacket) async throws {
        if waiters.isEmpty {
            packets.append(packet)
        } else {
            waiters.removeFirst().resume(returning: packet)
        }
    }

    func nextPacket() async throws -> SFTPPacket {
        if !packets.isEmpty {
            return packets.removeFirst()
        }
        return try await withCheckedThrowingContinuation { continuation in
            waiters.append(continuation)
        }
    }
}

private actor CloseCounter {
    private(set) var count = 0

    func increment() {
        count += 1
    }
}
