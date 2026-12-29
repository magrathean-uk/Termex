import Crypto
import Foundation
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH
@testable import SSHCore

/// A small SSH server on 127.0.0.1 with a host key of its own. It accepts one
/// password, runs nothing, has no subsystems, and forwards ports both ways, so
/// it can also stand in for a jump host.
final class LoopbackSSHServer: @unchecked Sendable {
    /// What happens after the server has accepted a shell or a command.
    enum Reply: Sendable {
        case keepRunning
        case exit(status: Int, output: String)
        case signal(String)
        case closeWithoutStatus
    }

    static let password = "loopback"

    let hostKey: NIOSSHPublicKey
    private let group: MultiThreadedEventLoopGroup
    private let listener: Channel
    private let activity: LoopbackActivity

    var port: Int { listener.localAddress?.port ?? 0 }
    var host: SSHHost { SSHHost(hostname: "127.0.0.1", port: port, username: "u") }
    var hop: SSHProxyHop { SSHProxyHop(host: host, authentication: .password(Self.password)) }
    var connections: Int { activity.connections }
    var loginAttempts: Int { activity.loginAttempts }
    var commands: [String] { activity.commands }

    /// Asks the client of the newest connection for a channel, as a server does
    /// for an agent. Throws when the client refuses it.
    func openChannelToClient(_ type: SSHChannelType) async throws -> Channel {
        guard let connection = activity.newestConnection else { throw SSHCoreError.connectionLost }
        let promise = connection.eventLoop.makePromise(of: Channel.self)
        connection.eventLoop.execute {
            do {
                let handler = try connection.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                handler.createChannel(promise, channelType: type) { child, _ in
                    child.eventLoop.makeSucceededFuture(())
                }
            } catch {
                promise.fail(error)
            }
        }
        return try await promise.futureResult.get()
    }

    /// From now on the server receives nothing, like the far end of a dead path.
    func goSilent() { activity.goSilent() }

    /// The ports that the server listens on for its clients.
    var forwardedPorts: Set<Int> { activity.forwardedPorts }

    /// From now on the server does what a client asks for its remote ports, but keeps the answers back.
    func holdForwardAnswers() { activity.holdForwardAnswers() }

    /// Sends the answers that were kept back, in the order of the requests.
    func releaseForwardAnswers() { activity.releaseForwardAnswers() }

    private init(hostKey: NIOSSHPublicKey, group: MultiThreadedEventLoopGroup, listener: Channel, activity: LoopbackActivity) {
        self.hostKey = hostKey
        self.group = group
        self.listener = listener
        self.activity = activity
    }

    /// The banner goes out with the first answer to a login, also with a refusal.
    /// `hostKey` stays the Ed25519 key when there are `otherHostKeys`.
    static func start(
        reply: Reply = .keepRunning,
        banner: String? = nil,
        otherHostKeys: [NIOSSHPrivateKey] = []
    ) async throws -> LoopbackSSHServer {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let activity = LoopbackActivity()
        let hostKey = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())
        let listener = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    activity.noteConnection(channel)
                    var configuration = SSHServerConfiguration(
                        hostKeys: [hostKey] + otherHostKeys,
                        userAuthDelegate: OnePassword(activity: activity),
                        globalRequestDelegate: LoopbackListeners(activity: activity),
                        banner: banner.map { SSHServerConfiguration.UserAuthBanner(message: $0, languageTag: "") }
                    )
                    configuration.sendsBannerWithFirstAnswer = true
                    try channel.pipeline.syncOperations.addHandler(SilenceHandler(activity: activity))
                    try channel.pipeline.syncOperations.addHandler(NIOSSHHandler(
                        role: .server(configuration),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: { child, type in
                            accept(child, type: type, reply: reply, activity: activity)
                        }
                    ))
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        return LoopbackSSHServer(hostKey: hostKey.publicKey, group: group, listener: listener, activity: activity)
    }

    func stop() async throws {
        try? await listener.close().get()
        try await group.shutdownGracefully()
    }

    private static func accept(
        _ child: Channel,
        type: SSHChannelType,
        reply: Reply,
        activity: LoopbackActivity
    ) -> EventLoopFuture<Void> {
        switch type {
        case .session:
            return child.pipeline.addHandler(LoopbackSession(reply: reply, activity: activity))
        case .directTCPIP(let target):
            return ClientBootstrap(group: child.eventLoop)
                .connect(host: target.targetHost, port: target.targetPort)
                .flatMap { local in
                    let (sshSide, localSide) = GlueHandler.matchedPair()
                    return child.pipeline.addHandlers([SSHWrapperHandler(), sshSide]).flatMap {
                        local.pipeline.addHandler(localSide)
                    }
                }
        default:
            return child.eventLoop.makeFailedFuture(SSHCoreError.invalidChannel)
        }
    }
}

struct WrongHostKey: Error {}

/// Trusts each server with its own key only.
struct PinnedHostKeys: SSHHostKeyValidating, @unchecked Sendable {
    private var keys: [Int: NIOSSHPublicKey] = [:]

    init(_ servers: LoopbackSSHServer...) {
        for server in servers {
            keys[server.port] = server.hostKey
        }
    }

    /// Expects the key of `other` from `server`.
    mutating func expect(keyOf other: LoopbackSSHServer, from server: LoopbackSSHServer) {
        keys[server.port] = other.hostKey
    }

    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        guard keys[host.port] == key else { throw WrongHostKey() }
    }
}

extension SSHClient {
    /// For a connect whose login shows no banner, or whose banners do not matter.
    func pooledConnection(
        for key: ConnectionKey,
        keepAliveInterval: TimeInterval?,
        establish: @escaping @Sendable () async throws -> SSHConnection
    ) async throws -> SSHConnection {
        try await pooledConnection(for: key, keepAliveInterval: keepAliveInterval, loginBanner: nil) { _ in
            try await establish()
        }
    }
}

/// Keeps the banners that a caller got, in their order.
final class ReceivedBanners: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [SSHLoginBanner] = []

    var all: [SSHLoginBanner] { lock.withLock { received } }
    func add(_ banner: SSHLoginBanner) { lock.withLock { received.append(banner) } }
}

/// Polls `condition` until it holds or the time is up.
func waitUntil(seconds: TimeInterval = 5, _ condition: () async -> Bool) async throws -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if await condition() { return true }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    return await condition()
}

private final class LoopbackActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var acceptedConnections: [Channel] = []
    private var loginCount = 0
    private var startedCommands: [String] = []
    private var silent = false
    private var openPorts: Set<Int> = []
    /// Nil while answers go out at once.
    private var heldAnswers: [@Sendable () -> Void]?

    var connections: Int { lock.withLock { acceptedConnections.count } }
    var newestConnection: Channel? { lock.withLock { acceptedConnections.last } }
    var loginAttempts: Int { lock.withLock { loginCount } }
    var commands: [String] { lock.withLock { startedCommands } }
    var isSilent: Bool { lock.withLock { silent } }

    func noteConnection(_ channel: Channel) { lock.withLock { acceptedConnections.append(channel) } }
    func noteLogin() { lock.withLock { loginCount += 1 } }
    func noteCommand(_ command: String) { lock.withLock { startedCommands.append(command) } }
    func goSilent() { lock.withLock { silent = true } }

    var forwardedPorts: Set<Int> { lock.withLock { openPorts } }
    func notePort(_ port: Int, isOpen: Bool) {
        lock.withLock { _ = isOpen ? openPorts.insert(port).inserted : openPorts.remove(port) != nil }
    }
    func holdForwardAnswers() { lock.withLock { heldAnswers = [] } }
    func releaseForwardAnswers() {
        let answers = lock.withLock {
            defer { heldAnswers = nil }
            return heldAnswers ?? []
        }
        answers.forEach { $0() }
    }
    /// Sends an answer now, or keeps it for `releaseForwardAnswers`.
    func answer(_ send: @escaping @Sendable () -> Void) {
        let isHeld = lock.withLock {
            heldAnswers?.append(send)
            return heldAnswers != nil
        }
        if !isHeld { send() }
    }
}

private final class SilenceHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    private let activity: LoopbackActivity

    init(activity: LoopbackActivity) { self.activity = activity }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !activity.isSilent else { return }
        context.fireChannelRead(data)
    }
}

private final class OnePassword: NIOSSHServerUserAuthenticationDelegate, @unchecked Sendable {
    private let activity: LoopbackActivity

    init(activity: LoopbackActivity) { self.activity = activity }

    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .password }

    func requestReceived(
        request: NIOSSHUserAuthenticationRequest,
        responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>
    ) {
        activity.noteLogin()
        guard case .password(let offer) = request.request, offer.password == LoopbackSSHServer.password else {
            responsePromise.succeed(.failure)
            return
        }
        responsePromise.succeed(.success)
    }
}

/// Listens for the client and forwards what connects to it. Event loop only.
private final class LoopbackListeners: GlobalRequestDelegate, @unchecked Sendable {
    private var listeners: [Int: Channel] = [:]
    private let activity: LoopbackActivity

    init(activity: LoopbackActivity) { self.activity = activity }

    func tcpForwardingRequest(
        _ request: GlobalRequest.TCPForwardingRequest,
        handler: NIOSSHHandler,
        promise: EventLoopPromise<GlobalRequest.TCPForwardingResponse>
    ) {
        switch request {
        case .listen(let host, let port):
            nonisolated(unsafe) let handler = handler
            ServerBootstrap(group: promise.futureResult.eventLoop)
                .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                .childChannelInitializer { local in
                    guard let address = local.localAddress, let listeningPort = address.port else {
                        return local.eventLoop.makeFailedFuture(SSHCoreError.connectionLost)
                    }
                    let (localSide, sshSide) = GlueHandler.matchedPair()
                    let opened = local.eventLoop.makePromise(of: Channel.self)
                    let type = SSHChannelType.forwardedTCPIP(.init(
                        listeningHost: host,
                        listeningPort: listeningPort,
                        originatorAddress: local.remoteAddress ?? address
                    ))
                    handler.createChannel(opened, channelType: type) { child, _ in
                        child.pipeline.addHandlers([SSHWrapperHandler(), sshSide])
                    }
                    return local.pipeline.addHandler(localSide).flatMap {
                        opened.futureResult.map { _ in }
                    }
                }
                .bind(host: host, port: port)
                .map { listener in
                    let bound = listener.localAddress?.port ?? port
                    self.listeners[bound] = listener
                    self.activity.notePort(bound, isOpen: true)
                    return GlobalRequest.TCPForwardingResponse(boundPort: port == 0 ? bound : nil)
                }
                .whenComplete { [activity] result in
                    nonisolated(unsafe) let result = result
                    activity.answer { promise.completeWith(result) }
                }
        case .cancel(_, let port):
            listeners.removeValue(forKey: port)?.close(promise: nil)
            activity.notePort(port, isOpen: false)
            activity.answer { promise.succeed(GlobalRequest.TCPForwardingResponse(boundPort: nil)) }
        }
    }
}

private final class LoopbackSession: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData

    private let reply: LoopbackSSHServer.Reply
    private let activity: LoopbackActivity

    init(reply: LoopbackSSHServer.Reply, activity: LoopbackActivity) {
        self.reply = reply
        self.activity = activity
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is SSHChannelRequestEvent.PseudoTerminalRequest:
            context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
        case is SSHChannelRequestEvent.ShellRequest:
            start(context: context)
        case let request as SSHChannelRequestEvent.ExecRequest:
            activity.noteCommand(request.command)
            start(context: context)
        case is SSHChannelRequestEvent.SubsystemRequest:
            context.triggerUserOutboundEvent(ChannelFailureEvent(), promise: nil)
        default:
            break
        }
    }

    private func start(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
        switch reply {
        case .keepRunning:
            break
        case .exit(let status, let output):
            let data = SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(string: output)))
            context.writeAndFlush(wrapOutboundOut(data), promise: nil)
            context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExitStatus(exitStatus: status), promise: nil)
            context.close(promise: nil)
        case .signal(let name):
            let signal = SSHChannelRequestEvent.ExitSignal(signalName: name, errorMessage: "", language: "", dumpedCore: false)
            context.triggerUserOutboundEvent(signal, promise: nil)
            context.close(promise: nil)
        case .closeWithoutStatus:
            context.close(promise: nil)
        }
    }
}
