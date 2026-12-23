import AgentKit
import Crypto
import Foundation
import NIOCore
import NIOEmbedded
import NIOPosix
@preconcurrency import NIOSSH
@testable import SSHCore
import XCTest

/// #55: OpenSSH sshd creates SSH_AUTH_SOCK only after the client sends
/// `auth-agent-req@openssh.com` on the session channel, before shell or exec.
/// Seams: the session channel handlers (what they send when the channel goes
/// active) and `SSHConnection.requestsAgentForwarding` (the toggle plus provider).
final class AgentForwardingRequestTests: XCTestCase {
    private let host = SSHHost(hostname: "agent.example", port: 22, username: "u")

    // MARK: Connection decides

    func testConnectionRequestsForwardingOnlyWhenEnabledWithProvider() {
        let group = EmbeddedEventLoop()
        XCTAssertTrue(SSHConnection(host: host, group: group, forwardAgent: true, agentProvider: StubProvider()).requestsAgentForwarding)
        XCTAssertFalse(SSHConnection(host: host, group: group, forwardAgent: true, agentProvider: nil).requestsAgentForwarding)
        XCTAssertFalse(SSHConnection(host: host, group: group, forwardAgent: false, agentProvider: StubProvider()).requestsAgentForwarding)
        XCTAssertFalse(SSHConnection(host: host, group: group).requestsAgentForwarding)
    }

    // MARK: Pool key (review blocker)

    /// A caller shares a pooled connection only with callers forwarding the
    /// same provider, so a later shell or exec with no provider (or another
    /// one) never forwards the provider of whoever created the connection.
    func testPoolKeySeparatesCallersByAgentProvider() {
        let first = InstanceProvider()
        let second = InstanceProvider()
        func key(_ provider: AgentIdentityProvider?, _ forward: Bool, hops: [SSHProxyHop] = []) -> ConnectionKey {
            ConnectionKey(host: host, auth: .none, proxyHops: hops, forwardAgent: forward, agentProvider: provider)
        }
        XCTAssertEqual(key(first, true), key(first, true), "same provider instance keeps pooling")
        XCTAssertNotEqual(key(first, true), key(nil, true), "no provider must not reuse a forwarding connection")
        XCTAssertNotEqual(key(first, true), key(second, true), "another provider must not reuse it either")
        XCTAssertNotEqual(key(StubProvider(), true), key(StubProvider(), true), "value providers are never shared")
        XCTAssertEqual(key(first, false), key(nil, false), "forwarding off: provider unused, pooling kept")
        let jump = SSHProxyHop(host: SSHHost(hostname: "jump", port: 22, username: "j"), authentication: .none, forwardAgent: true)
        XCTAssertNotEqual(key(first, false, hops: [jump]), key(nil, false, hops: [jump]), "a forwarding hop counts")
    }

    // MARK: Shell channel

    func testShellSendsAgentRequestOnceBeforePtyAndShell() throws {
        let events = try outboundEvents {
            ShellChannelHandler(output: ShellOutputQueue(), terminal: "xterm-256color",
                                initialColumns: 80, initialRows: 24, requestAgentForwarding: true)
        }
        XCTAssertEqual(events, ["auth-agent-req", "pty-req", "shell"])
    }

    func testShellSendsNoAgentRequestWhenNotRequested() throws {
        let events = try outboundEvents {
            ShellChannelHandler(output: ShellOutputQueue(), terminal: "xterm-256color",
                                initialColumns: 80, initialRows: 24, requestAgentForwarding: false)
        }
        XCTAssertEqual(events, ["pty-req", "shell"])
    }

    /// A command takes the place of the login shell, on the same terminal.
    func testShellWithACommandSendsAnExecRequestInsteadOfAShellRequest() throws {
        let attempt = CommandAttempt()
        let events = try outboundEvents {
            ShellChannelHandler(output: ShellOutputQueue(), terminal: "xterm-256color",
                                initialColumns: 80, initialRows: 24, requestAgentForwarding: true,
                                command: "tmux attach", attempt: attempt)
        }
        XCTAssertEqual(events, ["auth-agent-req", "pty-req", "exec"])
        XCTAssertTrue(attempt.requestWasSent)
    }

    // MARK: Exec channel

    func testExecSendsAgentRequestOnceBeforeExec() throws {
        let events = try outboundEvents {
            ExecCollectingHandler(command: "ssh-add -l", requestAgentForwarding: true) { _ in }
        }
        XCTAssertEqual(events, ["auth-agent-req", "exec"])
    }

    func testExecSendsNoAgentRequestWhenNotRequested() throws {
        let events = try outboundEvents {
            ExecCollectingHandler(command: "ssh-add -l", requestAgentForwarding: false) { _ in }
        }
        XCTAssertEqual(events, ["exec"])
    }

    func testAgentRequestDoesNotAskForAReply() throws {
        let recorder = OutboundEventRecorder()
        let channel = EmbeddedChannel()
        try channel.pipeline.syncOperations.addHandler(recorder)
        try channel.pipeline.syncOperations.addHandler(
            ExecCollectingHandler(command: "true", requestAgentForwarding: true) { _ in }
        )
        try channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22)).wait()
        let request = try XCTUnwrap(recorder.raw.first as? SSHChannelRequestEvent.AgentForwardingRequest)
        XCTAssertFalse(request.wantReply)
        _ = try? channel.finish()
    }

    // MARK: Real NIOSSH wire (review medium)

    /// Drives the request through the real client child channel and codec to a
    /// real NIOSSH server over loopback TCP. The server parser matches the exact
    /// type string "auth-agent-req@openssh.com"; the decoded want-reply is false.
    func testAgentRequestReachesServerBeforeExecOverTheWire() async throws {
        let rig = try await AgentWireRig.start(replyWithAgentRequest: false)
        try await rig.openExec(requestAgentForwarding: true)
        let seen = try await rig.serverSaw()
        try await rig.stop()
        XCTAssertEqual(seen, ["auth-agent-req want-reply=false", "exec"])
    }

    func testNoAgentRequestOnTheWireWhenNotRequested() async throws {
        let rig = try await AgentWireRig.start(replyWithAgentRequest: false)
        try await rig.openExec(requestAgentForwarding: false)
        let seen = try await rig.serverSaw()
        try await rig.stop()
        XCTAssertEqual(seen, ["exec"])
    }

    // MARK: Inbound request on a client channel (review low)

    /// A server that sends auth-agent-req@openssh.com with want-reply true on a
    /// client session channel gets CHANNEL_FAILURE, as before the type was decoded.
    func testServerAgentRequestOnClientChannelIsRefused() async throws {
        let rig = try await AgentWireRig.start(replyWithAgentRequest: true)
        try await rig.openExec(requestAgentForwarding: false)
        let seen = try await rig.serverSaw()
        try await rig.stop()
        XCTAssertEqual(seen, ["exec", "failure"])
    }

    // MARK: Channels for the agent

    /// Each channel can hold requests in memory, so a server gets only some at a time.
    func testTheServerGetsALimitedNumberOfAgentChannels() async throws {
        let server = try await LoopbackSSHServer.start()
        let client = SSHClient()
        await client.setHostKeyValidator(PinnedHostKeys(server))
        let shell = try await client.openShell(
            on: server.host,
            auth: .password(LoopbackSSHServer.password),
            forwardAgent: true,
            agentProvider: StubProvider()
        )

        var channels: [Channel] = []
        for _ in 0..<SSHConnection.maximumAgentChannels {
            channels.append(try await server.openChannelToClient(.authAgent))
        }
        do {
            _ = try await server.openChannelToClient(.authAgent)
            XCTFail("one channel too many")
        } catch {
            XCTAssertEqual((error as? NIOSSHError)?.type, .channelSetupRejected, "\(error)")
        }

        // A closed channel makes room for another one.
        try await channels.removeFirst().close()
        let opened = try await waitUntil { (try? await server.openChannelToClient(.authAgent)) != nil }
        XCTAssertTrue(opened)
        XCTAssertNil(shell.end)
        await shell.close()
        try await client.shutdown()
        try await server.stop()
    }

    // MARK: Helpers

    private func outboundEvents(_ make: () -> ChannelHandler) throws -> [String] {
        let recorder = OutboundEventRecorder()
        let channel = EmbeddedChannel()
        try channel.pipeline.syncOperations.addHandler(recorder)
        try channel.pipeline.syncOperations.addHandler(make())
        try channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22)).wait()
        // A second activation must not resend anything.
        channel.pipeline.fireChannelActive()
        _ = try? channel.finish()
        return recorder.names
    }

}

private final class OutboundEventRecorder: ChannelOutboundHandler, @unchecked Sendable {
    typealias OutboundIn = Any
    private(set) var raw: [Any] = []

    var names: [String] {
        raw.map { event in
            switch event {
            case is SSHChannelRequestEvent.AgentForwardingRequest: return "auth-agent-req"
            case is SSHChannelRequestEvent.PseudoTerminalRequest: return "pty-req"
            case is SSHChannelRequestEvent.ShellRequest: return "shell"
            case is SSHChannelRequestEvent.ExecRequest: return "exec"
            default: return String(describing: type(of: event))
            }
        }
    }

    func triggerUserOutboundEvent(context: ChannelHandlerContext, event: Any, promise: EventLoopPromise<Void>?) {
        raw.append(event)
        promise?.succeed(())
    }
}

private actor InstanceProvider: AgentIdentityProvider {
    func listIdentities() async throws -> [AgentIdentity] { [] }
    func sign(publicKey: Data, data: Data, flags: UInt32) async throws -> Data { Data() }
}

private struct StubProvider: AgentIdentityProvider {
    func listIdentities() async throws -> [AgentIdentity] { [] }
    func sign(publicKey: Data, data: Data, flags: UInt32) async throws -> Data { Data() }
}

// MARK: Loopback rig (real NIOSSH client and server)

private final class ServerRequestRecorder: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    private var names: [String] = []
    private let done: EventLoopPromise<[String]>
    private let replyWithAgentRequest: Bool

    init(done: EventLoopPromise<[String]>, replyWithAgentRequest: Bool) {
        self.done = done
        self.replyWithAgentRequest = replyWithAgentRequest
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case let request as SSHChannelRequestEvent.AgentForwardingRequest:
            names.append("auth-agent-req want-reply=\(request.wantReply)")
        case is SSHChannelRequestEvent.ExecRequest:
            names.append("exec")
            if replyWithAgentRequest {
                // A misbehaving server asks the client for agent forwarding.
                context.triggerUserOutboundEvent(SSHChannelRequestEvent.AgentForwardingRequest(wantReply: true), promise: nil)
            } else {
                done.succeed(names)
            }
        case is ChannelFailureEvent:
            names.append("failure")
            done.succeed(names)
        default:
            names.append(String(describing: type(of: event)))
        }
    }
}

private final class WireAcceptAllUsers: NIOSSHServerUserAuthenticationDelegate, @unchecked Sendable {
    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .password }
    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
        responsePromise.succeed(.success)
    }
}

private final class WireAcceptAnyHostKey: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        validationCompletePromise.succeed(())
    }
}

private struct WireTimeout: Error {}

private struct AgentWireRig: @unchecked Sendable {
    let group: MultiThreadedEventLoopGroup
    let server: Channel
    let client: Channel
    let done: EventLoopPromise<[String]>

    static func start(replyWithAgentRequest: Bool) async throws -> AgentWireRig {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let loop = group.next()
        let done = loop.makePromise(of: [String].self)
        let timeout = loop.scheduleTask(in: .seconds(10)) { done.fail(WireTimeout()) }
        done.futureResult.whenComplete { _ in timeout.cancel() }
        let hostKey = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())
        let server = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let handler = NIOSSHHandler(
                        role: .server(SSHServerConfiguration(hostKeys: [hostKey], userAuthDelegate: WireAcceptAllUsers())),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: { child, _ in
                            child.pipeline.addHandler(ServerRequestRecorder(done: done, replyWithAgentRequest: replyWithAgentRequest))
                        }
                    )
                    try channel.pipeline.syncOperations.addHandler(handler)
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        let port = server.localAddress!.port!
        let client = try await ClientBootstrap(group: group)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let handler = NIOSSHHandler(
                        role: .client(SSHClientConfiguration(
                            userAuthDelegate: SimplePasswordDelegate(username: "u", password: "p"),
                            serverAuthDelegate: WireAcceptAnyHostKey()
                        )),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: nil
                    )
                    try channel.pipeline.syncOperations.addHandler(handler)
                }
            }
            .connect(host: "127.0.0.1", port: port).get()
        return AgentWireRig(group: group, server: server, client: client, done: done)
    }

    /// Opens a session channel with the production exec handler on the client.
    func openExec(requestAgentForwarding: Bool) async throws {
        let client = client
        let promise = client.eventLoop.makePromise(of: Channel.self)
        client.eventLoop.execute {
            do {
                let ssh = try client.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                ssh.createChannel(promise, channelType: .session) { child, _ in
                    child.pipeline.addHandler(
                        ExecCollectingHandler(command: "true", requestAgentForwarding: requestAgentForwarding) { _ in }
                    )
                }
            } catch {
                promise.fail(error)
            }
        }
        _ = try await promise.futureResult.get()
    }

    func serverSaw() async throws -> [String] {
        try await done.futureResult.get()
    }

    func stop() async throws {
        done.fail(WireTimeout())
        try? await client.close()
        try? await server.close()
        try await group.shutdownGracefully()
    }
}
