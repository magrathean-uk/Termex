import Foundation
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
@testable import SSHCore
import XCTest

/// #56: a child-channel open that times out on a shared transport that is
/// still up must not invalidate it under its other holders. Driven through
/// the public openShell retry path. The pooled transport carries a real client
/// NIOSSHHandler whose handshake never completes, so its child open hangs
/// until the shell-open deadline, as a slow server would make it.
/// Reconnects go to 127.0.0.1:1, which refuses at once.
final class SSHClientSharedTransportTimeoutTests: XCTestCase {
    private let host = SSHHost(hostname: "127.0.0.1", port: 1, username: "u")
    private let timeouts = SSHConnectionTimeouts(transportConnect: 1, interactiveHandshake: 1, shellChannelOpen: 0.3)

    private func key() -> ConnectionKey {
        ConnectionKey(host: host, proxyHops: [], forwardAgent: false)
    }

    private func makeClient() -> SSHClient {
        SSHClient(reconnectBackoff: .default, reconnectSleep: { _ in }, reconnectRandomFraction: { 0 })
    }

    /// Session A's transport in the pool, with A's lease and holder.
    private func holderA(_ client: SSHClient) async throws -> (SSHConnection, UUID) {
        let host = host
        let connection = try await client.pooledConnection(for: key(), keepAliveInterval: nil) { try await hangingTransport(host) }
        let holder = await client.beginHolder(on: connection, key: key())
        return (connection, holder)
    }

    func testChildOpenTimeoutKeepsSharedTransportAndOtherHolder() async throws {
        let client = makeClient()
        let (connection, holder) = try await holderA(client)
        let reconnects = ProgressCounter()

        do {
            _ = try await client.openShell(on: host, auth: .none, timeouts: timeouts, progress: { reconnects.record($0) })
            XCTFail("session B's child open must time out")
        } catch SSHCoreError.timeout {
        }

        XCTAssertTrue(connection.isActive, "A's live transport must stay open")
        let tracked = await client.isTracked(connection, for: key())
        XCTAssertTrue(tracked, "A's transport must stay pooled")
        let leases = await client.leaseCount(for: connection)
        XCTAssertEqual(leases, 1, "only A's lease remains; B's leases were released")
        XCTAssertEqual(reconnects.transportConnects, 0, "B retried on the existing transport, no reconnect")

        // A's holder is intact: releasing it gives back the last lease.
        await client.releaseHolder(holder)
        let afterRelease = await client.leaseCount(for: connection)
        XCTAssertEqual(afterRelease, 0)
        try await client.shutdown()
    }

    func testDeadSharedTransportStillReconnects() async throws {
        let client = makeClient()
        let (connection, _) = try await holderA(client)
        let reconnects = ProgressCounter()
        let host = host
        let timeouts = timeouts

        let open = Task {
            try await client.openShell(on: host, auth: .none, timeouts: timeouts, progress: { reconnects.record($0) })
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        try await connection.channel?.close()

        do {
            _ = try await open.value
            XCTFail("the reconnect to a refusing port must fail")
        } catch {
            if case SSHCoreError.timeout = error { XCTFail("expected the reconnect's failure, got the child-open timeout") }
        }

        XCTAssertGreaterThanOrEqual(reconnects.transportConnects, 1, "a dead transport must be replaced by a reconnect")
        let tracked = await client.isTracked(connection, for: key())
        XCTAssertFalse(tracked, "the dead transport must be invalidated")
        let leases = await client.leaseCount(for: connection)
        XCTAssertEqual(leases, 0)
        try await client.shutdown()
    }
}

private func hangingTransport(_ host: SSHHost) async throws -> SSHConnection {
    let channel = NIOAsyncTestingChannel()
    let handler = NIOSSHHandler(
        role: .client(SSHClientConfiguration(userAuthDelegate: NoUserAuth(), serverAuthDelegate: AnyHostKey())),
        allocator: channel.allocator,
        inboundChildChannelInitializer: nil
    )
    try await channel.pipeline.addHandler(handler)
    try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22))
    let connection = SSHConnection(host: host, group: channel.eventLoop)
    connection.channel = channel
    return connection
}

private final class NoUserAuth: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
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

private final class ProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var connects = 0

    func record(_ progress: SSHConnectionProgress) {
        guard case .connectingTransport = progress else { return }
        lock.withLock { connects += 1 }
    }

    var transportConnects: Int { lock.withLock { connects } }
}
