import Foundation
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH

// MARK: - Public API

public enum SSHForwardKind: String, Sendable {
    case local
    case remote
    case dynamic
}

public struct SSHForward: Sendable {
    public var kind: SSHForwardKind
    public var bindAddress: String
    public var bindPort: Int
    public var targetHost: String?
    public var targetPort: Int?

    public init(
        kind: SSHForwardKind,
        bindAddress: String,
        bindPort: Int,
        targetHost: String? = nil,
        targetPort: Int? = nil
    ) {
        self.kind = kind
        self.bindAddress = bindAddress
        self.bindPort = bindPort
        self.targetHost = targetHost
        self.targetPort = targetPort
    }
}

public struct SSHForwardHandle: Sendable, Hashable {
    public let id: UUID
    public let boundAddress: String?
    public let boundPort: Int?

    public init(id: UUID = UUID(), boundAddress: String? = nil, boundPort: Int? = nil) {
        self.id = id
        self.boundAddress = boundAddress
        self.boundPort = boundPort
    }

    public static func == (lhs: SSHForwardHandle, rhs: SSHForwardHandle) -> Bool {
        lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct RemoteForwardKey: Hashable {
    let host: String
    let port: Int
}

struct RemoteForwardTarget: Hashable {
    let host: String
    let port: Int
}

// MARK: - Forward Manager

actor SSHForwardManager {
    // Weak: the connection owns this manager.
    private weak var connection: SSHConnection?
    private var listeners: [UUID: PortForwardingServer] = [:]
    private var remoteForwards: [UUID: RemoteForwardKey] = [:]
    private var isClosing = false
    private let runListener: @Sendable (PortForwardingServer) async throws -> Int
    private let stopAnswerTimeout: TimeInterval

    init(
        connection: SSHConnection,
        stopAnswerTimeout: TimeInterval = 5,
        runListener: @escaping @Sendable (PortForwardingServer) async throws -> Int = { try await $0.run() }
    ) {
        self.connection = connection
        self.stopAnswerTimeout = stopAnswerTimeout
        self.runListener = runListener
    }

    func startLocalForward(_ forward: SSHForward) async throws -> SSHForwardHandle {
        guard let targetHost = forward.targetHost, let targetPort = forward.targetPort else {
            throw SSHForwardError.invalidTarget
        }
        guard let connection, !isClosing else { throw SSHCoreError.connectionLost }
        let server = PortForwardingServer(
            group: connection.group,
            bindHost: forward.bindAddress,
            bindPort: forward.bindPort
        ) { [weak connection] inboundChannel in
            guard let connection else {
                return inboundChannel.eventLoop.makeFailedFuture(SSHCoreError.connectionLost)
            }
            return connection.openDirectTCPIPChannel(
                targetHost: targetHost,
                targetPort: targetPort,
                originatorAddress: inboundChannel.remoteAddress
            ).flatMap { outboundChannel in
                let (local, remote) = GlueHandler.matchedPair()
                return outboundChannel.pipeline.addHandlers([SSHWrapperHandler(), remote]).flatMap {
                    inboundChannel.pipeline.addHandler(local)
                }
            }
        }
        return try await startListener(server, address: forward.bindAddress)
    }

    func startDynamicForward(_ forward: SSHForward) async throws -> SSHForwardHandle {
        guard let connection, !isClosing else { throw SSHCoreError.connectionLost }
        let server = PortForwardingServer(
            group: connection.group,
            bindHost: forward.bindAddress,
            bindPort: forward.bindPort
        ) { [weak connection] inboundChannel in
            inboundChannel.pipeline.addHandler(
                SOCKS5Handler(openDirectTCPIP: { [weak connection] host, port, originator in
                    guard let connection else {
                        return inboundChannel.eventLoop.makeFailedFuture(SSHCoreError.connectionLost)
                    }
                    return connection.openDirectTCPIPChannel(
                        targetHost: host,
                        targetPort: port,
                        originatorAddress: originator
                    )
                })
            )
        }
        return try await startListener(server, address: forward.bindAddress)
    }

    private func startListener(_ server: PortForwardingServer, address: String) async throws -> SSHForwardHandle {
        let boundPort = try await runListener(server)
        // stopAll may have drained the listeners while the bind was suspended.
        guard !isClosing else {
            await server.close()
            throw SSHCoreError.connectionLost
        }
        let handle = SSHForwardHandle(boundAddress: address, boundPort: boundPort)
        listeners[handle.id] = server
        return handle
    }

    func startRemoteForward(_ forward: SSHForward, answerWithin seconds: TimeInterval) async throws -> SSHForwardHandle {
        guard let targetHost = forward.targetHost, let targetPort = forward.targetPort else {
            throw SSHForwardError.invalidTarget
        }
        guard let connection, !isClosing else { throw SSHCoreError.connectionLost }

        let boundPort = try await connection.sendTCPForwardRequest(
            host: forward.bindAddress,
            port: forward.bindPort,
            answerWithin: seconds
        )
        guard !isClosing else { throw SSHCoreError.connectionLost }
        let actualPort = boundPort ?? forward.bindPort
        let key = try await connection.registerRemoteForward(
            listeningHost: forward.bindAddress,
            listeningPort: actualPort,
            targetHost: targetHost,
            targetPort: targetPort
        )
        guard !isClosing else {
            await connection.removeRemoteForward(key)
            throw SSHCoreError.connectionLost
        }
        let id = UUID()
        remoteForwards[id] = key
        return SSHForwardHandle(id: id, boundAddress: forward.bindAddress, boundPort: actualPort)
    }

    /// Nothing reaches the target of a remote forward from here on. The server is asked to close its listener
    /// too, but a server that does not answer must not hold up the caller and the lease of the connection.
    func stopForward(_ handle: SSHForwardHandle) async {
        if let server = listeners.removeValue(forKey: handle.id) {
            await server.close()
            return
        }
        if let key = remoteForwards.removeValue(forKey: handle.id) {
            await connection?.removeRemoteForward(key)
            try? await connection?.cancelTCPForwardRequest(
                host: key.host, port: key.port, answerWithin: stopAnswerTimeout
            )
        }
    }

    /// For a connection that is closing. The server drops its remote listeners
    /// with the connection, so nothing here waits for an answer from it.
    func stopAll() async {
        isClosing = true
        let activeListeners = listeners.values
        let remote = remoteForwards.values
        listeners.removeAll()
        remoteForwards.removeAll()

        for server in activeListeners {
            await server.close()
        }
        for key in remote {
            await connection?.removeRemoteForward(key)
        }
    }

    func isForwardActive(_ handle: SSHForwardHandle) -> Bool {
        // The listener on this device stays open when the connection behind it is
        // lost, and then closes everything that connects to it.
        guard connection?.isActive == true else { return false }
        if let server = listeners[handle.id] {
            return server.isRunning
        }
        return remoteForwards[handle.id] != nil
    }

    /// Whether a client has a connection open through this forward. The remote forwards of one
    /// SSH connection count together.
    func isForwardInUse(_ handle: SSHForwardHandle) -> Bool {
        if let server = listeners[handle.id] {
            return server.openConnections.isInUse
        }
        guard remoteForwards[handle.id] != nil else { return false }
        return connection?.remoteConnections.isInUse ?? false
    }
}

// MARK: - Forward Helpers

enum SSHForwardError: LocalizedError {
    case invalidTarget
    case socksInvalidRequest
    /// Not `SSHCoreError.timeout`, which would send the request a second time. The connection may be fine.
    case noAnswer

    var errorDescription: String? {
        switch self {
        case .invalidTarget:
            return "Forward target host/port is required."
        case .socksInvalidRequest:
            return "Invalid SOCKS5 request."
        case .noAnswer:
            return "The server did not answer the request for a remote port."
        }
    }
}

// Server lifecycle is managed by SSHClient actor; single-owner access pattern
/// Counts the connections that clients hold open through a forward.
final class OpenConnectionCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var isInUse: Bool { lock.withLock { count > 0 } }

    func track(_ channel: Channel) {
        lock.withLock { count += 1 }
        channel.closeFuture.whenComplete { _ in
            self.lock.withLock { self.count -= 1 }
        }
    }
}

final class PortForwardingServer: @unchecked Sendable {
    let openConnections = OpenConnectionCount()
    private var serverChannel: Channel?
    private let serverLoop: EventLoop
    private let group: EventLoopGroup
    private let bindHost: String
    private let bindPort: Int
    private let childInitializer: @Sendable (Channel) -> EventLoopFuture<Void>

    init(
        group: EventLoopGroup,
        bindHost: String,
        bindPort: Int,
        childInitializer: @Sendable @escaping (Channel) -> EventLoopFuture<Void>
    ) {
        self.serverLoop = group.next()
        self.group = group
        self.bindHost = bindHost
        self.bindPort = bindPort
        self.childInitializer = childInitializer
    }

    func run() async throws -> Int {
        try await ServerBootstrap(group: serverLoop, childGroup: group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { [openConnections, childInitializer] channel in
                openConnections.track(channel)
                return childInitializer(channel)
            }
            .bind(host: bindHost, port: bindPort)
            .flatMap { channel in
                self.serverChannel = channel
                return channel.eventLoop.makeSucceededVoidFuture()
            }
            .get()
        return serverChannel?.localAddress?.port ?? bindPort
    }

    func close() async {
        guard let server = serverChannel else { return }
        _ = try? await server.close().get()
        serverChannel = nil
    }

    var isRunning: Bool {
        serverChannel?.isActive ?? false
    }
}

// NIO EventLoop guarantees single-threaded access for channel handlers
final class SSHWrapperHandler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let data = unwrapInboundIn(data)
        guard case .channel = data.type, case .byteBuffer(let buffer) = data.data else {
            context.fireErrorCaught(SSHForwardError.socksInvalidRequest)
            return
        }
        context.fireChannelRead(wrapInboundOut(buffer))
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        let data = unwrapOutboundIn(data)
        let wrapped = SSHChannelData(type: .channel, data: .byteBuffer(data))
        context.write(wrapOutboundOut(wrapped), promise: promise)
    }
}

// NIO EventLoop guarantees single-threaded access for channel handlers
final class GlueHandler {
    private weak var partner: GlueHandler?
    private var context: ChannelHandlerContext?
    private var pendingRead: Bool = false
    private var inputEnded = false
    private var outputEnded = false
    private var unfinishedWrites = 0
    /// Set once nothing more will be written and only unfinished writes keep the channel open.
    private var drainLimit: Scheduled<Void>?

    /// How long a closing channel may go without finishing a single write.
    private static let drainStallLimit: TimeAmount = .minutes(2)

    private init() {}

    static func matchedPair() -> (GlueHandler, GlueHandler) {
        let first = GlueHandler()
        let second = GlueHandler()
        first.partner = second
        second.partner = first
        return (first, second)
    }

    private func partnerWrite(_ data: NIOAny) {
        guard let context, drainLimit == nil else { return }
        let promise = context.eventLoop.makePromise(of: Void.self)
        unfinishedWrites += 1
        promise.futureResult.whenComplete { [weak self] _ in
            self?.writeFinished()
        }
        context.write(data, promise: promise)
    }

    private func writeFinished() {
        unfinishedWrites -= 1
        if drainLimit != nil {
            closeWhenDrained()
        }
    }

    private func partnerFlush() {
        context?.flush()
    }

    private func partnerInputEnded() {
        guard !outputEnded else { return }
        outputEnded = true
        context?.flush()
        if inputEnded {
            closeWhenDrained()
        } else {
            context?.close(mode: .output, promise: nil)
        }
    }

    private func partnerClosed() {
        context?.flush()
        closeWhenDrained()
    }

    /// A full close drops the writes that are still queued, so it waits for them.
    private func closeWhenDrained() {
        drainLimit?.cancel()
        drainLimit = nil
        guard let context else { return }
        guard unfinishedWrites > 0 else {
            context.close(promise: nil)
            return
        }
        drainLimit = context.eventLoop.scheduleTask(in: Self.drainStallLimit) { [weak self] in
            guard let self else { return }
            self.context?.close(promise: nil)
        }
    }

    private func partnerBecameWritable() {
        if pendingRead {
            pendingRead = false
            context?.read()
        }
    }

    private var partnerWritable: Bool {
        context?.channel.isWritable ?? false
    }
}

extension GlueHandler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = NIOAny
    typealias OutboundIn = NIOAny
    typealias OutboundOut = NIOAny

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        // Without this a channel closes completely when its peer only stops sending.
        _ = try? context.channel.syncOptions?.setOption(ChannelOptions.allowRemoteHalfClosure, value: true)
        if context.channel.isWritable {
            partner?.partnerBecameWritable()
        }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
        self.partner = nil
        drainLimit?.cancel()
        drainLimit = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        partner?.partnerWrite(data)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        partner?.partnerFlush()
    }

    func channelInactive(context: ChannelHandlerContext) {
        partner?.partnerClosed()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let event = event as? ChannelEvent, case .inputClosed = event {
            inputEnded = true
            partner?.partnerInputEnded()
            if outputEnded {
                closeWhenDrained()
            }
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        partner?.partnerClosed()
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable {
            partner?.partnerBecameWritable()
        }
    }

    func read(context: ChannelHandlerContext) {
        if let partner = partner, partner.partnerWritable {
            context.read()
        } else {
            pendingRead = true
        }
    }
}

// NIO EventLoop guarantees single-threaded access for channel handlers
final class SOCKS5Handler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private enum State {
        case greeting
        case request
        case connecting
        case proxy(Channel)
    }

    private static let maximumPendingBytes = 1024 * 1024

    private var state: State = .greeting
    private var clientClosed = false
    private var pendingBuffer: ByteBuffer?
    private let openDirectTCPIP: (String, Int, SocketAddress?) -> EventLoopFuture<Channel>

    init(openDirectTCPIP: @escaping (String, Int, SocketAddress?) -> EventLoopFuture<Channel>) {
        self.openDirectTCPIP = openDirectTCPIP
    }

    func channelInactive(context: ChannelHandlerContext) {
        clientClosed = true
        pendingBuffer = nil
        context.fireChannelInactive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let incoming = unwrapInboundIn(data)
        switch state {
        case .proxy:
            context.fireChannelRead(wrapInboundOut(incoming))
        case .greeting, .request, .connecting:
            guard appendToPendingBuffer(incoming) else {
                sendFailure(context: context, reply: 0x01)
                return
            }
            processPendingBuffer(context: context)
        }
    }

    private func appendToPendingBuffer(_ incoming: ByteBuffer) -> Bool {
        let currentByteCount = pendingBuffer?.readableBytes ?? 0
        guard incoming.readableBytes <= Self.maximumPendingBytes - currentByteCount else {
            pendingBuffer = nil
            return false
        }
        guard var pendingBuffer else {
            pendingBuffer = incoming
            return true
        }
        var incoming = incoming
        pendingBuffer.writeBuffer(&incoming)
        self.pendingBuffer = pendingBuffer
        return true
    }

    private func processPendingBuffer(context: ChannelHandlerContext) {
        guard var buffer = pendingBuffer else { return }

        switch state {
        case .greeting:
            guard buffer.readableBytes >= 2 else { return }
            guard buffer.getInteger(at: buffer.readerIndex, as: UInt8.self) == 0x05,
                  let methodsCount = buffer.getInteger(at: buffer.readerIndex + 1, as: UInt8.self)
            else {
                rejectInvalidRequest(context: context)
                return
            }
            let greetingLength = 2 + Int(methodsCount)
            guard buffer.readableBytes >= greetingLength else { return }
            let methodStart = buffer.readerIndex + 2
            let methods = buffer.getBytes(at: methodStart, length: Int(methodsCount)) ?? []
            buffer.moveReaderIndex(forwardBy: greetingLength)
            pendingBuffer = buffer
            guard methods.contains(0x00) else {
                sendGreetingFailure(context: context)
                return
            }
            var reply = context.channel.allocator.buffer(capacity: 2)
            reply.writeBytes([0x05, 0x00])
            context.writeAndFlush(wrapOutboundOut(reply), promise: nil)
            state = .request
            processPendingBuffer(context: context)

        case .request:
            guard buffer.readableBytes >= 4 else { return }
            let readerIndex = buffer.readerIndex
            guard buffer.getInteger(at: readerIndex, as: UInt8.self) == 0x05,
                  let command = buffer.getInteger(at: readerIndex + 1, as: UInt8.self),
                  buffer.getInteger(at: readerIndex + 2, as: UInt8.self) == 0x00,
                  let addressType = buffer.getInteger(at: readerIndex + 3, as: UInt8.self)
            else {
                rejectInvalidRequest(context: context)
                return
            }
            guard command == 0x01 else {
                sendFailure(context: context, reply: 0x07)
                return
            }

            let requestLength: Int
            switch addressType {
            case 0x01:
                requestLength = 4 + 4 + 2
            case 0x03:
                guard buffer.readableBytes >= 5,
                      let hostnameLength = buffer.getInteger(at: readerIndex + 4, as: UInt8.self)
                else { return }
                requestLength = 4 + 1 + Int(hostnameLength) + 2
            case 0x04:
                requestLength = 4 + 16 + 2
            default:
                sendFailure(context: context, reply: 0x08)
                return
            }
            guard buffer.readableBytes >= requestLength else { return }

            var requestBuffer = buffer
            _ = requestBuffer.readInteger(as: UInt8.self)
            _ = requestBuffer.readInteger(as: UInt8.self)
            _ = requestBuffer.readInteger(as: UInt8.self)
            _ = requestBuffer.readInteger(as: UInt8.self)
            guard let targetHost = parseAddress(type: addressType, buffer: &requestBuffer),
                  let port = requestBuffer.readInteger(as: UInt16.self)
            else {
                rejectInvalidRequest(context: context)
                return
            }
            buffer.moveReaderIndex(forwardBy: requestLength)
            pendingBuffer = buffer
            state = .connecting

            let originator = context.channel.remoteAddress
            // NIO futures execute on the same EventLoop — context capture is safe.
            nonisolated(unsafe) let ctx = context
            openDirectTCPIP(targetHost, Int(port), originator).flatMap { outbound -> EventLoopFuture<Void> in
                guard !self.clientClosed else {
                    outbound.close(promise: nil)
                    return ctx.eventLoop.makeFailedFuture(SSHForwardError.socksInvalidRequest)
                }
                let (local, remote) = GlueHandler.matchedPair()
                return outbound.pipeline.addHandlers([SSHWrapperHandler(), remote]).flatMap {
                    guard !self.clientClosed else {
                        return ctx.eventLoop.makeFailedFuture(SSHForwardError.socksInvalidRequest)
                    }
                    return ctx.channel.pipeline.addHandler(local)
                }.map {
                    self.sendSuccess(context: ctx)
                    self.state = .proxy(outbound)
                    self.forwardPendingBuffer(context: ctx)
                }.flatMapError { error in
                    outbound.close(promise: nil)
                    return ctx.eventLoop.makeFailedFuture(error)
                }
            }.whenFailure { _ in
                if !self.clientClosed {
                    self.sendFailure(context: ctx, reply: 0x01)
                }
            }

        case .connecting:
            pendingBuffer = buffer

        case .proxy:
            break
        }
    }

    private func forwardPendingBuffer(context: ChannelHandlerContext) {
        guard let buffer = pendingBuffer else { return }
        pendingBuffer = nil
        guard buffer.readableBytes > 0 else { return }
        context.fireChannelRead(wrapInboundOut(buffer))
        context.fireChannelReadComplete()
    }

    private func rejectInvalidRequest(context: ChannelHandlerContext) {
        pendingBuffer = nil
        context.fireErrorCaught(SSHForwardError.socksInvalidRequest)
        context.close(promise: nil)
    }

    private func parseAddress(type: UInt8, buffer: inout ByteBuffer) -> String? {
        switch type {
        case 0x01:
            guard let raw = buffer.readBytes(length: 4) else { return nil }
            return raw.map { String($0) }.joined(separator: ".")
        case 0x03:
            guard let length = buffer.readInteger(as: UInt8.self),
                  let raw = buffer.readString(length: Int(length)) else { return nil }
            return raw
        case 0x04:
            guard let raw = buffer.readBytes(length: 16) else { return nil }
            return raw
                .chunked(into: 2)
                .map { String(format: "%02x%02x", $0[0], $0[1]) }
                .joined(separator: ":")
        default:
            return nil
        }
    }

    private func sendSuccess(context: ChannelHandlerContext) {
        var reply = context.channel.allocator.buffer(capacity: 10)
        reply.writeBytes([0x05, 0x00, 0x00, 0x01])
        reply.writeBytes([0x00, 0x00, 0x00, 0x00])
        reply.writeInteger(UInt16(0))
        context.writeAndFlush(wrapOutboundOut(reply), promise: nil)
    }

    private func sendGreetingFailure(context: ChannelHandlerContext) {
        var buffer = context.channel.allocator.buffer(capacity: 2)
        buffer.writeBytes([0x05, 0xFF])
        context.writeAndFlush(wrapOutboundOut(buffer), promise: nil)
        context.close(promise: nil)
    }

    private func sendFailure(context: ChannelHandlerContext, reply: UInt8) {
        var buffer = context.channel.allocator.buffer(capacity: 10)
        buffer.writeBytes([0x05, reply, 0x00, 0x01])
        buffer.writeBytes([0x00, 0x00, 0x00, 0x00])
        buffer.writeInteger(UInt16(0))
        context.writeAndFlush(wrapOutboundOut(buffer), promise: nil)
        context.close(promise: nil)
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        var result: [[Element]] = []
        var index = 0
        while index < count {
            let end = Swift.min(index + size, count)
            result.append(Array(self[index..<end]))
            index = end
        }
        return result
    }
}
