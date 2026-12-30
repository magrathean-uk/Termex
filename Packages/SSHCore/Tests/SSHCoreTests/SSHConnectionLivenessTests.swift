import Foundation
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
@testable import SSHCore
import XCTest

/// Keepalives and liveness probes on a transport that never answers one: a
/// real client NIOSSHHandler whose handshake does not complete. The loop's
/// clock only moves when a test moves it.
final class SSHConnectionLivenessTests: XCTestCase {
    func testPeriodicKeepAliveInsideTheWindowDoesNotStopTheProbe() async throws {
        let (connection, channel) = try await silentTransport()
        connection.applyKeepAlive(interval: 2)
        connection.probeLiveness(deadline: 5)

        await channel.testingEventLoop.advanceTime(by: .milliseconds(4900))
        XCTAssertTrue(channel.isActive)
        await channel.testingEventLoop.advanceTime(by: .milliseconds(100))
        XCTAssertFalse(channel.isActive, "the unanswered probe must close the connection at its deadline")
        await end(connection, channel)
    }

    func testOverlappingProbesEachKeepTheirDeadline() async throws {
        let (connection, channel) = try await silentTransport()
        connection.probeLiveness(deadline: 5)
        await channel.testingEventLoop.advanceTime(by: .seconds(3))
        connection.probeLiveness(deadline: 5)

        await channel.testingEventLoop.advanceTime(by: .seconds(2))
        XCTAssertFalse(channel.isActive, "the first probe must not wait for the second one")
        await end(connection, channel)
    }

    func testDataDuringTheProbeAnswersIt() async throws {
        let (connection, channel) = try await silentTransport()
        let server = Task {
            while !Task.isCancelled {
                try await channel.writeInbound(ByteBuffer(string: "S"))
                await channel.testingEventLoop.advanceTime(by: .seconds(1))
                try await Task.sleep(nanoseconds: 5_000_000)
            }
        }

        let alive = await connection.checkLiveness(on: channel, deadline: 5)
        server.cancel()
        _ = await server.result

        XCTAssertTrue(alive, "a server that still sends is alive, even without a reply to the keepalive")
        XCTAssertTrue(channel.isActive)
        await end(connection, channel)
    }

    /// What a dead path delivered earlier can still wait in the socket.
    func testDataReadAsTheProbeStartsDoesNotAnswerIt() async throws {
        let (connection, channel) = try await silentTransport()
        connection.probeLiveness(deadline: 5)
        try await channel.writeInbound(ByteBuffer(string: "S"))

        await channel.testingEventLoop.advanceTime(by: .seconds(5))
        XCTAssertFalse(channel.isActive)
        await end(connection, channel)
    }

    func testPeriodicKeepAliveClosesOnlyASilentConnection() async throws {
        let (connection, channel) = try await silentTransport()
        connection.applyKeepAlive(interval: 30)

        // Ticks at 30, 60, 90 and 120 s; data follows each within its 10 s.
        await channel.testingEventLoop.advanceTime(by: .seconds(1))
        for _ in 0..<4 {
            await channel.testingEventLoop.advanceTime(by: .seconds(30))
            try await channel.writeInbound(ByteBuffer(string: "S"))
        }
        await channel.testingEventLoop.advanceTime(by: .seconds(9))
        XCTAssertTrue(channel.isActive, "data after a keepalive counts as its answer")

        // Then silence: the ticks at 150, 180 and 210 s are missed.
        await channel.testingEventLoop.advanceTime(by: .seconds(89))
        XCTAssertTrue(channel.isActive)
        await channel.testingEventLoop.advanceTime(by: .seconds(1))
        XCTAssertFalse(channel.isActive, "three misses in a row close the connection")
        await end(connection, channel)
    }

    /// Two profiles for one server can ask for different intervals, and a login test asks for none.
    func testAnotherUserOfTheConnectionDoesNotWeakenTheKeepAlive() async throws {
        let (connection, channel) = try await silentTransport()
        connection.applyKeepAlive(interval: 60)
        let client = SSHClient()
        let key = ConnectionKey(host: connection.host, auth: .none, proxyHops: [], forwardAgent: false, agentProvider: nil)
        let intervals: [TimeInterval?] = [60, 30, nil, 90]
        for interval in intervals {
            _ = try await client.pooledConnection(for: key, keepAliveInterval: interval) { connection }
        }

        // With 30 s, the ticks at 30, 60 and 90 s are missed, each after 10 s.
        await channel.testingEventLoop.advanceTime(by: .seconds(99))
        XCTAssertTrue(channel.isActive)
        await channel.testingEventLoop.advanceTime(by: .seconds(1))
        XCTAssertFalse(channel.isActive, "the shortest interval that was asked for must stay")
        try await client.shutdown()
        await end(connection, channel)
    }

    /// The keepalive sent at 30 s has its deadline at 40 s, when the shorter interval already applies.
    func testAnOldDeadlineDoesNotCountAgainstAShorterInterval() async throws {
        let (connection, channel) = try await silentTransport()
        connection.applyKeepAlive(interval: 30)
        let client = SSHClient()
        let key = ConnectionKey(host: connection.host, auth: .none, proxyHops: [], forwardAgent: false, agentProvider: nil)
        _ = try await client.pooledConnection(for: key, keepAliveInterval: 30) { connection }
        await channel.testingEventLoop.advanceTime(by: .seconds(31))

        try await withThrowingTaskGroup(of: Void.self) { group in
            let intervals: [TimeInterval?] = [5, 5, nil, 60, 5, 20, 5]
            for interval in intervals {
                group.addTask {
                    _ = try await client.pooledConnection(for: key, keepAliveInterval: interval) { connection }
                }
            }
            try await group.waitForAll()
        }

        // With 5 s, the ticks at 36, 41 and 46 s are missed, each after 5 s.
        await channel.testingEventLoop.advanceTime(by: .milliseconds(19_900))
        XCTAssertTrue(channel.isActive, "the keepalive of the old interval must not count as a miss")
        await channel.testingEventLoop.advanceTime(by: .milliseconds(100))
        XCTAssertFalse(channel.isActive, "three misses at the new interval close the connection")
        try await client.shutdown()
        await end(connection, channel)
    }

    /// The other tests use a server that never replies. This one answers, as a real one does.
    func testAnsweredKeepAlivesKeepTheConnectionOpen() async throws {
        let server = try await LoopbackSSHServer.start()
        let client = SSHClient()
        await client.setHostKeyValidator(PinnedHostKeys(server))
        let (shell, connection) = try await session(client, server, keepAliveInterval: 1)
        connection.applyKeepAlive(interval: 0.5, minimumInterval: 0.5)

        let channel = try XCTUnwrap(connection.channel)
        let alive = await connection.checkLiveness(on: channel, deadline: 3)
        XCTAssertTrue(alive, "the server answers the probe")
        // Three missed replies would close the connection after two seconds.
        try await Task.sleep(nanoseconds: 3_000_000_000)
        XCTAssertTrue(connection.isActive)
        XCTAssertNil(shell.end)

        server.goSilent()
        let closed = try await waitUntil(seconds: 10) { !connection.isActive }
        XCTAssertTrue(closed, "a silent server must be noticed")
        try await client.shutdown()
        try await server.stop()
    }

    func testProbingAllConnectionsClosesOnlyTheDeadOnes() async throws {
        let healthy = try await LoopbackSSHServer.start()
        let dead = try await LoopbackSSHServer.start()
        let client = SSHClient(
            reconnectBackoff: .default,
            reconnectSleep: { try await Task.sleep(nanoseconds: UInt64(max($0, 0) * 1_000_000_000)) },
            reconnectRandomFraction: { Double.random(in: -1...1) },
            livenessProbe: { await $0.checkLiveness(on: $1, deadline: 1.5) }
        )
        await client.setHostKeyValidator(PinnedHostKeys(healthy, dead))
        let (healthyShell, healthyConnection) = try await session(client, healthy, keepAliveInterval: nil)
        let (deadShell, deadConnection) = try await session(client, dead, keepAliveInterval: nil)

        dead.goSilent()
        await client.probeAllConnections()

        XCTAssertFalse(deadConnection.isActive, "the result is known when the call returns")
        let ended = try await waitUntil { deadShell.end != nil }
        XCTAssertTrue(ended)
        XCTAssertEqual(deadShell.end, .connectionLost)
        XCTAssertTrue(healthyConnection.isActive)
        XCTAssertNil(healthyShell.end)
        try await client.shutdown()
        try await healthy.stop()
        try await dead.stop()
    }

    /// An open shell and the pooled connection under it.
    private func session(
        _ client: SSHClient,
        _ server: LoopbackSSHServer,
        keepAliveInterval: TimeInterval?
    ) async throws -> (SSHShellSession, SSHConnection) {
        let auth = SSHAuthentication.password(LoopbackSSHServer.password)
        let shell = try await client.openShell(on: server.host, auth: auth, keepAliveInterval: keepAliveInterval)
        let key = ConnectionKey(host: server.host, auth: auth, proxyHops: [], forwardAgent: false, agentProvider: nil)
        let connection = try await client.pooledConnection(for: key, keepAliveInterval: keepAliveInterval) {
            throw SSHCoreError.connectionLost
        }
        return (shell, connection)
    }

    private func silentTransport() async throws -> (SSHConnection, NIOAsyncTestingChannel) {
        let channel = NIOAsyncTestingChannel()
        let connection = SSHConnection(host: SSHHost(hostname: "quiet.example", port: 22, username: "u"), group: channel.eventLoop)
        let handler = NIOSSHHandler(
            role: .client(SSHClientConfiguration(userAuthDelegate: NoOffer(), serverAuthDelegate: AnyHostKey())),
            allocator: channel.allocator,
            inboundChildChannelInitializer: nil
        )
        try await channel.pipeline.addHandler(InboundActivityHandler(connection: connection))
        try await channel.pipeline.addHandler(handler)
        try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22))
        connection.channel = channel
        return (connection, channel)
    }

    private func end(_ connection: SSHConnection, _ channel: NIOAsyncTestingChannel) async {
        await connection.close()
        _ = try? await channel.finish(acceptAlreadyClosed: true)
    }
}

private final class NoOffer: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        nextChallengePromise.succeed(nil)
    }
}

private final class AnyHostKey: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        validationCompletePromise.succeed(())
    }
}
