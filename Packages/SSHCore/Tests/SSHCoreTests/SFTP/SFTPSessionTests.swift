import Foundation
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
@testable import SSHCore
import XCTest

final class SFTPSessionTests: XCTestCase {
    func testCancelledChannelWriterQueuesNoPacket() async throws {
        let channel = NIOAsyncTestingChannel()
        let writer = SFTPChannelWriter(channel: channel)
        let (permission, release) = AsyncStream<Void>.makeStream()
        let writing = Task {
            for await _ in permission {}
            try await writer.write(.initialize(version: 3))
        }
        writing.cancel()
        release.finish()
        do {
            try await writing.value
            XCTFail("The cancelled write succeeded")
        } catch is CancellationError {}
        let cancelledPacket = try await channel.readOutbound(as: SSHChannelData.self)
        XCTAssertNil(cancelledPacket)

        try await writer.write(.initialize(version: 3))
        let packet = try await channel.readOutbound(as: SSHChannelData.self)
        XCTAssertNotNil(packet)
        let extraPacket = try await channel.readOutbound(as: SSHChannelData.self)
        XCTAssertNil(extraPacket)
        _ = try await channel.finish(acceptAlreadyClosed: true)
    }

    func testInitializeSendsInitAndRequiresVersion3() async throws {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)
        endWithTest(session)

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
        endWithTest(session)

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

    /// What `endWithTest` relies on: closing the session ends the work that a failed test left waiting.
    func testClosingTheSessionEndsARequestThatNobodyAnswers() async throws {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)
        let task = Task { _ = try await session.stat(path: "/tmp") }
        _ = try await writer.nextPacket()

        await session.close()

        let ended = expectation(description: "the request ends")
        Task {
            if case .success = await task.result { XCTFail("Nobody answered") }
            ended.fulfill()
        }
        await fulfillment(of: [ended], timeout: 2)
    }

    func testStatusFailureMapsToError() async throws {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)
        endWithTest(session)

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
        endWithTest(session)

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

    /// A large folder is read with several requests at once, and the handle is
    /// closed only after all of them were answered.
    func testListDirectoryKeepsRequestsOutstandingAndClosesAfterTheLastReply() async throws {
        let (session, writer, task, third, fourth) = try await startPipelinedListing()
        await session.receive(.status(requestID: fourth, code: .eof, message: "", language: ""))
        try await Task.sleep(nanoseconds: 50_000_000)
        let early = await writer.queuedPacketCount
        XCTAssertEqual(early, 0, "The handle was closed while a request was unanswered")
        await session.receive(.name(requestID: third, items: [SFTPNameItem(filename: "c", longname: "", attrs: .empty)]))

        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
        let names = try await task.value.map(\.filename)
        XCTAssertEqual(names, ["a", "b", "c"])
    }

    func testListDirectoryJudgesErrorsBeforeAndAfterEOFByRequestOrder() async throws {
        let replyOrders = [
            (failureRequestedFirst: true, eofAnsweredFirst: true),
            (failureRequestedFirst: true, eofAnsweredFirst: false),
            (failureRequestedFirst: false, eofAnsweredFirst: true),
            (failureRequestedFirst: false, eofAnsweredFirst: false),
        ]
        for order in replyOrders {
            let (session, writer, task, third, fourth) = try await startPipelinedListing()
            let failureID = order.failureRequestedFirst ? third : fourth
            let eofID = order.failureRequestedFirst ? fourth : third
            let failure = SFTPPacket.status(requestID: failureID, code: .permissionDenied, message: "", language: "")
            let eof = SFTPPacket.status(requestID: eofID, code: .eof, message: "", language: "")
            for reply in order.eofAnsweredFirst ? [eof, failure] : [failure, eof] {
                await session.receive(reply)
            }

            guard case .close(let closeID, let handle) = try await writer.nextPacket() else {
                return XCTFail("Expected CLOSE after the outstanding reads")
            }
            XCTAssertEqual(handle, Data([9]))
            await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
            let result = await task.result
            if order.failureRequestedFirst {
                XCTAssertThrowsError(try result.get(), "\(order)") {
                    XCTAssertEqual($0 as? SFTPError, .permissionDenied(path: nil))
                }
            } else {
                XCTAssertEqual(try result.get().map(\.filename), ["a", "b"], "\(order)")
            }
        }
    }

    func testCancellingAListingWhileDrainingAfterEOFClosesItsHandle() async throws {
        let (session, writer, task, _, fourth) = try await startPipelinedListing()
        await session.receive(.status(requestID: fourth, code: .eof, message: "", language: ""))
        task.cancel()

        guard case .close(let closeID, let handle) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE after cancellation with another read outstanding")
        }
        XCTAssertEqual(handle, Data([9]))
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
    }

    func testCancelledListingClosesItsHandle() async throws {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)
        endWithTest(session)
        let task = Task { try await session.listDirectory(path: "/big") }
        try await answerOpenDirectory(session, writer: writer)
        _ = try await nextReadDirectory(writer)

        task.cancel()

        guard case .close(let closeID, let handle) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE after the cancellation")
        }
        XCTAssertEqual(handle, Data([9]))
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    /// The reply to a cancelled OPEN can already be on its way.
    func testHandleThatArrivesAfterCancellationIsClosed() async throws {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)
        endWithTest(session)
        let task = Task { try await session.openHandle(path: "/file", flags: [.read]) }
        guard case .open(let openID, _, _, _) = try await writer.nextPacket() else {
            return XCTFail("Expected OPEN")
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}

        await session.receive(.handle(requestID: openID, handle: Data([5])))

        guard case .close(let closeID, let handle) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE of the late handle")
        }
        XCTAssertEqual(handle, Data([5]))
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
    }

    private func answerOpenDirectory(_ session: SFTPSession, writer: MockSFTPWriter) async throws {
        let packet = try await writer.nextPacket()
        guard case .opendir(let id, _) = packet else {
            XCTFail("Expected OPENDIR, got \(packet)")
            throw CancellationError()
        }
        await session.receive(.handle(requestID: id, handle: Data([9])))
    }

    private func nextReadDirectory(_ writer: MockSFTPWriter) async throws -> UInt32 {
        let packet = try await writer.nextPacket()
        guard case .readdir(let id, _) = packet else {
            XCTFail("Expected READDIR, got \(packet)")
            throw CancellationError()
        }
        return id
    }

    private func startPipelinedListing() async throws -> (
        session: SFTPSession,
        writer: MockSFTPWriter,
        task: Task<[SFTPNameItem], Error>,
        third: UInt32,
        fourth: UInt32
    ) {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)
        endWithTest(session)
        let task = Task { try await session.listDirectory(path: "/big") }
        try await answerOpenDirectory(session, writer: writer)
        for name in ["a", "b"] {
            let id = try await nextReadDirectory(writer)
            await session.receive(.name(requestID: id, items: [SFTPNameItem(filename: name, longname: "", attrs: .empty)]))
        }
        let third = try await nextReadDirectory(writer)
        let fourth = try await nextReadDirectory(writer)
        return (session, writer, task, third, fourth)
    }

    func testCreateAndRemoveDirectorySendSFTPOps() async throws {
        let writer = MockSFTPWriter()
        let session = SFTPSession(writer: writer)
        endWithTest(session)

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
        endWithTest(session)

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

    /// The lease on the connection must go back even when the server never
    /// confirms that the channel is closed.
    func testCloseDoesNotWaitForTheServer() async throws {
        let channel = NIOAsyncTestingChannel()
        let server = UnansweredClose()
        try await channel.pipeline.addHandler(server)
        try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22))
        let closeCounter = CloseCounter()
        let session = SFTPSession(writer: MockSFTPWriter(), channel: channel) {
            await closeCounter.increment()
        }

        let closing = Task { await session.close() }
        let deadline = Date().addingTimeInterval(2)
        while await closeCounter.count == 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let released = await closeCounter.count
        XCTAssertEqual(released, 1)

        try await channel.testingEventLoop.executeInContext { server.answer() }
        await closing.value
        _ = try? await channel.finish(acceptAlreadyClosed: true)
    }

    func testCancellingInitializePropagatesCancellation() async throws {
        let writer = SlowCancellableWriter()
        let session = SFTPSession(writer: writer)
        endWithTest(session)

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

        try await writer.waitUntilWriteStarted()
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
        endWithTest(session)

        let task = Task {
            try await session.stat(path: "/slow")
        }

        // Block until writer.write(_:) is actually executing inside its inner Task.
        try await writer.waitUntilWriteStarted()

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
    private let queue = SFTPPacketQueue()

    func write(_ packet: SFTPPacket) async throws {
        await queue.append(packet)
    }

    var queuedPacketCount: Int { get async { await queue.count } }

    func nextPacket() async throws -> SFTPPacket {
        try await queue.next()
    }
}

/// Holds back every close until `answer()`.
private final class UnansweredClose: ChannelOutboundHandler, @unchecked Sendable {
    typealias OutboundIn = Any
    private var context: ChannelHandlerContext?
    private var held: [EventLoopPromise<Void>] = []
    private var answers = false

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
    }

    func close(context: ChannelHandlerContext, mode: CloseMode, promise: EventLoopPromise<Void>?) {
        guard !answers else {
            context.close(mode: mode, promise: promise)
            return
        }
        if let promise { held.append(promise) }
    }

    func answer() {
        answers = true
        let promises = held
        held = []
        context?.close(mode: .all, promise: nil)
        promises.forEach { $0.succeed(()) }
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
    private var started = false

    func write(_ packet: SFTPPacket) async throws {
        started = true
        do {
            // 1 s upper bound so the test self-heals even when no cancellation
            // arrives — keeps post-test fallout small without masking the bug.
            try await Task.sleep(nanoseconds: 1_000_000_000)
        } catch is CancellationError {
            writeWasCancelled = true
            throw CancellationError()
        }
    }

    /// Fails after 5 seconds, or when the test is cancelled.
    func waitUntilWriteStarted() async throws {
        let end = Date().addingTimeInterval(5)
        while !started {
            guard Date() < end else { throw WriteNotStarted() }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private struct WriteNotStarted: LocalizedError {
        var errorDescription: String? { "The client did not write its request within 5 s." }
    }
}
