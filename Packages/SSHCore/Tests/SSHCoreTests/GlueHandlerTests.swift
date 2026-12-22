import Foundation
import NIOCore
import NIOEmbedded
import NIOPosix
@testable import SSHCore
import XCTest

final class GlueHandlerTests: XCTestCase {
    func testPartnerClosesOnlyOnceItsLastWriteIsThrough() throws {
        let (source, sink, writes) = try gluedPair()
        try source.writeInbound(ByteBuffer(string: "end of the file"))
        try source.close().wait()

        XCTAssertTrue(sink.isActive, "the end of the transfer is still on its way")
        writes.finish()
        XCTAssertFalse(sink.isActive)
        XCTAssertEqual(try sink.readOutbound(as: ByteBuffer.self), ByteBuffer(string: "end of the file"))
        sink.embeddedEventLoop.run()
    }

    func testReceiverThatNeverReadsIsClosedAfterALimit() throws {
        let (source, sink, _) = try gluedPair()
        try source.writeInbound(ByteBuffer(string: "end of the file"))
        try source.close().wait()

        sink.embeddedEventLoop.advanceTime(by: .seconds(119))
        XCTAssertTrue(sink.isActive)
        sink.embeddedEventLoop.advanceTime(by: .seconds(1))
        XCTAssertFalse(sink.isActive)
    }

    /// The limit is for a receiver that stalls, not for a slow one that still takes data.
    func testSlowReceiverGetsEverythingWhenEachWriteFinishesWithinTheLimit() throws {
        let (source, sink, writes) = try gluedPair()
        try source.writeInbound(ByteBuffer(string: "first"))
        try source.writeInbound(ByteBuffer(string: "second"))
        try source.close().wait()

        sink.embeddedEventLoop.advanceTime(by: .seconds(119))
        writes.finish(1)
        sink.embeddedEventLoop.advanceTime(by: .seconds(119))
        XCTAssertTrue(sink.isActive, "a finished write starts the limit again")

        writes.finish()
        XCTAssertFalse(sink.isActive)
        XCTAssertEqual(try sink.readOutbound(as: ByteBuffer.self), ByteBuffer(string: "first"))
        XCTAssertEqual(try sink.readOutbound(as: ByteBuffer.self), ByteBuffer(string: "second"))
        sink.embeddedEventLoop.run()
    }

    /// A client that ends its side after the request still gets the whole
    /// reply, over real sockets because the testing channels cannot half-close.
    func testReplyArrivesAfterTheClientEndedItsInput() async throws {
        let replySize = 4 * 1024 * 1024
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let service = try await ServerBootstrap(group: group)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(ReplyAtEndOfInput(size: replySize))
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        let servicePort = try XCTUnwrap(service.localAddress?.port)
        let forward = PortForwardingServer(group: group, bindHost: "127.0.0.1", bindPort: 0) { inbound in
            ClientBootstrap(group: inbound.eventLoop).connect(host: "127.0.0.1", port: servicePort).flatMap { outbound in
                let (near, far) = GlueHandler.matchedPair()
                return outbound.pipeline.addHandler(far).flatMap {
                    inbound.pipeline.addHandler(near)
                }
            }
        }
        let forwardPort = try await forward.run()

        let received = group.next().makePromise(of: Int.self)
        let limit = group.next().scheduleTask(in: .seconds(20)) { received.fail(SSHCoreError.timeout) }
        let client = try await ClientBootstrap(group: group)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(ByteCounter(total: received))
                }
            }
            .connect(host: "127.0.0.1", port: forwardPort).get()
        try await client.writeAndFlush(ByteBuffer(string: "request")).get()
        try await client.close(mode: .output).get()

        let total = try await received.futureResult.get()
        limit.cancel()
        XCTAssertEqual(total, replySize)
        await forward.close()
        try? await service.close().get()
        try await group.shutdownGracefully()
    }

    /// Two connected channels with a forward's handlers; writes to `sink` stay unfinished until told otherwise.
    private func gluedPair() throws -> (source: EmbeddedChannel, sink: EmbeddedChannel, writes: HeldWrites) {
        let loop = EmbeddedEventLoop()
        let source = EmbeddedChannel(loop: loop)
        let sink = EmbeddedChannel(loop: loop)
        let writes = HeldWrites()
        let (near, far) = GlueHandler.matchedPair()
        try source.pipeline.syncOperations.addHandler(near)
        try sink.pipeline.syncOperations.addHandler(writes)
        try sink.pipeline.syncOperations.addHandler(far)
        try source.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 1)).wait()
        try sink.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 2)).wait()
        return (source, sink, writes)
    }
}

final class AuthPromiseBoxTests: XCTestCase {
    /// The identifier of a channel is its address, which a later channel can get again.
    func testReusedChannelIdentifierStartsWithoutARejection() {
        let loop = EmbeddedEventLoop()
        let box = AuthPromiseBox()
        let channelID = ObjectIdentifier(loop)

        box.register(loop.makePromise(of: Void.self), for: channelID)
        box.noteRejection(for: channelID)
        XCTAssertTrue(box.wasRejected(channelID))
        box.failIfNeeded(channelID: channelID, SSHCoreError.authenticationFailed)

        box.register(loop.makePromise(of: Void.self), for: channelID)
        XCTAssertFalse(box.wasRejected(channelID))
        box.failIfNeeded(channelID: channelID, SSHCoreError.connectionLost)
    }
}

/// A receiver that does not take the data yet.
private final class HeldWrites: ChannelOutboundHandler {
    typealias OutboundIn = ByteBuffer
    private var context: ChannelHandlerContext?
    private var held: [(data: NIOAny, promise: EventLoopPromise<Void>?)] = []

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
        held.forEach { $0.promise?.fail(ChannelError.ioOnClosedChannel) }
        held = []
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        held.append((data, promise))
    }

    /// Lets the oldest `count` writes through, or all of them.
    func finish(_ count: Int = .max) {
        let writes = held.prefix(count)
        held.removeFirst(writes.count)
        for write in writes {
            context?.write(write.data, promise: write.promise)
        }
        context?.flush()
    }
}

private final class ReplyAtEndOfInput: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    private let size: Int

    init(size: Int) { self.size = size }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        guard let event = event as? ChannelEvent, case .inputClosed = event else { return }
        let channel = context.channel
        channel.writeAndFlush(ByteBuffer(repeating: 0x5A, count: size)).whenComplete { _ in
            channel.close(promise: nil)
        }
    }
}

private final class ByteCounter: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    private let total: EventLoopPromise<Int>
    private var count = 0

    init(total: EventLoopPromise<Int>) { self.total = total }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        count += unwrapInboundIn(data).readableBytes
    }

    func channelInactive(context: ChannelHandlerContext) {
        total.succeed(count)
        context.fireChannelInactive()
    }
}
