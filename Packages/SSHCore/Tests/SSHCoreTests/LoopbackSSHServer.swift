import Crypto
import Foundation
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH
@testable import SSHCore

/// A small SSH server on 127.0.0.1 with a host key of its own. It accepts one
/// password, runs nothing, and forwards direct-tcpip channels, so it can also
/// stand in for a jump host.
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

    /// From now on the server receives nothing, like the far end of a dead path.
    func goSilent() { activity.goSilent() }

    private init(hostKey: NIOSSHPublicKey, group: MultiThreadedEventLoopGroup, listener: Channel, activity: LoopbackActivity) {
        self.hostKey = hostKey
        self.group = group
        self.listener = listener
        self.activity = activity
    }

    static func start(reply: Reply = .keepRunning, banner: String? = nil) async throws -> LoopbackSSHServer {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let activity = LoopbackActivity()
        let hostKey = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())
        let listener = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    activity.noteConnection()
                    let configuration = SSHServerConfiguration(
                        hostKeys: [hostKey],
                        userAuthDelegate: OnePassword(activity: activity),
                        banner: banner.map { SSHServerConfiguration.UserAuthBanner(message: $0, languageTag: "") }
                    )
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
    private var connectionCount = 0
    private var loginCount = 0
    private var startedCommands: [String] = []
    private var silent = false

    var connections: Int { lock.withLock { connectionCount } }
    var loginAttempts: Int { lock.withLock { loginCount } }
    var commands: [String] { lock.withLock { startedCommands } }
    var isSilent: Bool { lock.withLock { silent } }

    func noteConnection() { lock.withLock { connectionCount += 1 } }
    func noteLogin() { lock.withLock { loginCount += 1 } }
    func noteCommand(_ command: String) { lock.withLock { startedCommands.append(command) } }
    func goSilent() { lock.withLock { silent = true } }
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
