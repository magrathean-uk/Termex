import Foundation
import NIOCore
import NIOEmbedded
@testable import SSHCore
import XCTest

/// #51: a shell whose child channel finishes opening after the open timed out
/// or its caller was cancelled must be closed at once, never left open on the
/// shared connection, and must hold no pool lease.
final class SSHClientLateChannelTests: XCTestCase {
    private let host = SSHHost(hostname: "late.example", port: 22, username: "u")

    private func key() -> ConnectionKey {
        ConnectionKey(host: host, proxyHops: [], forwardAgent: false, agentProvider: nil)
    }

    /// Two leases on one connection: the shell open under test, and another
    /// holder (say an SFTP session) that keeps the connection up, so a leaked
    /// channel is not closed for free with its parent.
    private func sharedConnection(_ client: SSHClient) async throws -> SSHConnection {
        let key = key()
        let host = host
        let connection = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await makeConnection(host) }
        _ = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await makeConnection(host) }
        return connection
    }

    func testShellThatOpensAfterTimeoutIsClosedAndHoldsNoLease() async throws {
        let client = SSHClient()
        let connection = try await sharedConnection(client)
        let late = LateShell(delay: 0.4)

        do {
            _ = try await client.openLeasedShell(on: connection, key: key(), timeout: 0.1, slot: late.slot) { try await late.open() }
            XCTFail("the open must time out")
        } catch SSHCoreError.timeout {
        }

        // The child channel exists but the open is still pending: the timeout closes it now.
        let child = try await late.waitForChannel()
        let closedAtTimeout = try await eventually(seconds: 0.25) { !child.isActive }
        XCTAssertTrue(closedAtTimeout, "a pending child channel must be closed when the open times out")
        // Then the open completes late: the session is closed and never registered.
        let session = try await late.waitForSession()
        XCTAssertNil(session.leaseHolder, "a late shell must never be registered")
        let leases = await client.leaseCount(for: connection)
        XCTAssertEqual(leases, 1, "only the other holder's lease may remain")
        XCTAssertTrue(connection.isActive, "the shared connection stays up for its other holder")
        try await client.shutdown()
    }

    func testShellThatOpensAfterCallerCancelIsClosedAndHoldsNoLease() async throws {
        let client = SSHClient()
        let connection = try await sharedConnection(client)
        let late = LateShell(delay: 1.0)
        let key = key()

        let started = Date()
        let open = Task {
            try await client.openLeasedShell(on: connection, key: key, timeout: 10, slot: late.slot) { try await late.open() }
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        open.cancel()
        do {
            let shell = try await open.value
            await shell.close()
            XCTFail("a cancelled caller must not get a shell")
        } catch is CancellationError {
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.8, "cancel must end the open before the channel opens")

        let child = try await late.waitForChannel()
        let closed = try await eventually { !child.isActive }
        XCTAssertTrue(closed, "a shell that opens after the cancel must be closed at once")
        let leases = await client.leaseCount(for: connection)
        XCTAssertEqual(leases, 1, "only the other holder's lease may remain")
        XCTAssertTrue(connection.isActive)
        try await client.shutdown()
    }

    func testShellThatOpensInTimeIsRegisteredAndKeepsItsLease() async throws {
        let client = SSHClient()
        let connection = try await sharedConnection(client)
        let late = LateShell(delay: 0)

        let shell = try await client.openLeasedShell(on: connection, key: key(), timeout: 5, slot: late.slot) { try await late.open() }
        let child = try await late.waitForChannel()
        XCTAssertTrue(child.isActive)
        XCTAssertNotNil(shell.leaseHolder)
        let leases = await client.leaseCount(for: connection)
        XCTAssertEqual(leases, 2)

        await client.disconnect(shell: shell)
        let after = await client.leaseCount(for: connection)
        XCTAssertEqual(after, 1)
        try await client.shutdown()
    }

    func testChildChannelAdoptedAfterAbandonIsClosed() async throws {
        let slot = ChildChannelSlot()
        slot.abandon()
        let channel = NIOAsyncTestingChannel()
        try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22))
        XCTAssertFalse(slot.adopt(channel), "an abandoned open must refuse its late channel")
        let closed = try await eventually { !channel.isActive }
        XCTAssertTrue(closed)
    }

    func testAbandonClosesChildChannelAlreadyAdopted() async throws {
        let slot = ChildChannelSlot()
        let channel = NIOAsyncTestingChannel()
        try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22))
        XCTAssertTrue(slot.adopt(channel))
        XCTAssertTrue(channel.isActive)
        slot.abandon()
        let closed = try await eventually { !channel.isActive }
        XCTAssertTrue(closed)
    }
}

/// A shell open that, like the real one, adopts its child channel into the
/// open's slot first, then ignores cancellation and finishes after `delay`.
private final class LateShell: @unchecked Sendable {
    let slot = ChildChannelSlot()
    private let delay: TimeInterval
    private let lock = NSLock()
    private var channel: Channel?
    private var session: SSHShellSession?

    init(delay: TimeInterval) {
        self.delay = delay
    }

    func open() async throws -> SSHShellSession {
        let channel = NIOAsyncTestingChannel()
        try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22))
        _ = slot.adopt(channel)
        lock.withLock { self.channel = channel }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { continuation.resume() }
        }
        let (output, continuation) = AsyncStream<[UInt8]>.makeStream()
        let session = SSHShellSession(channel: channel, output: output, continuation: continuation)
        lock.withLock { self.session = session }
        return session
    }

    func waitForSession() async throws -> SSHShellSession {
        for _ in 0..<300 {
            if let session = lock.withLock({ self.session }) { return session }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw SSHCoreError.timeout
    }

    func waitForChannel() async throws -> Channel {
        for _ in 0..<300 {
            if let channel = lock.withLock({ self.channel }) { return channel }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw SSHCoreError.timeout
    }
}

private func makeConnection(_ host: SSHHost) async throws -> SSHConnection {
    let channel = NIOAsyncTestingChannel()
    let connection = SSHConnection(host: host, group: channel.eventLoop)
    try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22))
    connection.channel = channel
    return connection
}

private func eventually(seconds: TimeInterval = 2, _ condition: () async -> Bool) async throws -> Bool {
    for _ in 0..<Int(seconds * 100) {
        if await condition() { return true }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    return await condition()
}
