import Foundation
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
@testable import SSHCore
import XCTest

final class SSHSessionHandlerTests: XCTestCase {
    func testExitStatusAboveInt32MaxIsAccepted() throws {
        let result = ResultBox<SSHExecResult>()
        let channel = EmbeddedChannel(
            handler: ExecCollectingHandler(command: "true", requestAgentForwarding: false) { result.set($0) }
        )
        try channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22)).wait()

        channel.pipeline.fireUserInboundEventTriggered(SSHChannelRequestEvent.ExitStatus(exitStatus: 0xC000_0005))
        _ = try channel.finish()

        let status = try XCTUnwrap(result.value).get().exitStatus
        XCTAssertEqual(status, Int32(bitPattern: 0xC000_0005))
    }

    func testACommandThatPrintsWithoutEndIsStopped() throws {
        let result = ResultBox<SSHExecResult>()
        let channel = EmbeddedChannel(
            handler: ExecCollectingHandler(command: "yes", requestAgentForwarding: false) { result.set($0) }
        )
        try channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22)).wait()
        let half = ByteBuffer(repeating: 0x79, count: ExecCollectingHandler.maximumOutputBytes / 2)

        try channel.writeInbound(SSHChannelData(type: .channel, data: .byteBuffer(half)))
        try channel.writeInbound(SSHChannelData(type: .stdErr, data: .byteBuffer(half)))
        XCTAssertNil(result.value, "output up to the limit is accepted")
        try channel.writeInbound(SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(string: "y"))))

        XCTAssertThrowsError(try XCTUnwrap(result.value).get()) {
            XCTAssertTrue($0 is SSHCommandOutputTooLargeError)
        }
        XCTAssertFalse(channel.isActive, "the command must be stopped")
        _ = try? channel.finish(acceptAlreadyClosed: true)
    }

    /// A terminal that falls behind stops the reads of its own channel until it has caught up.
    func testShellReadsOnlyWhileTheTerminalKeepsUp() async throws {
        let queue = ShellOutputQueue()
        let reads = ReadCounter()
        let channel = NIOAsyncTestingChannel()
        try await channel.pipeline.addHandler(reads)
        try await channel.pipeline.addHandler(ShellChannelHandler(
            output: queue,
            terminal: "xterm-256color",
            initialColumns: 80,
            initialRows: 24,
            requestAgentForwarding: false
        ))
        try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22))
        let atStart = reads.count
        XCTAssertGreaterThan(atStart, 0, "the first read must be asked for")

        try await channel.writeInbound(shellOutput(count: 1))
        XCTAssertEqual(reads.count, atStart + 1)
        try await channel.writeInbound(shellOutput(count: ShellOutputQueue.limit))
        XCTAssertEqual(reads.count, atStart + 1, "nothing more may be read while the queue is full")

        let first = await queue.next()
        XCTAssertEqual(first?.count, 1)
        XCTAssertEqual(reads.count, atStart + 1)
        let second = await queue.next()
        XCTAssertEqual(second?.count, ShellOutputQueue.limit)
        let resumed = try await eventually { reads.count == atStart + 2 }
        XCTAssertTrue(resumed, "reading must go on once the terminal has caught up")
        _ = try? await channel.finish(acceptAlreadyClosed: true)
    }

    func testOutputBeforeTheEndIsStillDelivered() async {
        let queue = ShellOutputQueue()
        queue.append([1])
        queue.append([2])
        queue.finish(.exited(status: 0))
        queue.append([3])
        queue.finish(.connectionLost)

        var received: [[UInt8]] = []
        while let bytes = await queue.next() {
            received.append(bytes)
        }
        XCTAssertEqual(received, [[1], [2]])
        XCTAssertEqual(queue.end, .exited(status: 0), "only the first end counts")
    }

    /// A cancelled reader must return, and the channel must not stay blocked.
    func testACancelledReaderLetsGo() async throws {
        let channel = NIOAsyncTestingChannel()
        try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22))
        let queue = ShellOutputQueue()
        let shell = SSHShellSession(channel: channel, output: queue)
        let reader = Task {
            for await _ in shell.output {}
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        reader.cancel()
        await reader.value

        queue.append([UInt8](repeating: 0, count: ShellOutputQueue.limit * 2))
        XCTAssertTrue(queue.mayRead(orResumeWith: {}))
        await shell.close()
        _ = try? await channel.finish(acceptAlreadyClosed: true)
    }

    private func shellOutput(count: Int) -> SSHChannelData {
        SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(repeating: 0x61, count: count)))
    }

    func testStandardErrorInsideASplitPacketIsNotReadAsSFTP() async throws {
        let writer = InitializeWatcher()
        let opened = ResultBox<SFTPSession>()
        let channel = NIOAsyncTestingChannel()
        try await channel.pipeline.addHandler(SFTPChannelHandler(session: SFTPSession(writer: writer)) { opened.set($0) })
        try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22))
        channel.pipeline.fireUserInboundEventTriggered(ChannelSuccessEvent())
        let started = try await eventually { await writer.wroteInitialize }
        XCTAssertTrue(started)

        // VERSION: length 5, type 2, version 3.
        var tail = ByteBuffer(bytes: [0, 0, 0, 5, 2, 0, 0, 0, 3])
        let head = try XCTUnwrap(tail.readSlice(length: 6))
        try await channel.writeInbound(SSHChannelData(type: .channel, data: .byteBuffer(head)))
        try await channel.writeInbound(SSHChannelData(type: .stdErr, data: .byteBuffer(ByteBuffer(string: "a login message\n"))))
        try await channel.writeInbound(SSHChannelData(type: .channel, data: .byteBuffer(tail)))

        let answered = try await eventually { opened.value != nil }
        XCTAssertTrue(answered)
        XCTAssertNoThrow(try opened.value?.get())
        _ = try? await channel.finish(acceptAlreadyClosed: true)
    }

    private func eventually(_ condition: () async -> Bool) async throws -> Bool {
        for _ in 0..<200 {
            if await condition() { return true }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return await condition()
    }
}

private final class ReadCounter: ChannelOutboundHandler, @unchecked Sendable {
    typealias OutboundIn = Any
    private let lock = NSLock()
    private var total = 0
    var count: Int { lock.withLock { total } }

    func read(context: ChannelHandlerContext) {
        lock.withLock { total += 1 }
        context.read()
    }
}

private actor InitializeWatcher: SFTPWriter {
    private(set) var wroteInitialize = false

    func write(_ packet: SFTPPacket) async throws {
        if case .initialize = packet { wroteInitialize = true }
    }
}

private final class ResultBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<Value, Error>?
    func set(_ result: Result<Value, Error>) { lock.withLock { stored = result } }
    var value: Result<Value, Error>? { lock.withLock { stored } }
}
