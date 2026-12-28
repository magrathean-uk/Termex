import Foundation
import SSHCore
import SwiftData
import XCTest
@testable import Termex

/// Demo forwards with stand-ins for the preview listener: nothing here opens a port.
@MainActor
final class DemoForwardTests: XCTestCase {
    private let local = SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetHost: "localhost", targetPort: 3000)
    private lazy var listeners = FakeDemoListeners()

    // MARK: - Start

    func testLocalForwardIsActiveOnlyAfterItsListenerIsReady() async throws {
        let engine = makeEngine()
        let start = Task { await engine.startForward(self.local, source: .preview) }
        try await waitForAttempts(1)
        assertRow(of: engine, is: .starting)
        XCTAssertEqual(engine.activeForwards.first?.actionTitle, "Stop")
        XCTAssertNil(engine.forwardError, "a start under way is no fault")

        listeners.attempts[0].report(.ready)
        let started = await start.value
        XCTAssertEqual(started?.status, .active)
        assertRow(of: engine, is: .active)
        XCTAssertFalse(listeners.attempts[0].isStopped)
        engine.disconnect()
    }

    func testListenerThatCannotBeMadeLeavesARowToRetry() async throws {
        let engine = makeEngine()
        listeners.refuses = true
        let refused = await engine.startForward(local, source: .manual)
        XCTAssertNil(refused)
        assertRow(of: engine, is: .error)
        let failed = try XCTUnwrap(engine.activeForwards.first)
        XCTAssertEqual(engine.forwardError, failed.lastError)

        // A second refusal keeps one row, and a retry that works replaces it.
        let refusedAgain = await engine.retryForward(failed)
        XCTAssertNil(refusedAgain)
        assertRow(of: engine, is: .error)

        listeners.refuses = false
        let row = try XCTUnwrap(engine.activeForwards.first)
        let retry = Task { await engine.retryForward(row) }
        try await waitForAttempts(1)
        assertRow(of: engine, is: .starting)
        listeners.attempts[0].report(.ready)
        let retried = await retry.value
        XCTAssertEqual(retried?.status, .active)
        assertRow(of: engine, is: .active)
        XCTAssertNil(engine.forwardError)
        engine.disconnect()
    }

    func testRemoteAndDynamicForwardsAreSimulatedWithoutAListener() async {
        let engine = makeEngine()
        _ = await engine.startForward(
            SSHForward(kind: .remote, bindAddress: "127.0.0.1", bindPort: 9000, targetHost: "localhost", targetPort: 3000),
            source: .manual
        )
        _ = await engine.startForward(SSHForward(kind: .dynamic, bindAddress: "127.0.0.1", bindPort: 1080), source: .manual)
        XCTAssertEqual(engine.activeForwards.map(\.status), [.active, .active])
        XCTAssertTrue(engine.activeForwards.allSatisfy { ForwardWebPreviewPlanner.previewURL(for: $0) == nil })
        XCTAssertTrue(listeners.attempts.isEmpty)
        engine.disconnect()
    }

    // MARK: - Failures reported later

    func testFailureBeforeReadyShowsAnErrorAndALateReadyChangesNothing() async throws {
        let engine = makeEngine()
        let start = Task { await engine.startForward(self.local, source: .preview) }
        try await waitForAttempts(1)
        listeners.attempts[0].report(.failed)
        let started = await start.value
        XCTAssertNil(started, "a failed start must not open the preview")
        assertRow(of: engine, is: .error)
        XCTAssertNotNil(engine.forwardError)
        XCTAssertTrue(listeners.attempts[0].isStopped)

        listeners.attempts[0].report(.ready)
        assertRow(of: engine, is: .error)
        engine.disconnect()
    }

    func testListenerThatEndsLaterWithdrawsThePreviewUntilARetry() async throws {
        let engine = makeEngine()
        let row = try await startReady(local, on: engine)
        listeners.attempts[0].report(.failed)
        assertRow(of: engine, is: .error)
        XCTAssertNotNil(engine.forwardError)
        XCTAssertTrue(listeners.attempts[0].isStopped)

        let retry = Task { await engine.retryForward(row) }
        try await waitForAttempts(2)
        listeners.attempts[0].report(.failed)
        assertRow(of: engine, is: .starting)
        listeners.attempts[1].report(.ready)
        let retried = await retry.value
        XCTAssertNotNil(retried)
        assertRow(of: engine, is: .active)
        XCTAssertNil(engine.forwardError)
        engine.disconnect()
    }

    func testStartingAnotherForwardKeepsTheMessageOfAFailedOne() async throws {
        let engine = makeEngine()
        listeners.refuses = true
        _ = await engine.startForward(local, source: .manual)
        let message = try XCTUnwrap(engine.forwardError)
        listeners.refuses = false
        var other = local
        other.bindPort = 9090
        _ = try await startReady(other, on: engine)
        XCTAssertEqual(engine.activeForwards.map(\.status), [.error, .active])
        XCTAssertEqual(engine.forwardError, message)
        engine.disconnect()
    }

    // MARK: - Stop and disconnect

    func testStopBeforeReadyEndsTheStartAndClosesTheListener() async throws {
        let engine = makeEngine()
        let start = Task { await engine.startForward(self.local, source: .preview) }
        try await waitForAttempts(1)
        await engine.stopForward(try XCTUnwrap(engine.activeForwards.first))
        let started = await start.value
        XCTAssertNil(started)
        XCTAssertTrue(engine.activeForwards.isEmpty)
        XCTAssertTrue(listeners.attempts[0].isStopped)

        listeners.attempts[0].report(.ready)
        listeners.attempts[0].report(.failed)
        XCTAssertTrue(engine.activeForwards.isEmpty)
        XCTAssertNil(engine.forwardError)
        engine.disconnect()
    }

    func testDisconnectEndsAStartAndTheRestOfTheConfiguredForwards() async throws {
        let engine = makeEngine(configuredPorts: [8080, 9090])
        try startSession(engine)
        try await waitForAttempts(1)
        assertRow(of: engine, is: .starting)
        engine.disconnect()
        XCTAssertTrue(engine.activeForwards.isEmpty)
        XCTAssertTrue(listeners.attempts[0].isStopped)
        listeners.attempts[0].report(.ready)
        await settle()
        XCTAssertTrue(engine.activeForwards.isEmpty)
        XCTAssertEqual(listeners.attempts.count, 1, "the second forward started after the disconnect")
    }

    func testExitDuringAStartStartsNoMoreConfiguredForwards() async throws {
        let engine = makeEngine(configuredPorts: [8080, 9090])
        try startSession(engine)
        try await waitForAttempts(1)
        try await exitShell(of: engine)
        listeners.attempts[0].report(.ready)
        await settle()
        XCTAssertEqual(listeners.attempts.count, 1, "the second forward started after the session ended")
        engine.disconnect()
        XCTAssertTrue(listeners.attempts[0].isStopped)
    }

    func testQuickReconnectLeavesTheConfiguredForwardsToTheNewSession() async throws {
        let engine = makeEngine(configuredPorts: [8080, 9090])
        try startSession(engine)
        try await waitForAttempts(1)
        engine.disconnect()
        try startSession(engine)
        try await waitForAttempts(2)
        await settle()
        // The first session would have gone on with 9090 while the new one still waits for 8080.
        XCTAssertEqual(engine.activeForwards.map(\.forward.bindPort), [8080])
        XCTAssertEqual(listeners.attempts.map(\.isStopped), [true, false])
        engine.disconnect()
    }

    func testReconnectAfterExitStartsItsOwnForwards() async throws {
        let engine = makeEngine(configuredPorts: [8080])
        try startSession(engine)
        try await waitForAttempts(1)
        try await exitShell(of: engine)

        try startSession(engine)
        try await waitForAttempts(2)
        XCTAssertTrue(listeners.attempts[0].isStopped)
        for event in [DemoForwardListenerEvent.ready, .failed] {
            listeners.attempts[0].report(event)
            assertRow(of: engine, is: .starting)
            XCTAssertNil(engine.forwardError)
        }
        listeners.attempts[1].report(.ready)
        assertRow(of: engine, is: .active)
        engine.disconnect()
    }

    func testStartWaitsUntilTheOldListenerHasLetGoOfItsPort() async throws {
        let engine = makeEngine(configuredPorts: [8080])
        try startSession(engine)
        try await waitForAttempts(1)
        listeners.attempts[0].report(.ready)
        listeners.attempts[0].holdsPort = true
        engine.disconnect()

        try startSession(engine)
        await settle()
        assertRow(of: engine, is: .starting)
        XCTAssertEqual(listeners.attempts.count, 1, "the port was still taken")

        // A start that is stopped while it waits must not open a listener afterwards.
        await engine.stopForward(try XCTUnwrap(engine.activeForwards.first))
        let start = Task { await engine.startForward(self.local, source: .manual) }
        await settle()
        listeners.attempts[0].holdsPort = false
        try await waitForAttempts(2)
        await settle()
        XCTAssertEqual(listeners.attempts.count, 2)
        listeners.attempts[1].report(.ready)
        let started = await start.value
        XCTAssertNotNil(started)
        assertRow(of: engine, is: .active)
        engine.disconnect()
    }

    func testDisconnectRightAfterConnectStartsNoConfiguredForward() async throws {
        let engine = makeEngine(configuredPorts: [8080])
        try startSession(engine)
        engine.disconnect()
        await settle()
        XCTAssertTrue(engine.activeForwards.isEmpty)
        XCTAssertTrue(listeners.attempts.isEmpty)
    }

    func testConfiguredForwardStartsAgainAfterADisconnect() async throws {
        let engine = makeEngine(configuredPorts: [8080])
        try startSession(engine)
        try await waitForAttempts(1)
        listeners.attempts[0].report(.ready)
        assertRow(of: engine, is: .active)
        engine.disconnect()
        XCTAssertTrue(engine.activeForwards.isEmpty, "a closed listener must not stay listed as active")
        XCTAssertTrue(listeners.attempts[0].isStopped)

        try startSession(engine)
        try await waitForAttempts(2)
        listeners.attempts[1].report(.ready)
        assertRow(of: engine, is: .active)
        engine.disconnect()
    }

    // MARK: - Helpers

    private func makeEngine(configuredPorts: [Int] = []) -> TerminalSessionEngine {
        let server = ServerProfile(name: "Demo", hostname: "demo.example.com", username: "demo")
        server.portForwards = configuredPorts.map {
            PortForwardConfig(type: .local, bindAddress: "127.0.0.1", bindPort: $0, targetAddress: "localhost", targetPort: 3000)
        }
        return TerminalSessionEngine(
            server: server,
            isDemoModeEnabled: { true },
            makeDemoForwardListener: listeners.make
        )
    }

    private func startSession(_ engine: TerminalSessionEngine) throws {
        let schema = Schema([ServerProfile.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        engine.start(using: ModelContext(try ModelContainer(for: schema, configurations: [configuration])))
    }

    private func exitShell(of engine: TerminalSessionEngine) async throws {
        engine.send(ArraySlice(Array("exit\r".utf8)))
        for _ in 0..<200 where engine.isConnected {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(engine.isConnected)
    }

    private func startReady(_ forward: SSHForward, on engine: TerminalSessionEngine) async throws -> ForwardSession {
        let next = listeners.attempts.count
        let start = Task { await engine.startForward(forward, source: .manual) }
        try await waitForAttempts(next + 1)
        listeners.attempts[next].report(.ready)
        let started = await start.value
        return try XCTUnwrap(started)
    }

    /// The list has this one row, and only an active one counts and offers a preview.
    private func assertRow(
        of engine: TerminalSessionEngine,
        is status: ForwardSession.Status,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(engine.activeForwards.map(\.status), [status], file: file, line: line)
        let isActive = status == .active
        XCTAssertEqual(ForwardSession.confirmedListenerCount(in: engine.activeForwards), isActive ? 1 : 0, file: file, line: line)
        let previews = engine.activeForwards.compactMap { ForwardWebPreviewPlanner.previewURL(for: $0) }
        XCTAssertEqual(previews.count, isActive ? 1 : 0, file: file, line: line)
    }

    private func waitForAttempts(_ count: Int) async throws {
        for _ in 0..<200 where listeners.attempts.count < count {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(listeners.attempts.count, count)
        guard listeners.attempts.count == count else { throw MissingAttempt() }
    }

    /// Lets work that is already queued on the main actor run.
    private func settle() async {
        for _ in 0..<50 { await Task.yield() }
    }
}

private struct MissingAttempt: Error {}

/// Makes listeners that report only what a test tells them to.
@MainActor
private final class FakeDemoListeners {
    @MainActor
    final class Attempt: DemoForwardListener {
        let report: @MainActor @Sendable (DemoForwardListenerEvent) -> Void
        private(set) var isStopped = false
        /// Keeps the port taken after a stop.
        var holdsPort = false

        init(report: @escaping @MainActor @Sendable (DemoForwardListenerEvent) -> Void) {
            self.report = report
        }

        nonisolated func stop() {
            MainActor.assumeIsolated { isStopped = true }
        }

        func waitUntilClosed() async {
            while !isStopped || holdsPort {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
    }

    var refuses = false
    private(set) var attempts: [Attempt] = []

    func make(
        port: Int,
        onEvent: @escaping @MainActor @Sendable (DemoForwardListenerEvent) -> Void
    ) -> (any DemoForwardListener)? {
        guard !refuses else { return nil }
        let attempt = Attempt(report: onEvent)
        attempts.append(attempt)
        return attempt
    }
}
