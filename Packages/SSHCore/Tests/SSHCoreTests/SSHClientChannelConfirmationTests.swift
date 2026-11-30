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
        let key = ConnectionKey(host: host, proxyHops: [], forwardAgent: false, agentProvider: nil)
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
        let key = ConnectionKey(host: host, proxyHops: [], forwardAgent: false, agentProvider: nil)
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
}

/// Holds (or passes) the server's child-channel initializer, which gates
/// NIOSSH's CHANNEL_OPEN_CONFIRMATION.
private final class ConfirmationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [EventLoopPromise<Void>] = []
    let hold: Bool

    init(hold: Bool) { self.hold = hold }

    var heldCount: Int { lock.withLock { held.count } }

    func initialize(_ channel: Channel, _ type: SSHChannelType) -> EventLoopFuture<Void> {
        guard hold else { return channel.eventLoop.makeSucceededFuture(()) }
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

    static func start(holdConfirmation: Bool) async throws -> LoopbackSSH {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let gate = ConfirmationGate(hold: holdConfirmation)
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
