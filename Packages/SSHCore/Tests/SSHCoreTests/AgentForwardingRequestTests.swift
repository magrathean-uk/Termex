import AgentKit
import Foundation
import NIOCore
import NIOEmbedded
import NIOSSH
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
            ConnectionKey(host: host, proxyHops: hops, forwardAgent: forward, agentProvider: provider)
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
            ShellChannelHandler(output: Self.discardingContinuation(), terminal: "xterm-256color",
                                initialColumns: 80, initialRows: 24, requestAgentForwarding: true)
        }
        XCTAssertEqual(events, ["auth-agent-req", "pty-req", "shell"])
    }

    func testShellSendsNoAgentRequestWhenNotRequested() throws {
        let events = try outboundEvents {
            ShellChannelHandler(output: Self.discardingContinuation(), terminal: "xterm-256color",
                                initialColumns: 80, initialRows: 24, requestAgentForwarding: false)
        }
        XCTAssertEqual(events, ["pty-req", "shell"])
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

    private static func discardingContinuation() -> AsyncStream<[UInt8]>.Continuation {
        var captured: AsyncStream<[UInt8]>.Continuation!
        _ = AsyncStream<[UInt8]> { captured = $0 }
        return captured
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
