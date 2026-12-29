import Foundation
import NIOCore
import NIOEmbedded
@testable import SSHCore
import XCTest

/// #32: one in-flight connect per route; leases are tied to the connection they were taken on.
/// `pooledConnection` is the seam every public connect path (shell, SFTP, exec, forward) goes
/// through; the `establish` closure stands in for the SSH handshake.
final class SSHClientPoolTests: XCTestCase {
    private let host = SSHHost(hostname: "pool.example", port: 22, username: "u")

    private func key() -> ConnectionKey {
        ConnectionKey(host: host, auth: .none, proxyHops: [], forwardAgent: false, agentProvider: nil)
    }

    func testConcurrentConnectsForOneRouteShareOneConnection() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: true)
        let key = key()

        let results = try await withThrowingTaskGroup(of: SSHConnection.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
                }
            }
            // Every caller reaches the pool while the first connect is still open.
            try await factory.waitForAttempts(1)
            try await Task.sleep(nanoseconds: 100_000_000)
            await factory.openGate()
            var all: [SSHConnection] = []
            for try await connection in group { all.append(connection) }
            return all
        }

        let made = await factory.made
        XCTAssertEqual(made.count, 1, "five concurrent callers must trigger one connect")
        XCTAssertTrue(results.allSatisfy { $0 === made[0] })
        let tracked = await client.isTracked(made[0], for: key)
        XCTAssertTrue(tracked)
        let leases = await client.leaseCount(for: made[0])
        XCTAssertEqual(leases, 5, "each caller holds its own lease on the shared connection")
        try await client.shutdown()
    }

    func testEachWaiterGetsTheBannersOfASharedConnectOnceAndInOrder() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: true)
        let key = key()
        let login = HeldLogin()
        let banners = (first: ReceivedBanners(), second: ReceivedBanners(), third: ReceivedBanners())
        let connect = { @Sendable (received: ReceivedBanners) in
            try await client.pooledConnection(for: key, keepAliveInterval: nil, loginBanner: { received.add($0) }) { report in
                login.begin(report)
                return try await factory.make()
            }
        }

        let first = Task { try await connect(banners.first) }
        try await factory.waitForAttempts(1)
        login.show("one")
        login.show("two")
        let second = Task { try await connect(banners.second) }
        let joined = try await eventually { await client.connectWaiterCount(for: key) == 2 }
        XCTAssertTrue(joined)
        XCTAssertEqual(banners.second.all.map(\.text), ["one", "two"], "a caller that joins gets the earlier banners")

        first.cancel()
        _ = await first.result
        login.show("three")
        let third = Task { try await connect(banners.third) }
        let joinedToo = try await eventually { await client.connectWaiterCount(for: key) == 2 }
        XCTAssertTrue(joinedToo)
        await factory.openGate()
        _ = try await second.value
        _ = try await third.value
        login.show("four")

        XCTAssertEqual(banners.first.all.map(\.text), ["one", "two"], "nothing after the cancel")
        XCTAssertEqual(banners.second.all.map(\.text), ["one", "two", "three"], "nothing after the connect ended")
        XCTAssertEqual(banners.third.all.map(\.text), ["one", "two", "three"])
        let attempts = await factory.attempts
        XCTAssertEqual(attempts, 1)
        try await client.shutdown()
    }

    /// Withdrawn trust makes a connect start over, and only the new login counts.
    func testAConnectThatStartsOverReportsOnlyTheBannersOfTheNewLogin() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: true)
        let key = key()
        let logins = (old: HeldLogin(), new: HeldLogin())
        let received = ReceivedBanners()
        let connecting = Task {
            try await client.pooledConnection(for: key, keepAliveInterval: nil, loginBanner: { received.add($0) }) { report in
                if !logins.old.begin(report) { logins.new.begin(report) }
                return try await factory.make()
            }
        }
        try await factory.waitForAttempts(1)
        await client.retireConnections(hostname: host.hostname, port: host.port)
        try await factory.waitForAttempts(2)
        logins.old.show("old")
        logins.new.show("new")
        await factory.openGate()
        _ = try await connecting.value

        XCTAssertEqual(received.all.map(\.text), ["new"])
        try await client.shutdown()
    }

    func testFailedSharedConnectFailsAllJoinersThenRouteIsRetriable() async throws {
        struct Boom: Error {}
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: false)
        let key = key()
        let attempts = AttemptCounter()

        let failures = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    do {
                        _ = try await client.pooledConnection(for: key, keepAliveInterval: nil) {
                            await attempts.bump()
                            try await Task.sleep(nanoseconds: 200_000_000)
                            throw Boom()
                        }
                        return false
                    } catch is Boom {
                        return true
                    } catch {
                        return false
                    }
                }
            }
            var all: [Bool] = []
            for await failed in group { all.append(failed) }
            return all
        }
        XCTAssertEqual(failures, [true, true, true])
        let attemptCount = await attempts.count
        XCTAssertEqual(attemptCount, 1, "joiners share the single failed attempt")

        let retry = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        let tracked = await client.isTracked(retry, for: key)
        XCTAssertTrue(tracked)
        try await client.shutdown()
    }

    func testInvalidatingDeadConnectionDoesNotLetOtherHolderCloseReplacement() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: false)
        let key = key()

        // Two holders (say a shell and an SFTP session) share the first connection.
        let first = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        _ = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }

        // Holder A finds the connection dead and invalidates it; a replacement connects.
        await client.invalidateConnection(for: key, connectionID: first.connectionID)
        let replacement = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        XCTAssertFalse(replacement === first)

        // Holder B releases its lease on the dead connection: a no-op for the replacement.
        await client.releaseConnection(key, connectionID: first.connectionID)

        let replacementTracked = await client.isTracked(replacement, for: key)
        XCTAssertTrue(replacementTracked, "replacement must stay tracked")
        XCTAssertTrue(replacement.isActive, "replacement must not be closed by the old holder")

        // The replacement's own holder still closes it normally.
        await client.releaseConnection(key, connectionID: replacement.connectionID)
        let afterRelease = await client.isTracked(replacement, for: key)
        XCTAssertFalse(afterRelease)
        XCTAssertFalse(replacement.isActive)
        try await client.shutdown()
    }

    func testOldTabDisconnectAfterNetworkResetLeavesNewShellOpen() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: false)
        let key = key()

        // Tab A opens a shell, then networking is disabled and re-enabled.
        let first = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        let shellA = try await makeShell()
        await client.registerShell(shellA, on: first, key: key)
        await client.setNetworkConnectionsAllowed(false)
        await client.setNetworkConnectionsAllowed(true)

        // Tab B opens a new shell on a fresh connection for the same route.
        let second = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        let shellB = try await makeShell()
        await client.registerShell(shellB, on: second, key: key)

        // Tab A disconnects late: it must not touch tab B's connection.
        await client.disconnect(shell: shellA)
        XCTAssertTrue(second.isActive, "an old tab's disconnect must not close a new shell's transport")
        let leases = await client.leaseCount(for: second)
        XCTAssertEqual(leases, 1)
        try await client.shutdown()
    }

    func testReplacementTabDisconnectingFirstReleasesItsOwnConnection() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: false)
        let key = key()

        // Tab A's shell sits on a connection that has dropped; tab B reconnects.
        let first = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        let shellA = try await makeShell()
        await client.registerShell(shellA, on: first, key: key)
        try await first.channel?.close()
        let second = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        let shellB = try await makeShell()
        await client.registerShell(shellB, on: second, key: key)

        // Tab B closes first: its own connection is released and closed.
        await client.disconnect(shell: shellB)
        let secondLeases = await client.leaseCount(for: second)
        XCTAssertEqual(secondLeases, 0)
        XCTAssertFalse(second.isActive, "tab B's connection must close when tab B leaves")
        let firstLeases = await client.leaseCount(for: first)
        XCTAssertEqual(firstLeases, 1, "tab A still holds its own lease")

        // Then tab A closes: only its own lease goes.
        await client.disconnect(shell: shellA)
        let firstAfter = await client.leaseCount(for: first)
        XCTAssertEqual(firstAfter, 0)
        try await client.shutdown()
    }

    func testShellCloseAndDisconnectReleaseOnce() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: false)
        let key = key()

        // A shell and a forward (say) share one connection.
        let connection = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        _ = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        let shell = try await makeShell()
        await client.registerShell(shell, on: connection, key: key)

        // The tab closes the shell, then disconnects it: one release in total.
        await shell.close()
        await client.disconnect(shell: shell)
        let leases = await client.leaseCount(for: connection)
        XCTAssertEqual(leases, 1, "the other holder's lease must survive")
        XCTAssertTrue(connection.isActive)
        try await client.shutdown()
    }

    func testRemoteShellExitReleasesLeaseAndClosesIdleConnection() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: false)
        let key = key()

        let connection = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        // Capture the transport channel now: SSHConnection.channel is cleared while the
        // pool closes it, so polling it would race that write. Channel.isActive is thread-safe.
        let parent = try XCTUnwrap(connection.channel)
        let (shell, child) = try await makeShellWithChannel()
        await client.registerShell(shell, on: connection, key: key)

        // The remote shell exits: its child channel closes, nobody calls close().
        try await child.close()

        let released = try await eventually { await client.leaseCount(for: connection) == 0 }
        XCTAssertTrue(released, "remote exit must release the shell's lease")
        let tracked = await client.isTracked(connection, for: key)
        XCTAssertFalse(tracked)
        let closed = try await eventually { !parent.isActive }
        XCTAssertTrue(closed, "the idle connection closes with its last lease")

        // The tab's later explicit close and disconnect are no-ops.
        await shell.close()
        await client.disconnect(shell: shell)
        try await client.shutdown()
    }

    func testExplicitCloseAfterRemoteShellExitDoesNotReleaseAgain() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: false)
        let key = key()

        // A shell and another holder (say SFTP) share one connection.
        let connection = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        _ = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        let (shell, child) = try await makeShellWithChannel()
        await client.registerShell(shell, on: connection, key: key)

        try await child.close()
        let released = try await eventually { await client.leaseCount(for: connection) == 1 }
        XCTAssertTrue(released, "remote exit must release the shell's lease")

        await shell.close()
        await client.disconnect(shell: shell)
        try await Task.sleep(nanoseconds: 50_000_000)
        let leases = await client.leaseCount(for: connection)
        XCTAssertEqual(leases, 1, "the other holder's lease must survive")
        XCTAssertTrue(connection.isActive)
        try await client.shutdown()
    }

    /// A connect that is under way can have passed the host key check before the trust was withdrawn.
    func testRetiringAServerStartsAConnectInProgressAgain() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: true)
        let key = key()
        let pending = Task {
            try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        }
        try await factory.waitForAttempts(1)

        await client.retireConnections(hostname: "POOL.example", port: 22)
        try await factory.waitForAttempts(2)
        await factory.openGate()
        try await factory.waitForMade(2)

        let connection = try await pending.value
        XCTAssertTrue(connection.isActive)
        let tracked = await client.isTracked(connection, for: key)
        XCTAssertTrue(tracked)
        let leases = await client.leaseCount(for: connection)
        XCTAssertEqual(leases, 1)
        let made = await factory.made
        let abandoned = try XCTUnwrap(made.first { $0 !== connection })
        let closed = try await eventually { !abandoned.isActive }
        XCTAssertTrue(closed, "the result of the first connect must not be used")
        try await client.shutdown()
    }

    func testReleasingLeaseOnEvictedDeadConnectionLeavesReplacementOpen() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: false)
        let key = key()

        let first = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        // The transport drops while a holder still has its lease.
        try await first.channel?.close()
        XCTAssertFalse(first.isActive)

        // The next caller evicts the dead entry and gets a fresh connection.
        let replacement = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        XCTAssertFalse(replacement === first)

        // The old holder lets go of its dead connection.
        await client.releaseConnection(key, connectionID: first.connectionID)
        let tracked = await client.isTracked(replacement, for: key)
        XCTAssertTrue(tracked)
        XCTAssertTrue(replacement.isActive)
        let leases = await client.leaseCount(for: replacement)
        XCTAssertEqual(leases, 1)
        try await client.shutdown()
    }

    func testInvalidatingOldConnectionWhileReplacementConnectsKeepsReplacement() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: false)
        let key = key()

        let first = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        try await first.channel?.close()

        await factory.closeGate()
        let pending = Task {
            try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        }
        try await factory.waitForAttempts(2)
        // The old holder invalidates its dead connection while the replacement is in flight.
        await client.invalidateConnection(for: key, connectionID: first.connectionID)
        await factory.openGate()

        let replacement = try await pending.value
        let tracked = await client.isTracked(replacement, for: key)
        XCTAssertTrue(tracked)
        XCTAssertTrue(replacement.isActive)
        try await client.shutdown()
    }

    func testCancelledJoinerLeavesWithoutDisturbingOthers() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: true, releaseTimeout: nil)
        let key = key()
        addTeardownBlock {
            await factory.openGate()
            try? await client.shutdown()
        }

        let staying = Task {
            try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        }
        try await factory.waitForAttempts(1)
        let returned = XCTestExpectation(description: "The cancelled joiner returns while the handshake is held")
        let leaving = Task {
            defer { returned.fulfill() }
            return try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        }
        let enrolled = try await eventually { await client.connectWaiterCount(for: key) == 2 }
        XCTAssertTrue(enrolled)
        leaving.cancel()
        let result = await XCTWaiter.fulfillment(of: [returned], timeout: 2)
        XCTAssertEqual(result, .completed)
        await factory.openGate()
        do {
            _ = try await leaving.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {}

        let connection = try await staying.value
        let made = await factory.made
        XCTAssertEqual(made.count, 1)
        let leases = await client.leaseCount(for: connection)
        XCTAssertEqual(leases, 1, "the cancelled joiner must not hold a lease")
    }

    func testDisablingNetworkDuringConnectFailsWaitersAndClosesLateResult() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: true)
        let key = key()

        let task = Task {
            try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        }
        try await factory.waitForAttempts(1)
        await client.setNetworkConnectionsAllowed(false)
        do {
            _ = try await task.value
            XCTFail("Expected connectionsDisabled")
        } catch SSHCoreError.connectionsDisabled {}

        await factory.openGate()
        try await factory.waitForMade(1)
        try await Task.sleep(nanoseconds: 100_000_000)
        let made = await factory.made
        let tracked = await client.isTracked(made[0], for: key)
        XCTAssertFalse(tracked)
        XCTAssertFalse(made[0].isActive, "a connect that lands after the pool was dropped must be closed")
        try await client.shutdown()
    }

    func testRetryAfterCancelRunsItsOwnHandshakeAndClosesAbandonedOne() async throws {
        // Decision (round 2, item 5): a retry must not inherit an abandoned
        // handshake, which carries the cancelled caller's credentials (say a
        // mistyped password) and may be stuck on a proxy hop. It runs its own;
        // the abandoned one's late result is closed.
        let client = SSHClient()
        let abandoned = ConnectionFactory(host: host, gate: true)
        let corrected = ConnectionFactory(host: host, gate: false)
        let key = key()

        let first = Task {
            try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await abandoned.make() }
        }
        try await abandoned.waitForAttempts(1)
        first.cancel()
        _ = try? await first.value

        let retry = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await corrected.make() }
        let correctedMade = await corrected.made
        XCTAssertTrue(retry === correctedMade.first, "the retry must use its own establish (credentials)")

        await abandoned.openGate()
        try await abandoned.waitForMade(1)
        try await Task.sleep(nanoseconds: 100_000_000)
        let late = await abandoned.made[0]
        XCTAssertFalse(late.isActive, "the abandoned handshake's late result must be closed")
        let tracked = await client.isTracked(retry, for: key)
        XCTAssertTrue(tracked)
        XCTAssertTrue(retry.isActive)
        let leases = await client.leaseCount(for: retry)
        XCTAssertEqual(leases, 1)
        try await client.shutdown()
    }

    func testCancellingOnlyWaiterAbandonsConnect() async throws {
        let client = SSHClient()
        let factory = ConnectionFactory(host: host, gate: true, releaseTimeout: nil)
        let key = key()
        addTeardownBlock {
            await factory.openGate()
            try? await client.shutdown()
        }

        let returned = XCTestExpectation(description: "The only waiter returns while the handshake is held")
        let task = Task {
            defer { returned.fulfill() }
            return try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        }
        try await factory.waitForAttempts(1)
        task.cancel()
        let result = await XCTWaiter.fulfillment(of: [returned], timeout: 2)
        XCTAssertEqual(result, .completed)
        await factory.openGate()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {}

        // The handshake completes anyway (it ignored cancellation); its connection
        // must be closed, not left tracked with no owner.
        try await factory.waitForMade(1)
        try await Task.sleep(nanoseconds: 100_000_000)
        let made = await factory.made
        let tracked = await client.isTracked(made[0], for: key)
        XCTAssertFalse(tracked)
        XCTAssertFalse(made[0].isActive, "an abandoned connect must not leak an open connection")

        // A new caller starts a fresh connect.
        let fresh = try await client.pooledConnection(for: key, keepAliveInterval: nil) { try await factory.make() }
        XCTAssertFalse(fresh === made[0])
    }
}

/// A shell over a connected, thread-safe testing channel standing in for its SSH child channel.
private func makeShellWithChannel() async throws -> (SSHShellSession, NIOAsyncTestingChannel) {
    let channel = NIOAsyncTestingChannel()
    try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22))
    return (SSHShellSession(channel: channel, output: ShellOutputQueue()), channel)
}

private func makeShell() async throws -> SSHShellSession {
    try await makeShellWithChannel().0
}

/// Polls an actor-isolated condition for up to two seconds.
private func eventually(_ condition: () async -> Bool) async throws -> Bool {
    for _ in 0..<200 {
        if await condition() { return true }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    return await condition()
}

private actor ConnectionFactory {
    struct Timeout: Error {}
    private let host: SSHHost
    private let releaseTimeout: Duration?
    private var open: Bool
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []
    private(set) var attempts = 0
    private(set) var made: [SSHConnection] = []

    init(host: SSHHost, gate: Bool, releaseTimeout: Duration? = .seconds(3)) {
        self.host = host
        self.open = !gate
        self.releaseTimeout = releaseTimeout
    }

    func openGate() {
        open = true
        waiters.forEach { $0.continuation.resume() }
        waiters.removeAll()
    }

    func closeGate() {
        open = false
    }

    private func expire(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume()
    }

    func waitForAttempts(_ count: Int) async throws {
        for _ in 0..<200 where attempts < count {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        if attempts < count { throw Timeout() }
    }

    func waitForMade(_ count: Int) async throws {
        for _ in 0..<200 where made.count < count {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        if made.count < count { throw Timeout() }
    }

    /// Ignores cancellation on purpose, like a handshake already on the wire.
    func make() async throws -> SSHConnection {
        attempts += 1
        if !open {
            let id = UUID()
            await withCheckedContinuation { continuation in
                waiters.append((id, continuation))
                if let releaseTimeout {
                    Task {
                        try? await Task.sleep(for: releaseTimeout)
                        self.expire(id)
                    }
                }
            }
        }
        // NIOAsyncTestingChannel is thread-safe; EmbeddedChannel may only be
        // used from the thread that made it, which actor hops do not honour.
        let channel = NIOAsyncTestingChannel()
        let connection = SSHConnection(host: host, group: channel.eventLoop)
        try await channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22))
        connection.channel = channel
        made.append(connection)
        return connection
    }
}

/// A login that shows a banner when the test says so.
private final class HeldLogin: @unchecked Sendable {
    private let lock = NSLock()
    private var report: LoginBannerCallback?

    /// False when it has begun already.
    @discardableResult
    func begin(_ report: @escaping LoginBannerCallback) -> Bool {
        lock.withLock {
            guard self.report == nil else { return false }
            self.report = report
            return true
        }
    }

    func show(_ text: String) {
        let report = lock.withLock { self.report }
        report?(SSHLoginBanner(hostname: "pool.example", port: 22, text: text))
    }
}

private actor AttemptCounter {
    private(set) var count = 0
    func bump() { count += 1 }
}
