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

        await session.receive(.version(version: 3, extensions: [:]))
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

    func testCancellingInitializePropagatesCancellation() async throws {
        let writer = SlowCancellableWriter()
        let session = SFTPSession(writer: writer)

        // Observe the parent task's outcome via an actor box rather than
        // awaiting `task.value` — `task.value` does not honor the awaiter's
        // cancellation, which means a pre-fix hang would leak forever and
        // wedge the test process. The box decouples outcome observation
        // from the parent task's completion.
        let outcome = InitializeOutcomeBox()
        let task = Task {
            do {
                try await session.initialize()
                await outcome.set(.completed)
            } catch is CancellationError {
                await outcome.set(.cancelled)
            } catch {
                await outcome.set(.otherError)
            }
        }
        _ = task

        await writer.waitUntilWriteStarted()
        task.cancel()

        // Poll for the parent task's outcome with a 2 s deadline. Pre-fix the
        // continuation is unguarded so cancellation never resumes it — the
        // outcome stays .pending until the cleanup `session.fail(...)` below
        // forces the resume. That is the failing signal we assert against.
        let outcomeDeadline = Date().addingTimeInterval(2.0)
        while Date() < outcomeDeadline {
            if await outcome.value != .pending { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let observed = await outcome.value

        // Cleanup: ensure the parent Task drains pre-fix so the test process
        // exits cleanly even when the assertion fails.
        await session.fail(SFTPError.channelClosed)

        XCTAssertEqual(
            observed, .cancelled,
            "initialize() must throw CancellationError when parent task is cancelled — currently the unguarded continuation hangs."
        )

        // Poll for inner-write cancellation propagation.
        let writerDeadline = Date().addingTimeInterval(2.0)
        while Date() < writerDeadline {
            if await writer.writeWasCancelled { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let writerCancelled = await writer.writeWasCancelled
        XCTAssertTrue(
            writerCancelled,
            "Inner write Task in initialize() must propagate cancellation to writer.write(_:)."
        )
    }

    func testCancellingRequestPropagatesCancellationToWriter() async throws {
        let writer = SlowCancellableWriter()
        let session = SFTPSession(writer: writer)

        let task = Task {
            try await session.stat(path: "/slow")
        }

        // Block until writer.write(_:) is actually executing inside its inner Task.
        await writer.waitUntilWriteStarted()

        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // continuation resumed — required, but not sufficient.
        }

        // Poll up to 2 s for cancellation to propagate to the writer. Without
        // structured cancellation, the orphan write Task keeps sleeping past
        // the budget and the request still flushes to the SFTP server.
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if await writer.writeWasCancelled { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        let cancelled = await writer.writeWasCancelled
        XCTAssertTrue(
            cancelled,
            "Inner write Task must propagate cancellation; otherwise the SFTP request still flushes to the server after the user cancelled."
        )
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

private actor InitializeOutcomeBox {
    enum Outcome: Equatable {
        case pending
        case completed
        case cancelled
        case otherError
    }
    private(set) var value: Outcome = .pending
    func set(_ v: Outcome) { value = v }
}

private actor SlowCancellableWriter: SFTPWriter {
    private(set) var writeWasCancelled = false
    private var startContinuation: CheckedContinuation<Void, Never>?
    private var started = false

    func write(_ packet: SFTPPacket) async throws {
        signalStarted()
        do {
            // 1 s upper bound so the test self-heals even when no cancellation
            // arrives — keeps post-test fallout small without masking the bug.
            try await Task.sleep(nanoseconds: 1_000_000_000)
        } catch is CancellationError {
            writeWasCancelled = true
            throw CancellationError()
        }
    }

    private func signalStarted() {
        started = true
        startContinuation?.resume()
        startContinuation = nil
    }

    func waitUntilWriteStarted() async {
        if started { return }
        await withCheckedContinuation { continuation in
            startContinuation = continuation
        }
    }
}
