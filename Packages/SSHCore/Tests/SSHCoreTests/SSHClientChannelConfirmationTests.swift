import Crypto
import Foundation
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH
@testable import SSHCore
import XCTest

/// #51 review finding 2: a shell open succeeds only once the server confirms
/// CHANNEL_OPEN (NIOSSH child activation), not when the client-side
/// initializer installs its handler. Runs the real NIOSSH client and server
/// over loopback TCP; the server holds its confirmation by not completing its
/// child-channel initializer (NIOSSH sends CHANNEL_OPEN_CONFIRMATION only after
/// that initializer completes).
final class SSHClientChannelConfirmationTests: XCTestCase {
    private let host = SSHHost(hostname: "127.0.0.1", port: 22, username: "u")

    func testShellWhoseOpenIsNotConfirmedInTimeTimesOutAndHoldsNoLease() async throws {
        let rig = try await LoopbackSSH.start(holdConfirmation: true)
        let client = SSHClient()
        let key = ConnectionKey(host: host, auth: .none, proxyHops: [], forwardAgent: false, agentProvider: nil)
        let connection = try await client.pooledConnection(for: key, keepAliveInterval: nil) { rig.connection(SSHHost(hostname: "127.0.0.1", port: 22, username: "u")) }
        let channel = rig.client
        let host = host
        let slot = ChildChannelSlot()

        do {
            let shell = try await client.openLeasedShell(on: connection, key: key, timeout: 0.5, slot: slot) {
                try await client.createShellSession(on: channel, host: host, slot: slot, initialColumns: 80, initialRows: 24, requestAgentForwarding: false)
            }
            Task { await shell.close() }
            XCTFail("a shell whose CHANNEL_OPEN is not confirmed within the timeout must not be returned")
        } catch SSHCoreError.timeout {
        }
        XCTAssertTrue(rig.gate.heldCount > 0, "the server must have received the CHANNEL_OPEN")
        let leases = await client.leaseCount(for: connection)
        XCTAssertEqual(leases, 0, "a timed-out shell must hold no lease")
        try await client.shutdown()
        try await rig.stop()
    }

    func testShellWhoseOpenIsConfirmedInTimeIsReturned() async throws {
        let rig = try await LoopbackSSH.start(holdConfirmation: false)
        let client = SSHClient()
        let key = ConnectionKey(host: host, auth: .none, proxyHops: [], forwardAgent: false, agentProvider: nil)
        let connection = try await client.pooledConnection(for: key, keepAliveInterval: nil) { rig.connection(SSHHost(hostname: "127.0.0.1", port: 22, username: "u")) }
        let channel = rig.client
        let host = host
        let slot = ChildChannelSlot()

        let shell = try await client.openLeasedShell(on: connection, key: key, timeout: 5, slot: slot) {
            try await client.createShellSession(on: channel, host: host, slot: slot, initialColumns: 80, initialRows: 24, requestAgentForwarding: false)
        }
        XCTAssertNotNil(shell.leaseHolder)
        await client.disconnect(shell: shell)
        try await client.shutdown()
        try await rig.stop()
    }

    // MARK: Refused requests

    /// Nothing listens on this port, so a reconnect would fail at once.
    private let sharedHost = SSHHost(hostname: "127.0.0.1", port: 1, username: "u")

    /// The rig's connection in the pool, under the lease of another session.
    private func sharedConnection(_ rig: LoopbackSSH, _ client: SSHClient) async throws -> (SSHConnection, ConnectionKey) {
        let host = sharedHost
        let key = ConnectionKey(host: host, auth: .none, proxyHops: [], forwardAgent: false, agentProvider: nil)
        let connection = try await client.pooledConnection(for: key, keepAliveInterval: nil) { rig.connection(host) }
        return (connection, key)
    }

    private func openShell(_ rig: LoopbackSSH, _ client: SSHClient) async throws -> SSHShellSession {
        let host = sharedHost
        let channel = rig.client
        let slot = ChildChannelSlot()
        let key = ConnectionKey(host: host, auth: .none, proxyHops: [], forwardAgent: false, agentProvider: nil)
        let connection = try await client.pooledConnection(for: key, keepAliveInterval: nil) { rig.connection(host) }
        return try await client.openLeasedShell(on: connection, key: key, timeout: 5, slot: slot) {
            try await client.createShellSession(on: channel, host: host, slot: slot, initialColumns: 80, initialRows: 24, requestAgentForwarding: false)
        }
    }

    func testRefusedCommandLeavesTheSharedConnectionOpen() async throws {
        let rig = try await LoopbackSSH.start(holdConfirmation: false, refusing: [.command])
        let client = SSHClient()
        let (connection, key) = try await sharedConnection(rig, client)

        do {
            _ = try await client.executeCommand("true", on: sharedHost, auth: .none)
            XCTFail("a refused command must fail")
        } catch {
            XCTAssertEqual(error as? SSHRequestRefusedError, .command)
        }

        XCTAssertEqual(rig.gate.received, [.command], "a refused command must not be sent again")
        XCTAssertTrue(connection.isActive, "the other session's connection must stay open")
        let tracked = await client.isTracked(connection, for: key)
        XCTAssertTrue(tracked)
        let leases = await client.leaseCount(for: connection)
        XCTAssertEqual(leases, 1, "only the other session's lease remains")
        try await client.shutdown()
        try await rig.stop()
    }

    func testRefusedShellIsReportedAndLeavesTheSharedConnectionOpen() async throws {
        let rig = try await LoopbackSSH.start(holdConfirmation: false, refusing: [.shell])
        let client = SSHClient()
        let (connection, _) = try await sharedConnection(rig, client)

        do {
            let shell = try await openShell(rig, client)
            await shell.close()
            XCTFail("a refused shell must not be handed out as an open one")
        } catch {
            XCTAssertEqual(error as? SSHRequestRefusedError, .shell)
        }

        XCTAssertTrue(connection.isActive)
        let leases = await client.leaseCount(for: connection)
        XCTAssertEqual(leases, 1, "only the other session's lease remains")
        try await client.shutdown()
        try await rig.stop()
    }

    func testShellWithoutATerminalOpensWithANotice() async throws {
        let rig = try await LoopbackSSH.start(holdConfirmation: false, refusing: [.terminal])
        let client = SSHClient()

        let shell = try await openShell(rig, client)
        await shell.close()
        var output = ""
        for await chunk in shell.output {
            output += String(decoding: chunk, as: UTF8.self)
        }

        XCTAssertTrue(output.contains("refused to provide a terminal"), output)
        try await client.shutdown()
        try await rig.stop()
    }
}

private enum SessionRequest {
    case terminal, shell, command
}

/// Answers the requests of a session the way a server does.
private final class SessionAnswers: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    private let gate: ConfirmationGate

    init(gate: ConfirmationGate) { self.gate = gate }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case let event as SSHChannelRequestEvent.PseudoTerminalRequest:
            answer(.terminal, wantReply: event.wantReply, context: context)
        case let event as SSHChannelRequestEvent.ShellRequest:
            answer(.shell, wantReply: event.wantReply, context: context)
        case let event as SSHChannelRequestEvent.ExecRequest:
            answer(.command, wantReply: event.wantReply, context: context)
        default:
            break
        }
    }

    private func answer(_ request: SessionRequest, wantReply: Bool, context: ChannelHandlerContext) {
        gate.record(request)
        guard wantReply else { return }
        if gate.refused.contains(request) {
            context.triggerUserOutboundEvent(ChannelFailureEvent(), promise: nil)
        } else {
            context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
        }
    }
}

/// Holds (or passes) the server's child-channel initializer, which gates
/// NIOSSH's CHANNEL_OPEN_CONFIRMATION.
private final class ConfirmationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [EventLoopPromise<Void>] = []
    private var requests: [SessionRequest] = []
    let hold: Bool
    let refused: Set<SessionRequest>

    init(hold: Bool, refusing refused: Set<SessionRequest>) {
        self.hold = hold
        self.refused = refused
    }

    var heldCount: Int { lock.withLock { held.count } }
    var received: [SessionRequest] { lock.withLock { requests } }

    func record(_ request: SessionRequest) {
        lock.withLock { requests.append(request) }
    }

    func initialize(_ channel: Channel, _ type: SSHChannelType) -> EventLoopFuture<Void> {
        guard hold else {
            return channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(SessionAnswers(gate: self))
            }
        }
        let promise = channel.eventLoop.makePromise(of: Void.self)
        lock.withLock { held.append(promise) }
        return promise.futureResult
    }

    func failAll() {
        let promises = lock.withLock { () -> [EventLoopPromise<Void>] in
            defer { held = [] }
            return held
        }
        promises.forEach { $0.fail(ChannelError.ioOnClosedChannel) }
    }
}

private final class AcceptAllUsers: NIOSSHServerUserAuthenticationDelegate, @unchecked Sendable {
    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .password }
    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
        responsePromise.succeed(.success)
    }
}

private final class AcceptAnyHostKey: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        validationCompletePromise.succeed(())
    }
}

private struct LoopbackSSH: @unchecked Sendable {
    let group: MultiThreadedEventLoopGroup
    let server: Channel
    let client: Channel
    let gate: ConfirmationGate

    static func start(holdConfirmation: Bool, refusing refused: Set<SessionRequest> = []) async throws -> LoopbackSSH {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let gate = ConfirmationGate(hold: holdConfirmation, refusing: refused)
        let hostKey = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())
        let server = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let handler = NIOSSHHandler(
                        role: .server(SSHServerConfiguration(hostKeys: [hostKey], userAuthDelegate: AcceptAllUsers())),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: gate.initialize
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
                            serverAuthDelegate: AcceptAnyHostKey()
                        )),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: nil
                    )
                    try channel.pipeline.syncOperations.addHandler(handler)
                }
            }
            .connect(host: "127.0.0.1", port: port).get()
        return LoopbackSSH(group: group, server: server, client: client, gate: gate)
    }

    func connection(_ host: SSHHost) -> SSHConnection {
        let connection = SSHConnection(host: host, group: group)
        connection.channel = client
        return connection
    }

    func stop() async throws {
        gate.failAll()
        try? await client.close()
        try? await server.close()
        try await group.shutdownGracefully()
    }
}
