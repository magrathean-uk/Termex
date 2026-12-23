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
