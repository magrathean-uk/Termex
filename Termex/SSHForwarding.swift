import Foundation
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH

final class PortForwardingSession {
    private let server: HostConfig
    private let connection: SSHClient.ActiveConnection
    private var forwarders: [UUID: ForwardingHandle] = [:]

    init(server: HostConfig, connection: SSHClient.ActiveConnection) {
        self.server = server
        self.connection = connection
    }

    func start() async throws {
        guard let channel = connection.channel else {
            throw SSHError.connectionFailed("No active connection for forwarding")
        }

        let enabledRules = server.portForwardRules.filter { $0.isEnabled }
        guard !enabledRules.isEmpty else {
            return
        }

        let sshHandler = try await resolveSSHHandler(for: channel)

        for rule in enabledRules {
            switch rule.kind {
            case .local:
                let handle = try await LocalForwarder(
                    group: connection.group,
                    sshHandler: sshHandler,
                    rule: rule
                ).start()
                forwarders[rule.id] = handle
            case .dynamic:
                let handle = try await DynamicForwarder(
                    group: connection.group,
                    sshHandler: sshHandler,
                    rule: rule
                ).start()
                forwarders[rule.id] = handle
            case .remote:
                let handle = try await RemoteForwarder(
                    group: connection.group,
                    sshHandler: sshHandler,
                    channel: channel,
                    rule: rule
                ).start()
                forwarders[rule.id] = handle
            }
        }
    }

    private func resolveSSHHandler(for channel: Channel) async throws -> NIOSSHHandler {
        try await withCheckedThrowingContinuation { continuation in
            channel.pipeline.handler(type: NIOSSHHandler.self).whenComplete { result in
                switch result {
                case .success(let handler):
                    continuation.resume(returning: handler)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stopAll() async {
        for (_, handle) in forwarders {
            await handle.stop()
        }
        forwarders.removeAll()
    }
}

struct ForwardingHandle {
    let stop: () async -> Void
}

final class LocalForwarder: @unchecked Sendable {
    private let group: EventLoopGroup
    private let sshHandler: NIOSSHHandler
    private let rule: PortForwardRule

    init(group: EventLoopGroup, sshHandler: NIOSSHHandler, rule: PortForwardRule) {
        self.group = group
        self.sshHandler = sshHandler
        self.rule = rule
    }

    func start() async throws -> ForwardingHandle {
        let server = PortForwardingServer(
            group: group,
            bindHost: Substring(rule.bindAddress),
            bindPort: rule.bindPort
        ) { [self] inboundChannel in
            let promise = inboundChannel.eventLoop.makePromise(of: Channel.self)
            let origin: SocketAddress
            if let remote = inboundChannel.remoteAddress {
                origin = remote
            } else if let fallback = try? SocketAddress(ipAddress: "127.0.0.1", port: 0) {
                origin = fallback
            } else {
                return inboundChannel.eventLoop.makeFailedFuture(
                    SSHError.commandFailed("Failed to create originator address")
                )
            }
            let direct = SSHChannelType.DirectTCPIP(
                targetHost: self.rule.targetHost,
                targetPort: self.rule.targetPort,
                originatorAddress: origin
            )

            self.sshHandler.createChannel(promise, channelType: .directTCPIP(direct)) { childChannel, channelType in
                guard case .directTCPIP = channelType else {
                    return inboundChannel.eventLoop.makeFailedFuture(SSHError.commandFailed("Invalid channel type"))
                }

                return childChannel.eventLoop.makeCompletedFuture {
                    let (ours, theirs) = GlueHandler.matchedPair()

                    let childSync = childChannel.pipeline.syncOperations
                    try childSync.addHandler(SSHWrapperHandler())
                    try childSync.addHandler(ours)
                    try childSync.addHandler(ErrorHandler())

                    let inboundSync = inboundChannel.pipeline.syncOperations
                    try inboundSync.addHandler(theirs)
                    try inboundSync.addHandler(ErrorHandler())
                }
            }

            return promise.futureResult.map { _ in }
        }

        _ = server.run()
        return ForwardingHandle {
            _ = server.close()
        }
    }
}

final class DynamicForwarder: @unchecked Sendable {
    private let group: EventLoopGroup
    private let sshHandler: NIOSSHHandler
    private let rule: PortForwardRule

    init(group: EventLoopGroup, sshHandler: NIOSSHHandler, rule: PortForwardRule) {
        self.group = group
        self.sshHandler = sshHandler
        self.rule = rule
    }

    func start() async throws -> ForwardingHandle {
        let server = PortForwardingServer(
            group: group,
            bindHost: Substring(rule.bindAddress),
            bindPort: rule.bindPort
        ) { inboundChannel in
            let handler = SOCKS5Handler(sshHandler: self.sshHandler, inboundChannel: inboundChannel)
            return inboundChannel.pipeline.addHandler(handler)
        }

        _ = server.run()
        return ForwardingHandle {
            _ = server.close()
        }
    }
}

final class RemoteForwarder: @unchecked Sendable {
    private let group: EventLoopGroup
    private let sshHandler: NIOSSHHandler
    private let rule: PortForwardRule
    private let channel: Channel

    init(group: EventLoopGroup, sshHandler: NIOSSHHandler, channel: Channel, rule: PortForwardRule) {
        self.group = group
        self.sshHandler = sshHandler
        self.channel = channel
        self.rule = rule
    }

    func start() async throws -> ForwardingHandle {
        channel.eventLoop.execute {
            self.sshHandler.sendTCPForwardingRequest(.listen(host: self.rule.bindAddress, port: self.rule.bindPort))
        }

        return ForwardingHandle {
            self.channel.eventLoop.execute {
                self.sshHandler.sendTCPForwardingRequest(.cancel(host: self.rule.bindAddress, port: self.rule.bindPort))
            }
        }
    }
}

final class PortForwardingServer: Sendable {
    private let serverChannel: NIOLoopBoundBox<Channel?>
    private let serverLoop: EventLoop
    private let group: EventLoopGroup
    private let bindHost: Substring
    private let bindPort: Int
    private let forwardingChannelConstructor: @Sendable (Channel) -> EventLoopFuture<Void>

    @preconcurrency
    init(
        group: EventLoopGroup,
        bindHost: Substring,
        bindPort: Int,
        _ forwardingChannelConstructor: @escaping @Sendable (Channel) -> EventLoopFuture<Void>
    ) {
        self.serverLoop = group.next()
        self.serverChannel = NIOLoopBoundBox(nil, eventLoop: self.serverLoop)
        self.group = group
        self.forwardingChannelConstructor = forwardingChannelConstructor
        self.bindHost = bindHost
        self.bindPort = bindPort
    }

    func run() -> EventLoopFuture<Void> {
        ServerBootstrap(group: self.serverLoop, childGroup: self.group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer(self.forwardingChannelConstructor)
            .bind(host: String(self.bindHost), port: self.bindPort)
            .flatMap {
                self.serverChannel.value = $0
                return $0.closeFuture
            }
    }

    func close() -> EventLoopFuture<Void> {
        self.serverLoop.flatSubmit {
            guard let server = self.serverChannel.value else {
                return self.serverLoop.makeSucceededFuture(())
            }
            return server.close()
        }
    }
}

final class SSHWrapperHandler: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let data = self.unwrapInboundIn(data)
        guard case .channel = data.type, case .byteBuffer(let buffer) = data.data else {
            context.fireErrorCaught(SSHError.commandFailed("Invalid SSH channel data"))
            return
        }
        context.fireChannelRead(self.wrapInboundOut(buffer))
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        let data = self.unwrapOutboundIn(data)
        let wrapped = SSHChannelData(type: .channel, data: .byteBuffer(data))
        context.write(self.wrapOutboundOut(wrapped), promise: promise)
    }
}

final class ErrorHandler: ChannelInboundHandler {
    typealias InboundIn = Any

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
    }
}

final class GlueHandler {
    private var partner: GlueHandler?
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
        self.context?.write(data, promise: nil)
    }

    private func partnerFlush() {
        self.context?.flush()
    }

    private func partnerWriteEOF() {
        self.context?.close(mode: .output, promise: nil)
    }

    private func partnerCloseFull() {
        self.context?.close(promise: nil)
    }

    private func partnerBecameWritable() {
        if self.pendingRead {
            self.pendingRead = false
            self.context?.read()
        }
    }

    private var partnerWritable: Bool {
        self.context?.channel.isWritable ?? false
    }
}

extension GlueHandler: ChannelDuplexHandler {
    typealias InboundIn = NIOAny
    typealias OutboundIn = NIOAny
    typealias OutboundOut = NIOAny

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        if context.channel.isWritable {
            self.partner?.partnerBecameWritable()
        }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
        self.partner = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        self.partner?.partnerWrite(data)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        self.partner?.partnerFlush()
    }

    func channelInactive(context: ChannelHandlerContext) {
        self.partner?.partnerCloseFull()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let event = event as? ChannelEvent, case .inputClosed = event {
            self.partner?.partnerWriteEOF()
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        self.partner?.partnerCloseFull()
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable {
            self.partner?.partnerBecameWritable()
        }
    }

    func read(context: ChannelHandlerContext) {
        if let partner = self.partner, partner.partnerWritable {
            context.read()
        } else {
            self.pendingRead = true
        }
    }
}

final class SOCKS5Handler: ChannelDuplexHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private enum State {
        case greeting
        case request
        case proxying(Channel)
    }

    private var state: State = .greeting
    private let sshHandler: NIOSSHHandler
    private weak var inboundChannel: Channel?

    init(sshHandler: NIOSSHHandler, inboundChannel: Channel) {
        self.sshHandler = sshHandler
        self.inboundChannel = inboundChannel
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var buffer = unwrapInboundIn(data)
        switch state {
        case .greeting:
            guard let version: UInt8 = buffer.readInteger(), version == 0x05,
                  let methodCount: UInt8 = buffer.readInteger() else {
                context.close(promise: nil)
                return
            }
            _ = buffer.readBytes(length: Int(methodCount))
            var response = context.channel.allocator.buffer(capacity: 2)
            response.writeInteger(UInt8(0x05))
            response.writeInteger(UInt8(0x00))
            context.writeAndFlush(wrapOutboundOut(response), promise: nil)
            state = .request
        case .request:
            guard let version: UInt8 = buffer.readInteger(), version == 0x05,
                  let command: UInt8 = buffer.readInteger(), command == 0x01,
                  let _: UInt8 = buffer.readInteger(),
                  let addressType: UInt8 = buffer.readInteger() else {
                context.close(promise: nil)
                return
            }

            let host: String
            switch addressType {
            case 0x01:
                guard let ipBytes = buffer.readBytes(length: 4) else { context.close(promise: nil); return }
                host = ipBytes.map(String.init).joined(separator: ".")
            case 0x03:
                guard let length: UInt8 = buffer.readInteger(),
                      let hostData = buffer.readString(length: Int(length)) else { context.close(promise: nil); return }
                host = hostData
            case 0x04:
                guard let ipBytes = buffer.readBytes(length: 16) else { context.close(promise: nil); return }
                host = ipBytes.map { String(format: "%02x", $0) }.joined(separator: ":")
            default:
                context.close(promise: nil)
                return
            }

            guard let port: UInt16 = buffer.readInteger() else {
                context.close(promise: nil)
                return
            }

            let origin: SocketAddress
            if let remote = inboundChannel?.remoteAddress {
                origin = remote
            } else if let fallback = try? SocketAddress(ipAddress: "127.0.0.1", port: 0) {
                origin = fallback
            } else {
                context.close(promise: nil)
                return
            }
            let direct = SSHChannelType.DirectTCPIP(
                targetHost: host,
                targetPort: Int(port),
                originatorAddress: origin
            )

            let promise = context.eventLoop.makePromise(of: Channel.self)
            sshHandler.createChannel(promise, channelType: .directTCPIP(direct)) { childChannel, channelType in
                guard case .directTCPIP = channelType else {
                    return context.eventLoop.makeFailedFuture(SSHError.commandFailed("Invalid channel type"))
                }

                return childChannel.eventLoop.makeCompletedFuture {
                    let (ours, theirs) = GlueHandler.matchedPair()
                    let childSync = childChannel.pipeline.syncOperations
                    try childSync.addHandler(SSHWrapperHandler())
                    try childSync.addHandler(ours)
                    try childSync.addHandler(ErrorHandler())

                    let inboundSync = context.channel.pipeline.syncOperations
                    try inboundSync.addHandler(theirs)
                    try inboundSync.addHandler(ErrorHandler())
                }
            }

            promise.futureResult.whenSuccess { [self] _ in
                var response = context.channel.allocator.buffer(capacity: 10)
                response.writeInteger(UInt8(0x05))
                response.writeInteger(UInt8(0x00))
                response.writeInteger(UInt8(0x00))
                response.writeInteger(UInt8(0x01))
                response.writeInteger(UInt32(0))
                response.writeInteger(UInt16(0))
                context.writeAndFlush(self.wrapOutboundOut(response), promise: nil)
                self.state = .proxying(context.channel)
            }
        case .proxying:
            context.fireChannelRead(NIOAny(buffer))
        }
    }
}

private extension ByteBuffer {
    mutating func writeSSHString(_ string: String) {
        writeInteger(UInt32(string.utf8.count))
        writeString(string)
    }
}
