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
    /// Every client that `makeClient` made. Each owns an event loop group, which only `shutdown()` ends.
    private var clients: [SSHClient] = []

    /// Also runs after a test that threw. A second shutdown of the same client does nothing.
    override func tearDown() async throws {
        try await shutDownClients()
    }

    private func shutDownClients() async throws {
        let made = clients
        clients = []
        var failure: (any Error)?
        for client in made {
            do { try await client.shutdown() } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    private func key() -> ConnectionKey {
        ConnectionKey(host: host, auth: .none, proxyHops: [], forwardAgent: false, agentProvider: nil)
    }

    /// `probe` stands in for the keepalive probe: the hanging test transport
    /// never finishes its handshake, so a real keepalive would get no answer.
    private func makeClient(probe: ProbeStub = ProbeStub(answers: false)) -> SSHClient {
        let client = SSHClient(
            reconnectBackoff: .default,
            reconnectSleep: { _ in },
            reconnectRandomFraction: { 0 },
            livenessProbe: { connection, _ in await probe.check(connection) }
        )
        clients.append(client)
        return client
    }

    func testEveryClientIsShutDownAfterAFailedSetup() async throws {
        struct SetupError: Error {}
        let made = [makeClient(probe: ProbeStub(answers: true)), makeClient(probe: ProbeStub(answers: false))]
        for client in made {
            do {
                _ = try await client.pooledConnection(for: key(), keepAliveInterval: nil) { throw SetupError() }
                XCTFail("The setup must fail")
            } catch is SetupError {}
        }

        // What XCTest calls after a test that threw. It must not leave the clients to the test itself.
        try await tearDown()

        XCTAssertTrue(clients.isEmpty)
        for client in made {
            // `shutdown()` returned, so the event loop group has ended too.
            let isShutdown = await client.isShutdown
            XCTAssertTrue(isShutdown)
        }
    }

    /// Session A's transport in the pool, with A's lease and holder.
    private func holderA(_ client: SSHClient) async throws -> (SSHConnection, UUID) {
        let host = host
        let connection = try await client.pooledConnection(for: key(), keepAliveInterval: nil) { try await hangingTransport(host) }
        let holder = await client.beginHolder(on: connection, key: key())
        return (connection, holder)
    }

    func testChildOpenTimeoutKeepsSharedTransportAndOtherHolder() async throws {
        let probe = ProbeStub(answers: true)
        let client = makeClient(probe: probe)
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
        XCTAssertEqual(reconnects.shellOpens, 2, "B's retry opened a second child on the kept transport")
        XCTAssertEqual(probe.calls, 1, "the keep decision waited for one answered probe")

        // A's holder is intact: releasing it gives back the last lease.
        await client.releaseHolder(holder)
        let afterRelease = await client.leaseCount(for: connection)
        XCTAssertEqual(afterRelease, 0)
        try await client.shutdown()
    }

    /// The file session never opens and its channel never closes, so only the
    /// failed open itself can give back the lease of each of its two attempts.
    func testFailedSFTPOpenReleasesItsLeaseOnlyOnce() async throws {
        let client = makeClient(probe: ProbeStub(answers: true))
        let (connection, _) = try await holderA(client)

        do {
            _ = try await client.openSFTP(on: host, auth: .none, timeouts: timeouts)
            XCTFail("the file session must time out")
        } catch SSHCoreError.timeout {
        }

        let leases = await client.leaseCount(for: connection)
        XCTAssertEqual(leases, 1, "A's lease must stay and no other")
        XCTAssertTrue(connection.isActive)
        try await client.shutdown()
    }

    /// Finding 1: a transport that still reports active but whose probe goes
    /// unanswered (black-holed path) must be dropped and reconnected on retry.
    func testUnansweredProbeInvalidatesLiveLookingTransportAndReconnects() async throws {
        let probe = ProbeStub(answers: false)
        let client = makeClient(probe: probe)
        let (connection, _) = try await holderA(client)
        let reconnects = ProgressCounter()

        do {
            _ = try await client.openShell(on: host, auth: .none, timeouts: timeouts, progress: { reconnects.record($0) })
            XCTFail("the reconnect to a refusing port must fail")
        } catch {
            if case SSHCoreError.timeout = error { XCTFail("retry reused the dead transport instead of reconnecting") }
        }

        XCTAssertEqual(probe.calls, 1)
        XCTAssertGreaterThanOrEqual(reconnects.transportConnects, 1, "an unanswered probe must lead to a reconnect")
        let tracked = await client.isTracked(connection, for: key())
        XCTAssertFalse(tracked, "the unanswered transport must be invalidated")
        XCTAssertFalse(connection.isActive)
        try await client.shutdown()
    }

    /// #60: a registered shell answers a connection check from the transport
    /// keepalive alone, with no terminal output; an unanswered probe, a closed
    /// shell and an unregistered shell all report false.
    func testShellConnectionLivenessFollowsTransportProbe() async throws {
        for answers in [true, false] {
            let probe = ProbeStub(answers: answers)
            let client = makeClient(probe: probe)
            let connection = try await hangingTransport(host)
            let shellChannel = NIOAsyncTestingChannel()
            try await shellChannel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 22))
            let shell = SSHShellSession(channel: shellChannel, output: ShellOutputQueue())

            let unregistered = await shell.checkConnectionLiveness()
            XCTAssertFalse(unregistered, "no transport probe wired")
            await client.registerShell(shell, on: connection, key: key())

            let alive = await shell.checkConnectionLiveness()
            XCTAssertEqual(alive, answers)
            XCTAssertEqual(probe.calls, 1)

            await shell.close()
            let afterClose = await shell.checkConnectionLiveness()
            XCTAssertFalse(afterClose)
            XCTAssertEqual(probe.calls, 1, "a closed shell must not probe")
            _ = try? await shellChannel.finish(acceptAlreadyClosed: true)
            await connection.close()
        }
    }

    /// The real probe reports false at once, without hanging, when the
    /// channel it is handed is not live.
    func testLivenessCheckWithoutLiveChannelIsFalse() async throws {
        let connection = SSHConnection(host: host, group: EmbeddedEventLoop())
        let probeChannel = NIOAsyncTestingChannel()
        let alive = await connection.checkLiveness(on: probeChannel, deadline: 0.1)
        XCTAssertFalse(alive)
        _ = try? await probeChannel.finish(acceptAlreadyClosed: true)
    }

    /// Finding 3: the real probe returns false by its Swift-side backstop
    /// even when the loop never runs its deadline (the test loop never
    /// advances time and the keepalive gets no answer).
    func testLivenessCheckReturnsWhenLoopNeverFiresDeadline() async throws {
        let connection = try await hangingTransport(host)
        let channel = try XCTUnwrap(connection.channel as? NIOAsyncTestingChannel)
        let started = Date()
        let alive = await connection.checkLiveness(on: channel, deadline: 0.1)
        XCTAssertFalse(alive)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 1.0, "returned by the backstop, not an early failure")
        // Runs the frozen deadline so it no longer retains the channel.
        _ = try? await channel.finish(acceptAlreadyClosed: true)
    }

    /// New HIGH: the loop runs the probe 1.2 s late. Its 0.5 s window runs
    /// to about 1.7 s, past the old call-anchored backstop at 1.5 s, so the
    /// backstop must time a started probe from its start. Nothing answers
    /// here, so it gives up at start + 2.5 s.
    func testLateStartedProbeKeepsItsWindow() async throws {
        let connection = try await hangingTransport(host)
        let channel = try XCTUnwrap(connection.channel as? NIOAsyncTestingChannel)
        let loopBusy = Flag()
        let blocker = Task {
            try await channel.testingEventLoop.executeInContext {
                loopBusy.set()
                Thread.sleep(forTimeInterval: 1.2)
            }
        }
        while !loopBusy.isSet { try await Task.sleep(nanoseconds: 10_000_000) }
        let started = Date()
        let alive = await connection.checkLiveness(on: channel, deadline: 0.5)
        XCTAssertFalse(alive)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 3.0, "the backstop cut a late-started probe short")
        try await blocker.value
        _ = try? await channel.finish(acceptAlreadyClosed: true)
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

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

private final class ProbeStub: @unchecked Sendable {
    private let lock = NSLock()
    private let answers: Bool
    private var count = 0

    init(answers: Bool) { self.answers = answers }

    func check(_ connection: SSHConnection) async -> Bool {
        lock.withLock { count += 1 }
        return answers
    }

    var calls: Int { lock.withLock { count } }
}

private final class ProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var connects = 0
    private var opens = 0

    func record(_ progress: SSHConnectionProgress) {
        switch progress {
        case .connectingTransport: lock.withLock { connects += 1 }
        case .openingShell: lock.withLock { opens += 1 }
        default: break
        }
    }

    var transportConnects: Int { lock.withLock { connects } }
    var shellOpens: Int { lock.withLock { opens } }
}
