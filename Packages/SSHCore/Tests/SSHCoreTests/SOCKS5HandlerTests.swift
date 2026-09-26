import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
@testable import SSHCore
import XCTest

final class SOCKS5HandlerTests: XCTestCase {
    func testBuffersFragmentedRequestAndInitialPayloadUntilDirectTCPIPOpens() throws {
        let eventLoop = EmbeddedEventLoop()
        let outbound = EmbeddedChannel(loop: eventLoop)
        let directTCPIPPromise = eventLoop.makePromise(of: Channel.self)
        let target = ForwardTargetRecorder()
        let handler = SOCKS5Handler { host, port, _ in
            target.host = host
            target.port = port
            return directTCPIPPromise.futureResult
        }
        let channel = EmbeddedChannel(loop: eventLoop)
        try channel.pipeline.syncOperations.addHandler(handler)

        try channel.writeInbound(buffer([0x05]))
        XCTAssertNil(try channel.readOutbound(as: ByteBuffer.self))

        try channel.writeInbound(buffer([0x01, 0x00]))
        var greeting = try XCTUnwrap(try channel.readOutbound(as: ByteBuffer.self))
        XCTAssertEqual(greeting.readBytes(length: greeting.readableBytes), [0x05, 0x00])

        try channel.writeInbound(buffer([0x05, 0x01, 0x00, 0x03, 0x0B, 0x65, 0x78]))
        XCTAssertNil(try channel.readOutbound(as: ByteBuffer.self))

        try channel.writeInbound(buffer([0x61, 0x6D, 0x70, 0x6C, 0x65, 0x2E, 0x63, 0x6F, 0x6D, 0x01, 0xBB, 0x48, 0x65]))
        try channel.writeInbound(buffer([0x6C, 0x6C, 0x6F]))
        XCTAssertNil(try channel.readOutbound(as: ByteBuffer.self))
        directTCPIPPromise.succeed(outbound)

        var reply = try XCTUnwrap(try channel.readOutbound(as: ByteBuffer.self))
        XCTAssertEqual(reply.readBytes(length: reply.readableBytes), [0x05, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(target.host, "example.com")
        XCTAssertEqual(target.port, 443)

        let forwarded = try XCTUnwrap(try outbound.readOutbound(as: SSHChannelData.self))
        guard case .byteBuffer(var payload) = forwarded.data else {
            return XCTFail("Expected direct-tcpip payload bytes")
        }
        XCTAssertEqual(payload.readBytes(length: payload.readableBytes), Array("Hello".utf8))

        _ = try? channel.finish()
        _ = try? outbound.finish()
    }

    func testRejectsGreetingWithoutNoAuthenticationMethod() throws {
        let eventLoop = EmbeddedEventLoop()
        let channel = EmbeddedChannel(loop: eventLoop)
        let handler = SOCKS5Handler { _, _, _ in
            XCTFail("SOCKS target must not open when no offered method is supported")
            return eventLoop.makeFailedFuture(SSHForwardError.socksInvalidRequest)
        }
        try channel.pipeline.syncOperations.addHandler(handler)

        try channel.writeInbound(buffer([0x05, 0x01, 0x02]))
        var reply = try XCTUnwrap(try channel.readOutbound(as: ByteBuffer.self))
        XCTAssertEqual(reply.readBytes(length: reply.readableBytes), [0x05, 0xFF])
        _ = try? channel.finish()
    }

    func testRejectsRequestWithNonZeroReservedByte() throws {
        let eventLoop = EmbeddedEventLoop()
        let channel = EmbeddedChannel(loop: eventLoop)
        let handler = SOCKS5Handler { _, _, _ in
            XCTFail("SOCKS target must not open for a malformed request")
            return eventLoop.makeFailedFuture(SSHForwardError.socksInvalidRequest)
        }
        try channel.pipeline.syncOperations.addHandler(handler)

        try channel.writeInbound(buffer([0x05, 0x01, 0x00]))
        _ = try channel.readOutbound(as: ByteBuffer.self)

        XCTAssertThrowsError(
            try channel.writeInbound(buffer([0x05, 0x01, 0x01, 0x01, 127, 0, 0, 1, 0x01, 0xBB]))
        ) { error in
            guard let forwardError = error as? SSHForwardError,
                  case .socksInvalidRequest = forwardError
            else {
                return XCTFail("Expected socksInvalidRequest, got \(error)")
            }
        }
        _ = try? channel.finish()
    }

    func testClosesOutboundWhenClientClosesDuringDirectTCPIPOpen() throws {
        let eventLoop = EmbeddedEventLoop()
        let outbound = EmbeddedChannel(loop: eventLoop)
        let directTCPIPPromise = eventLoop.makePromise(of: Channel.self)
        let handler = SOCKS5Handler { _, _, _ in
            directTCPIPPromise.futureResult
        }
        let channel = EmbeddedChannel(loop: eventLoop)
        try channel.pipeline.syncOperations.addHandler(handler)
        try channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 1080)).wait()
        try outbound.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 443)).wait()

        try channel.writeInbound(buffer([0x05, 0x01, 0x00]))
        _ = try channel.readOutbound(as: ByteBuffer.self)
        try channel.writeInbound(buffer([0x05, 0x01, 0x00, 0x01, 127, 0, 0, 1, 0x01, 0xBB]))

        try channel.close().wait()
        directTCPIPPromise.succeed(outbound)

        XCTAssertFalse(outbound.isActive)
        _ = try? outbound.finish()
    }

    func testClosesOutboundWhenEstablishedClientCloses() throws {
        let eventLoop = EmbeddedEventLoop()
        let outbound = EmbeddedChannel(loop: eventLoop)
        let handler = SOCKS5Handler { _, _, _ in
            eventLoop.makeSucceededFuture(outbound)
        }
        let channel = EmbeddedChannel(loop: eventLoop)
        try channel.pipeline.syncOperations.addHandler(handler)
        try channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 1080)).wait()
        try outbound.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 443)).wait()

        try channel.writeInbound(buffer([0x05, 0x01, 0x00]))
        _ = try channel.readOutbound(as: ByteBuffer.self)
        try channel.writeInbound(buffer([0x05, 0x01, 0x00, 0x01, 127, 0, 0, 1, 0x01, 0xBB]))
        _ = try channel.readOutbound(as: ByteBuffer.self)

        try channel.close().wait()

        XCTAssertFalse(outbound.isActive)
        _ = try? outbound.finish()
    }

    private func buffer(_ bytes: [UInt8]) -> ByteBuffer {
        var buffer = ByteBufferAllocator().buffer(capacity: bytes.count)
        buffer.writeBytes(bytes)
        return buffer
    }
}

private final class ForwardTargetRecorder: @unchecked Sendable {
    var host: String?
    var port: Int?
}
