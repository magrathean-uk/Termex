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
    private let connection: SSHConnection
    private var localServers: [UUID: PortForwardingServer] = [:]
    private var dynamicServers: [UUID: PortForwardingServer] = [:]
    private var remoteForwards: [UUID: RemoteForwardKey] = [:]

    init(connection: SSHConnection) {
        self.connection = connection
    }

    func startLocalForward(_ forward: SSHForward) async throws -> SSHForwardHandle {
        guard let targetHost = forward.targetHost, let targetPort = forward.targetPort else {
            throw SSHForwardError.invalidTarget
        }
        let id = UUID()
        let server = PortForwardingServer(
            group: connection.group,
            bindHost: forward.bindAddress,
            bindPort: forward.bindPort
        ) { inboundChannel in
            self.connection.openDirectTCPIPChannel(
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
        let boundPort = try await server.run()
        localServers[id] = server
        return SSHForwardHandle(id: id, boundAddress: forward.bindAddress, boundPort: boundPort)
    }

    func startDynamicForward(_ forward: SSHForward) async throws -> SSHForwardHandle {
        let id = UUID()
        let server = PortForwardingServer(
            group: connection.group,
            bindHost: forward.bindAddress,
            bindPort: forward.bindPort
        ) { inboundChannel in
            inboundChannel.pipeline.addHandler(
                SOCKS5Handler(openDirectTCPIP: { host, port, originator in
                    self.connection.openDirectTCPIPChannel(
                        targetHost: host,
                        targetPort: port,
                        originatorAddress: originator
                    )
                })
            )
        }
        let boundPort = try await server.run()
        dynamicServers[id] = server
        return SSHForwardHandle(id: id, boundAddress: forward.bindAddress, boundPort: boundPort)
    }

    func startRemoteForward(_ forward: SSHForward) async throws -> SSHForwardHandle {
        guard let targetHost = forward.targetHost, let targetPort = forward.targetPort else {
            throw SSHForwardError.invalidTarget
        }

        let boundPort = try await connection.sendTCPForwardRequest(
            host: forward.bindAddress,
            port: forward.bindPort
        )
        let actualPort = boundPort ?? forward.bindPort
        let key = try await connection.registerRemoteForward(
            listeningHost: forward.bindAddress,
            listeningPort: actualPort,
            targetHost: targetHost,
            targetPort: targetPort
        )
        let id = UUID()
        remoteForwards[id] = key
        return SSHForwardHandle(id: id, boundAddress: forward.bindAddress, boundPort: actualPort)
    }

    func stopForward(_ handle: SSHForwardHandle) async {
        if let server = localServers.removeValue(forKey: handle.id) {
            await server.close()
            return
        }
        if let server = dynamicServers.removeValue(forKey: handle.id) {
            await server.close()
            return
        }
        if let key = remoteForwards.removeValue(forKey: handle.id) {
            await connection.removeRemoteForward(key)
            _ = try? await connection.cancelTCPForwardRequest(host: key.host, port: key.port)
        }
    }

    func stopAll() async {
        let local = localServers.values
        let dynamic = dynamicServers.values
        let remote = remoteForwards.values
        localServers.removeAll()
        dynamicServers.removeAll()
        remoteForwards.removeAll()

        for server in local {
            await server.close()
        }
        for server in dynamic {
            await server.close()
        }
        for key in remote {
            await connection.removeRemoteForward(key)
            _ = try? await connection.cancelTCPForwardRequest(host: key.host, port: key.port)
        }
    }

    func isForwardActive(_ handle: SSHForwardHandle) -> Bool {
        if let server = localServers[handle.id] {
            return server.isRunning
        }
        if let server = dynamicServers[handle.id] {
            return server.isRunning
        }
        if remoteForwards[handle.id] != nil {
            // For remote forwards, we check if the connection is still active.
            return connection.isActive
        }
        return false
    }
}

// MARK: - Forward Helpers

enum SSHForwardError: LocalizedError {
    case invalidTarget
    case socksInvalidRequest
    case socksUnsupportedCommand
    case socksUnsupportedAddress

    var errorDescription: String? {
        switch self {
        case .invalidTarget:
            return "Forward target host/port is required."
        case .socksInvalidRequest:
            return "Invalid SOCKS5 request."
        case .socksUnsupportedCommand:
            return "Unsupported SOCKS5 command."
        case .socksUnsupportedAddress:
            return "Unsupported SOCKS5 address type."
        }
    }
}

// Server lifecycle is managed by SSHClient actor; single-owner access pattern
final class PortForwardingServer: @unchecked Sendable {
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
            .childChannelInitializer(childInitializer)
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

    private init() {}

    static func matchedPair() -> (GlueHandler, GlueHandler) {
        let first = GlueHandler()
        let second = GlueHandler()
        first.partner = second
        second.partner = first
        return (first, second)
    }

    private func partnerWrite(_ data: NIOAny) {
        context?.write(data, promise: nil)
    }

    private func partnerFlush() {
        context?.flush()
    }

    private func partnerWriteEOF() {
        context?.close(mode: .output, promise: nil)
    }

    private func partnerCloseFull() {
        context?.close(promise: nil)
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
        if context.channel.isWritable {
            partner?.partnerBecameWritable()
        }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
        self.partner = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        partner?.partnerWrite(data)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        partner?.partnerFlush()
    }

    func channelInactive(context: ChannelHandlerContext) {
        partner?.partnerCloseFull()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let event = event as? ChannelEvent, case .inputClosed = event {
            partner?.partnerWriteEOF()
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        partner?.partnerCloseFull()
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
        case proxy(Channel)
    }

    private var state: State = .greeting
    private let openDirectTCPIP: (String, Int, SocketAddress?) -> EventLoopFuture<Channel>

    init(openDirectTCPIP: @escaping (String, Int, SocketAddress?) -> EventLoopFuture<Channel>) {
        self.openDirectTCPIP = openDirectTCPIP
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var buffer = unwrapInboundIn(data)
        switch state {
        case .greeting:
            guard let version = buffer.readInteger(as: UInt8.self), version == 0x05,
                  let methodsCount = buffer.readInteger(as: UInt8.self),
                  buffer.readableBytes >= Int(methodsCount) else {
                context.fireErrorCaught(SSHForwardError.socksInvalidRequest)
                return
            }
            _ = buffer.readBytes(length: Int(methodsCount))
            var reply = context.channel.allocator.buffer(capacity: 2)
            reply.writeBytes([0x05, 0x00])
            context.writeAndFlush(wrapOutboundOut(reply), promise: nil)
            state = .request
            if buffer.readableBytes > 0 {
                context.fireChannelRead(wrapInboundOut(buffer))
            }
        case .request:
            guard let version = buffer.readInteger(as: UInt8.self), version == 0x05,
                  let command = buffer.readInteger(as: UInt8.self),
                  let _ = buffer.readInteger(as: UInt8.self) else {
                context.fireErrorCaught(SSHForwardError.socksInvalidRequest)
                return
            }
            guard command == 0x01 else {
                sendFailure(context: context, reply: 0x07)
                return
            }
            guard let addressType = buffer.readInteger(as: UInt8.self) else {
                context.fireErrorCaught(SSHForwardError.socksInvalidRequest)
                return
            }
            guard let targetHost = parseAddress(type: addressType, buffer: &buffer) else {
                sendFailure(context: context, reply: 0x08)
                return
            }
            guard let port = buffer.readInteger(as: UInt16.self) else {
                context.fireErrorCaught(SSHForwardError.socksInvalidRequest)
                return
            }

            let originator = context.channel.remoteAddress
            // NIO futures execute on the same EventLoop — context capture is safe
            nonisolated(unsafe) let ctx = context
            openDirectTCPIP(targetHost, Int(port), originator).flatMap { outbound in
                let (local, remote) = GlueHandler.matchedPair()
                return outbound.pipeline.addHandlers([SSHWrapperHandler(), remote]).flatMap {
                    ctx.channel.pipeline.addHandler(local)
                }.map {
                    self.sendSuccess(context: ctx)
                    self.state = .proxy(outbound)
                }
            }.whenFailure { _ in
                self.sendFailure(context: ctx, reply: 0x01)
            }
        case .proxy:
            context.fireChannelRead(wrapInboundOut(buffer))
        }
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
