import NIOCore
import SSHCore
import SwiftData
@preconcurrency import SwiftTerm
@testable import TerminalKit
import SwiftUI
import UIKit
import XCTest
@testable import Termex

/// Lifecycle races in TerminalSessionEngine: forward status refresh (#26) and
/// stale connection-task cleanup after a quick disconnect and reconnect (#38).
@MainActor
final class TerminalSessionEngineLifecycleTests: XCTestCase {
    private let firstForward = SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetHost: "127.0.0.1", targetPort: 3000)
    private let secondForward = SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 9090, targetHost: "127.0.0.1", targetPort: 4000)

    // MARK: - #26 forward status refresh

    func testStoppingForwardDuringStatusCheckDoesNotCrashOrMisapplyStatus() async throws {
        let (engine, transport, _, _) = try await connectedSSHEngine()
        _ = await engine.startForward(firstForward, source: .manual)
        _ = await engine.startForward(secondForward, source: .manual)
        await transport.gateChecks(onPort: 8080)

        let refresh = Task { await engine.updateForwardStatus() }
        let suspended = await eventually { await transport.gatedCheckCount() == 1 }
        XCTAssertTrue(suspended)

        let stopped = try XCTUnwrap(engine.activeForwards.first { $0.forward.bindPort == 8080 })
        await engine.stopForward(stopped)
        XCTAssertEqual(engine.activeForwards.map(\.forward.bindPort), [9090])

        await transport.releaseChecks()
        await refresh.value

        XCTAssertEqual(engine.activeForwards.map(\.forward.bindPort), [9090])
        XCTAssertEqual(engine.activeForwards.first?.status, .inactive)
        engine.disconnect()
    }

    func testStatusRefreshAppliesResultsByForwardIdentityWhenForwardIsReplaced() async throws {
        let (engine, transport, _, _) = try await connectedSSHEngine()
        _ = await engine.startForward(firstForward, source: .manual)
        _ = await engine.startForward(secondForward, source: .manual)
        await transport.gateChecks(onPort: 8080)

        let refresh = Task { await engine.updateForwardStatus() }
        let suspended = await eventually { await transport.gatedCheckCount() == 1 }
        XCTAssertTrue(suspended)

        // Retry replaces the 8080 row with a new forward while its check is suspended.
        let original = try XCTUnwrap(engine.activeForwards.first { $0.forward.bindPort == 8080 })
        let retried = await engine.retryForward(original)
        let replacement = try XCTUnwrap(retried)

        await transport.releaseChecks()
        await refresh.value

        XCTAssertEqual(engine.activeForwards.count, 2)
        XCTAssertFalse(engine.activeForwards.contains { $0.id == original.id })
        let second = try XCTUnwrap(engine.activeForwards.first { $0.forward.bindPort == 9090 })
        XCTAssertEqual(second.status, .inactive)
        let replaced = try XCTUnwrap(engine.activeForwards.first { $0.id == replacement.id })
        XCTAssertEqual(replaced.status, .active, "the replacement was not part of this refresh")
        engine.disconnect()
    }

    func testStatusRefreshDoesNotStartWhileOneIsInFlight() async throws {
        let (engine, transport, _, _) = try await connectedSSHEngine()
        _ = await engine.startForward(firstForward, source: .manual)
        await transport.gateChecks(onPort: 8080)

        let first = Task { await engine.updateForwardStatus() }
        let suspended = await eventually { await transport.gatedCheckCount() == 1 }
        XCTAssertTrue(suspended)

        let second = Task { await engine.updateForwardStatus() }
        let overlapped = await eventually(timeout: 0.5) { await transport.checkCount() > 1 }
        XCTAssertFalse(overlapped, "a second refresh started while the first was in flight")

        await transport.releaseChecks()
        await first.value
        await second.value
        engine.disconnect()
    }

    // MARK: - #38 stale connection cleanup

    func testLateCleanupOfCancelledConnectionKeepsNewSessionConnected() async throws {
        let openGate = Gate()
        let (engine, _, driver, context) = try makeSSHEngine()
        driver.holdOpen(attempt: 0, until: openGate)

        engine.start(using: context)
        let firstOpenStarted = await eventually { driver.openCount() == 1 }
        XCTAssertTrue(firstOpenStarted)

        engine.disconnect()
        engine.start(using: context)
        let reconnected = await eventually { engine.isConnected && engine.connectionPhase == .connected }
        XCTAssertTrue(reconnected)
        let newSession = try XCTUnwrap(driver.session(attempt: 1))

        // The first attempt's open completes only now; its task was cancelled.
        await openGate.open()
        let staleClosed = await eventually { driver.session(attempt: 0)?.isClosed == true }
        XCTAssertTrue(staleClosed)

        let dropped = await eventually(timeout: 1.0) { !engine.isConnected || engine.connectionPhase != .connected }
        XCTAssertFalse(dropped, "the cancelled attempt's cleanup tore down the new session")
        engine.send(ArraySlice(Array("pwd\r".utf8)))
        let delivered = await eventually { newSession.sentText.contains("pwd") }
        XCTAssertTrue(delivered, "input no longer reaches the new session")
        XCTAssertFalse(newSession.isClosed)
        engine.disconnect()
    }

    func testQuickLocalReconnectKeepsNewSessionConnected() async throws {
        let context = ModelContext(try makeContainer())
        let server = ServerProfile(name: "Local", hostname: "localhost", username: "local")
        server.connectionTransport = .local
        let driver = LifecycleDriverState()
        let engine = TerminalSessionEngine(
            server: server,
            isDemoModeEnabled: { false },
            transport: .live,
            localSessionFactory: { _ in driver.makeNextSession() }
        )

        engine.start(using: context)
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)

        engine.disconnect()
        engine.start(using: context)
        XCTAssertTrue(engine.isConnected)
        XCTAssertEqual(driver.openCount(), 2)

        let dropped = await eventually(timeout: 1.0) { !engine.isConnected }
        XCTAssertFalse(dropped, "the old line session's cleanup tore down the new session")
        let newSession = try XCTUnwrap(driver.session(attempt: 1))
        engine.send(ArraySlice(Array("ls\r".utf8)))
        let delivered = await eventually { newSession.sentText.contains("ls") }
        XCTAssertTrue(delivered)
        engine.disconnect()
    }

    func testLateDisconnectTeardownKeepsNewConnectionForwardsAndCredentials() async throws {
        let closeGate = Gate()
        let config = PortForwardConfig(type: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetAddress: "127.0.0.1", targetPort: 3000)
        let (engine, transport, driver, context) = try makeSSHEngine(portForwards: [config])
        await transport.setActiveBindPorts([8080])
        await transport.setBindConflicts(true)
        driver.holdClose(attempt: 0, until: closeGate)

        engine.start(using: context)
        let restored = await eventually {
            engine.isConnected && engine.activeForwards.count == 1 && engine.activeForwards.first?.status == .active
        }
        XCTAssertTrue(restored)

        engine.disconnect()
        engine.start(using: context)
        let reconnected = await eventually {
            engine.isConnected
                && driver.openCount() == 2
                && engine.activeForwards.count == 1
                && engine.activeForwards.first?.status == .active
                && engine.transferConnectionContext != nil
        }
        XCTAssertTrue(reconnected)

        // The old session finishes closing only now.
        await closeGate.open()
        let oldClosed = await eventually { driver.session(attempt: 0)?.isClosed == true }
        XCTAssertTrue(oldClosed)

        let lost = await eventually(timeout: 1.0) {
            engine.activeForwards.isEmpty || engine.transferConnectionContext == nil
        }
        XCTAssertFalse(lost, "the old disconnect teardown wiped the new connection's forwards or credentials")
        engine.disconnect()
    }


    // MARK: - Tier A review blockers (D42)

    func testShellEOFThenTabCloseStopsForwardHandle() async throws {
        let (engine, transport, driver, _) = try await connectedSSHEngine()
        let startedForward = await engine.startForward(firstForward, source: .manual)
        let started = try XCTUnwrap(startedForward)

        driver.session(attempt: 0)?.endOutput()
        let marked = await eventually { engine.activeForwards.first?.status == .inactive }
        XCTAssertTrue(marked)

        engine.disconnect()
        let stopped = await eventually { await transport.stoppedHandleIDs().contains(started.handle.id) }
        XCTAssertTrue(stopped, "closing the tab after shell EOF dropped the forward row without stopping its handle")
        let released = await eventually { await transport.heldPortCount() == 0 }
        XCTAssertTrue(released)
    }

    func testReconnectAfterShellEOFStopsOldHandleAndRestoresForward() async throws {
        let (engine, transport, driver, context) = try await connectedSSHEngine()
        await transport.setBindConflicts(true)
        let startedForward = await engine.startForward(firstForward, source: .manual)
        let started = try XCTUnwrap(startedForward)

        driver.session(attempt: 0)?.endOutput()
        let marked = await eventually { engine.activeForwards.first?.status == .inactive }
        XCTAssertTrue(marked)

        engine.requestReconnect(using: context)
        let restored = await eventually(timeout: 4) {
            driver.openCount() == 2
                && engine.activeForwards.count == 1
                && engine.activeForwards.first?.status == .active
                && engine.activeForwards.first?.id != started.id
        }
        XCTAssertTrue(restored, "reconnect discarded the old handle instead of stopping it, so the port stayed held")
        let stoppedIDs = await transport.stoppedHandleIDs()
        XCTAssertTrue(stoppedIDs.contains(started.handle.id))
        engine.disconnect()
    }

    func testManualForwardStartCompletingAfterDisconnectAndReconnectIsStopped() async throws {
        let (engine, transport, driver, context) = try await connectedSSHEngine()
        await transport.gateStarts(onPort: 8080)
        let pending = Task { await engine.startForward(firstForward, source: .manual) }
        let suspended = await eventually { await transport.gatedStartCount() == 1 }
        XCTAssertTrue(suspended)

        engine.disconnect()
        engine.start(using: context)
        let reconnected = await eventually { engine.isConnected && driver.openCount() == 2 }
        XCTAssertTrue(reconnected)

        await transport.releaseStarts()
        let result = await pending.value
        XCTAssertNil(result, "a start that completed after disconnect was handed back as live")
        XCTAssertTrue(engine.activeForwards.isEmpty, "the late handle was appended to the new connection")
        let lateHandles = await transport.startedHandles()
        let late = try XCTUnwrap(lateHandles.first { $0.boundPort == 8080 })
        let stopped = await eventually { await transport.stoppedHandleIDs().contains(late.id) }
        XCTAssertTrue(stopped, "the late handle was never stopped")
        engine.disconnect()
    }

    func testTmuxFailureStopsRestoredForwardThatCompletesAfterDetach() async throws {
        let config = PortForwardConfig(type: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetAddress: "127.0.0.1", targetPort: 3000)
        let (engine, transport, driver, context) = try makeSSHEngine(portForwards: [config], persistentTmux: true)
        await transport.gateStarts(onPort: 8080)
        // Keep the failed shell open so the connection task (and its restore)
        // stays alive: only the tmux failure's own detach is under test.
        let closeGate = Gate()
        driver.holdClose(attempt: 0, until: closeGate)

        engine.start(using: context)
        let restoring = await eventually { await transport.gatedStartCount() == 1 && driver.session(attempt: 0) != nil }
        XCTAssertTrue(restoring)

        driver.session(attempt: 0)?.emit(TmuxAttachResult.tmuxMissing.marker + "\r\n")
        let failed = await eventually { engine.lifecycleState == .failed }
        XCTAssertTrue(failed)

        await transport.releaseStarts()
        let late = await eventually { await transport.startedHandles().contains { $0.boundPort == 8080 } }
        XCTAssertTrue(late)
        let restoredHandles = await transport.startedHandles()
        let handle = try XCTUnwrap(restoredHandles.first { $0.boundPort == 8080 })
        let stopped = await eventually { await transport.stoppedHandleIDs().contains(handle.id) }
        XCTAssertTrue(stopped, "the restore's forward escaped the tmux failure teardown")
        XCTAssertTrue(engine.activeForwards.isEmpty)
        await closeGate.open()
        engine.disconnect()
    }

    // MARK: - tmux restore safety (#57)

    private func connectTmuxEngine() async throws -> (TerminalSessionEngine, LifecycleDriverState, ModelContext) {
        let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: true)
        engine.start(using: context)
        let attaching = await eventually { driver.session(attempt: 0)?.sentText.contains("attach-session -t") == true }
        XCTAssertTrue(attaching)
        return (engine, driver, context)
    }

    func testFirstConnectionReportsNewSessionPlainlyNotResumed() async throws {
        let (engine, driver, _) = try await connectTmuxEngine()
        let sent = try XCTUnwrap(driver.session(attempt: 0)).sentText
        XCTAssertFalse(sent.contains(#"printf '\n%s\n' "$termex_tmux_marker_session_gone""#), "first connection must not use the restore path")

        driver.session(attempt: 0)?.emit(TmuxAttachResult.created.marker + "\r\n")
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        XCTAssertEqual(engine.statusText, "Started a new tmux session.")
        XCTAssertNotEqual(engine.sessionBadge, .reconnected)
        engine.disconnect()
    }

    func testStartupLeavesOutASnippetThatNeedsAValue() async throws {
        for persistentTmux in [true, false] {
            let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: persistentTmux)
            let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
            server.startupSnippetCommands = ["ping {{target}}", "uptime"]
            server.startupCommand = "echo {{typed}}"
            engine.start(using: context)
            let sent = await eventually { driver.session(attempt: 0)?.sentText.contains("uptime") == true }
            XCTAssertTrue(sent)
            driver.session(attempt: 0)?.emit(TmuxAttachResult.created.marker + "\r\n")
            let reported = await eventually { engine.errorMessage?.contains("target") == true }
            XCTAssertTrue(reported)
            let text = try XCTUnwrap(driver.session(attempt: 0)).sentText
            XCTAssertFalse(text.contains("{{target}}"), text)
            XCTAssertTrue(text.contains("echo {{typed}}"), "a typed command goes out as written")
            engine.disconnect()
        }
    }

    func testRestoreThatFindsNoSessionDoesNotConnectAndOffersStartNew() async throws {
        let (engine, driver, context) = try await connectTmuxEngine()
        driver.session(attempt: 0)?.emit(TmuxAttachResult.attached.marker + "\r\n")
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)

        // The connection drops; the engine reconnects to restore the saved session.
        driver.session(attempt: 0)?.endOutput()
        let restoring = await eventually(timeout: 8) { driver.session(attempt: 1)?.sentText.contains("attach-session -t") == true }
        XCTAssertTrue(restoring)
        let restoreScript = try XCTUnwrap(driver.session(attempt: 1)).sentText
        XCTAssertTrue(restoreScript.contains(#"printf '\n%s\n' "$termex_tmux_marker_session_gone""#), "a reconnect must use the restore script")

        driver.session(attempt: 1)?.emit(TmuxAttachResult.sessionGone.marker + "\r\n")
        let gone = await eventually { engine.pendingTmuxFailure == .sessionGone }
        XCTAssertTrue(gone)
        // Let the closing transport finish; the choice must survive it.
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(engine.isConnected)
        XCTAssertNotEqual(engine.lifecycleState, .connected)
        XCTAssertNotEqual(engine.sessionBadge, .reconnected)
        XCTAssertNotEqual(engine.statusText, "Reconnected.")
        XCTAssertEqual(engine.pendingTmuxFailure, .sessionGone, "the Start-new choice vanished when the transport closed")
        XCTAssertTrue(engine.canStartNewTmuxSession)
        XCTAssertEqual(driver.openCount(), 2, "restore must not retry on its own")

        engine.requestStartNewTmuxSession(using: context)
        let starting = await eventually(timeout: 5) { driver.session(attempt: 2)?.sentText.contains("attach-session -t") == true }
        XCTAssertTrue(starting)
        let startNewScript = try XCTUnwrap(driver.session(attempt: 2)).sentText
        XCTAssertFalse(startNewScript.contains(#"printf '\n%s\n' "$termex_tmux_marker_session_gone""#))

        driver.session(attempt: 2)?.emit(TmuxAttachResult.created.marker + "\r\n")
        let recovered = await eventually { engine.isConnected }
        XCTAssertTrue(recovered)
        XCTAssertNotEqual(engine.sessionBadge, .reconnected)
        XCTAssertEqual(engine.statusText, "Started a new tmux session.")
        XCTAssertFalse(engine.canStartNewTmuxSession)
        engine.disconnect()
    }

    func testStartNewIsIgnoredUnlessSessionWasReportedGone() async throws {
        let (engine, driver, context) = try await connectTmuxEngine()
        driver.session(attempt: 0)?.emit(TmuxAttachResult.attached.marker + "\r\n")
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        engine.requestStartNewTmuxSession(using: context)

        // An accepted request would show in the next script: it would create a session without asking.
        driver.session(attempt: 0)?.endOutput()
        let reopened = await eventually(timeout: 8) { driver.session(attempt: 1)?.sentText.contains("attach-session -t") == true }
        XCTAssertTrue(reopened)
        let script = try XCTUnwrap(driver.session(attempt: 1)).sentText
        XCTAssertTrue(script.contains(#"printf '\n%s\n' "$termex_tmux_marker_session_gone""#), "a new tmux session was ordered")
        engine.disconnect()
    }

    func testReconnectRequestCancelledByDisconnectNeverStartsAttempt() async throws {
        let (engine, _, driver, context) = try await connectedSSHEngine()

        engine.requestReconnect(using: context)
        engine.disconnect()

        let reopened = await eventually(timeout: 1.0) { driver.openCount() > 1 }
        XCTAssertFalse(reopened, "a reconnect cancelled by disconnect still started an SSH attempt")
        XCTAssertEqual(engine.lifecycleState, .idle)
        XCTAssertNil(engine.transferConnectionContext)
    }

    func testStalePassphraseRequestDoesNotStealCurrentPrompt() async throws {
        let (engine, _, _, context) = try await connectedSSHEngine()
        let staleGeneration = engine.connectionGeneration
        engine.disconnect()
        engine.start(using: context)
        let reconnected = await eventually { engine.isConnected }
        XCTAssertTrue(reconnected)
        let currentGeneration = engine.connectionGeneration
        XCTAssertNotEqual(staleGeneration, currentGeneration)

        let keyB = KeyPrompt(keychainID: "lifecycle-b-\(UUID().uuidString)", displayName: "B")
        defer { KeyUnlockCache.shared.clear(id: keyB.keychainID) }
        let current = Task { await engine.requestPassphrase(for: keyB, generation: currentGeneration) }
        let prompted = await eventually { engine.passphrasePrompt?.keychainID == keyB.keychainID }
        XCTAssertTrue(prompted)

        let keyA = KeyPrompt(keychainID: "lifecycle-a-\(UUID().uuidString)", displayName: "A")
        let stale = await engine.requestPassphrase(for: keyA, generation: staleGeneration)
        XCTAssertNil(stale, "a stale attempt must fail out")
        XCTAssertEqual(engine.passphrasePrompt?.keychainID, keyB.keychainID, "the stale attempt replaced the current prompt")

        engine.passphraseEntry = "hunter2"
        engine.submitPassphrase()
        let answer = await current.value
        XCTAssertEqual(answer, "hunter2")
        engine.disconnect()
    }

    func testCancelledPassphraseRequestOnlyCancelsItsOwnPrompt() async throws {
        let (engine, _, _, _) = try await connectedSSHEngine()
        let generation = engine.connectionGeneration
        let keyA = KeyPrompt(keychainID: "lifecycle-a-\(UUID().uuidString)", displayName: "A")
        let keyB = KeyPrompt(keychainID: "lifecycle-b-\(UUID().uuidString)", displayName: "B")
        defer { KeyUnlockCache.shared.clear(id: keyB.keychainID) }

        let first = Task { await engine.requestPassphrase(for: keyA, generation: generation) }
        let prompted = await eventually { engine.passphrasePrompt?.keychainID == keyA.keychainID }
        XCTAssertTrue(prompted)

        // A's cancellation callback is queued on the main actor; B's prompt is
        // installed before it runs, and the submit is queued after it.
        first.cancel()
        let submitter = Task { @MainActor in
            engine.passphraseEntry = "secret-b"
            engine.submitPassphrase()
        }
        let answer = await engine.requestPassphrase(for: keyB, generation: generation)
        await submitter.value
        let firstAnswer = await first.value

        XCTAssertNil(firstAnswer)
        XCTAssertEqual(answer, "secret-b", "A's cancellation callback cancelled B's prompt")
        engine.disconnect()
    }

    func testPassphraseEntryIsClearedOnSubmitCancelAndDisconnect() async throws {
        let (engine, _, _, _) = try await connectedSSHEngine()
        let generation = engine.connectionGeneration
        let ids = (0..<3).map { "lifecycle-entry-\($0)-\(UUID().uuidString)" }
        defer { ids.forEach { KeyUnlockCache.shared.clear(id: $0) } }

        let submitted = Task { await engine.requestPassphrase(for: KeyPrompt(keychainID: ids[0], displayName: "S"), generation: generation) }
        var prompted = await eventually { engine.passphrasePrompt?.keychainID == ids[0] }
        XCTAssertTrue(prompted)
        engine.passphraseEntry = "plain-1"
        engine.submitPassphrase()
        let submittedAnswer = await submitted.value
        XCTAssertEqual(submittedAnswer, "plain-1")
        XCTAssertEqual(engine.passphraseEntry, "", "submit left the plaintext passphrase in the entry")

        let cancelled = Task { await engine.requestPassphrase(for: KeyPrompt(keychainID: ids[1], displayName: "C"), generation: generation) }
        prompted = await eventually { engine.passphrasePrompt?.keychainID == ids[1] }
        XCTAssertTrue(prompted)
        engine.passphraseEntry = "plain-2"
        engine.cancelPassphrase()
        let cancelledAnswer = await cancelled.value
        XCTAssertNil(cancelledAnswer)
        XCTAssertEqual(engine.passphraseEntry, "", "cancel left the plaintext passphrase in the entry")

        let dropped = Task { await engine.requestPassphrase(for: KeyPrompt(keychainID: ids[2], displayName: "D"), generation: generation) }
        prompted = await eventually { engine.passphrasePrompt?.keychainID == ids[2] }
        XCTAssertTrue(prompted)
        engine.passphraseEntry = "plain-3"
        engine.disconnect()
        let droppedAnswer = await dropped.value
        XCTAssertNil(droppedAnswer)
        XCTAssertNil(engine.passphrasePrompt)
        XCTAssertEqual(engine.passphraseEntry, "", "disconnect left the plaintext passphrase in the entry")
    }

    func testQuickReconnectRestoresFixedPortForwardAfterOldListenerStops() async throws {
        let closeGate = Gate()
        let stopGate = Gate()
        let config = PortForwardConfig(type: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetAddress: "127.0.0.1", targetPort: 3000)
        let (engine, transport, driver, context) = try makeSSHEngine(portForwards: [config])
        await transport.setBindConflicts(true)
        driver.holdClose(attempt: 0, until: closeGate)

        engine.start(using: context)
        let restored = await eventually { engine.activeForwards.first?.status == .active }
        XCTAssertTrue(restored)
        let old = try XCTUnwrap(engine.activeForwards.first)

        await transport.holdStops(until: stopGate)
        engine.disconnect()
        engine.start(using: context)
        // The old shell is still closing and the old listener's stop is still
        // pending: the new connection is up, its restore must wait.
        let waiting = await eventually {
            let held = await transport.heldStopCount()
            return engine.isConnected && driver.openCount() == 2 && held == 1
        }
        XCTAssertTrue(waiting, "the old forward's stop did not start while the old shell was closing")
        XCTAssertFalse(engine.activeForwards.contains { $0.status == .error }, "restore bound the port the old listener holds")

        await stopGate.open()
        let rebound = await eventually {
            engine.activeForwards.count == 1
                && engine.activeForwards.first?.status == .active
                && engine.activeForwards.first?.id != old.id
        }
        XCTAssertTrue(rebound, "the fixed-port forward was not restored after the old listener stopped")
        await closeGate.open()
        engine.disconnect()
    }

    // MARK: - Targeted check blockers (D48)

    func testRestoreStopsWaitingForStuckOldStopAndRetriesPortWhenItCompletes() async throws {
        let stopGate = Gate()
        let config = PortForwardConfig(type: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetAddress: "127.0.0.1", targetPort: 3000)
        let (engine, transport, driver, context) = try makeSSHEngine(portForwards: [config])
        await transport.setBindConflicts(true)
        engine.forwardStopWaitLimit = .milliseconds(200)

        engine.start(using: context)
        let restored = await eventually { engine.activeForwards.first?.status == .active }
        XCTAssertTrue(restored)
        let old = try XCTUnwrap(engine.activeForwards.first)

        // The old listener's stop never answers (a silent peer).
        await transport.holdStops(until: stopGate)
        engine.disconnect()
        engine.start(using: context)
        let gaveUp = await eventually {
            engine.isConnected && driver.openCount() == 2 && engine.activeForwards.first?.status == .error
        }
        XCTAssertTrue(gaveUp, "restore waited without bound on a stop that never finished")

        await stopGate.open()
        let rebound = await eventually {
            engine.activeForwards.count == 1
                && engine.activeForwards.first?.status == .active
                && engine.activeForwards.first?.id != old.id
        }
        XCTAssertTrue(rebound, "the forward left in error was not retried when the old stop finally completed")
        engine.disconnect()
    }

    func testManualStartDuringShellOpenSurvivesRestoreAndIsNotDuplicated() async throws {
        let openGate = Gate()
        let configs = [
            PortForwardConfig(type: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetAddress: "127.0.0.1", targetPort: 3000),
            PortForwardConfig(type: .local, bindAddress: "127.0.0.1", bindPort: 9090, targetAddress: "127.0.0.1", targetPort: 4000),
        ]
        let (engine, transport, driver, context) = try makeSSHEngine(portForwards: configs)
        driver.holdOpen(attempt: 0, until: openGate)
        await transport.gateStarts(onPort: 8080)

        engine.start(using: context)
        let opening = await eventually { driver.openCount() == 1 }
        XCTAssertTrue(opening)
        // Credentials are cached before the shell opens, so the Forwards sheet can start one now.
        let manual = Task { await engine.startForward(firstForward, source: .manual) }
        let pending = await eventually { await transport.gatedStartCount() == 1 }
        XCTAssertTrue(pending)

        await openGate.open()
        let restored = await eventually {
            engine.activeForwards.contains { $0.forward.bindPort == 9090 && $0.status == .active }
        }
        XCTAssertTrue(restored)

        await transport.releaseStarts()
        let result = await manual.value
        XCTAssertNotNil(result, "restore invalidated a start on its own live connection")
        XCTAssertEqual(engine.activeForwards.map(\.forward.bindPort).sorted(), [8080, 9090], "restore duplicated or dropped the in-flight forward")
        XCTAssertTrue(engine.activeForwards.allSatisfy { $0.status == .active })
        let handles8080 = await transport.startedHandles().filter { $0.boundPort == 8080 }
        XCTAssertEqual(handles8080.count, 1, "restore started the in-flight forward a second time")
        let stoppedIDs = await transport.stoppedHandleIDs()
        XCTAssertFalse(handles8080.contains { stoppedIDs.contains($0.id) }, "the manual forward's own listener was stopped")
        engine.disconnect()
    }

    func testStaleStartReleasingFixedPortRetriesReplacementRowInError() async throws {
        let config = PortForwardConfig(type: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetAddress: "127.0.0.1", targetPort: 3000)
        let (engine, transport, driver, context) = try makeSSHEngine(portForwards: [config])
        await transport.setBindConflicts(true)
        // The old restore binds the socket, then stalls before the handle reaches the engine.
        await transport.gateStarts(onPort: 8080, afterBind: true)

        engine.start(using: context)
        let bound = await eventually { await transport.gatedStartCount() == 1 }
        XCTAssertTrue(bound)
        let oldHandles = await transport.startedHandles()
        let old = try XCTUnwrap(oldHandles.first)

        engine.disconnect()
        engine.start(using: context)
        let blocked = await eventually {
            engine.isConnected && driver.openCount() == 2 && engine.activeForwards.first?.status == .error
        }
        XCTAssertTrue(blocked, "the replacement restore should have hit the port the stale start still holds")

        await transport.releaseStarts()
        let recovered = await eventually {
            engine.activeForwards.count == 1 && engine.activeForwards.first?.status == .active
        }
        XCTAssertTrue(recovered, "the replacement row stayed in error after the stale start released the port")
        let stoppedIDs = await transport.stoppedHandleIDs()
        XCTAssertTrue(stoppedIDs.contains(old.id), "the stale handle was never stopped")
        engine.disconnect()
    }

    func testRetryPendingOnStopAcrossReconnectDoesNotStartOnReplacement() async throws {
        let stopGate = Gate()
        let (engine, transport, driver, context) = try await connectedSSHEngine()
        let startedForward = await engine.startForward(firstForward, source: .manual)
        let row = try XCTUnwrap(startedForward)

        await transport.holdStops(until: stopGate)
        let retry = Task { await engine.retryForward(row) }
        let held = await eventually { await transport.heldStopCount() == 1 }
        XCTAssertTrue(held)

        engine.disconnect()
        engine.start(using: context)
        let reconnected = await eventually { engine.isConnected && driver.openCount() == 2 }
        XCTAssertTrue(reconnected)

        await stopGate.open()
        let result = await retry.value
        XCTAssertNil(result, "a Retry from the old connection started on the replacement")
        XCTAssertFalse(engine.activeForwards.contains { $0.forward.bindPort == 8080 })
        let handles8080 = await transport.startedHandles().filter { $0.boundPort == 8080 }
        XCTAssertEqual(handles8080.count, 1)
        engine.disconnect()
    }

    /// A forward that could not be restored starts again by itself once its port is free. The placeholder
    /// of its row names the same port, so stopping it for a Retry looked like that.
    private func engineWithAFailedForward() async throws -> (TerminalSessionEngine, ForwardCheckTransport, ForwardSession) {
        let config = PortForwardConfig(type: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetAddress: "127.0.0.1", targetPort: 3000)
        let (engine, transport, _, context) = try makeSSHEngine(portForwards: [config])
        await transport.failNextStart()
        engine.start(using: context)
        let failed = await eventually { engine.isConnected && engine.activeForwards.first?.status == .error }
        XCTAssertTrue(failed)
        return (engine, transport, try XCTUnwrap(engine.activeForwards.first))
    }

    func testRetryOfAFailedForwardStartsItOnce() async throws {
        let (engine, transport, row) = try await engineWithAFailedForward()
        await transport.gateStarts(onPort: 8080)
        let retry = Task { await engine.retryForward(row) }
        let starting = await eventually { await transport.gatedStartCount() == 1 }
        XCTAssertTrue(starting)
        let again = await engine.retryForward(row)
        XCTAssertNil(again, "a second tap started the forward again")
        let startedTwice = await eventually(timeout: 0.2) { await transport.startedHandles().count > 0 }
        XCTAssertFalse(startedTwice)

        await transport.releaseStarts()
        let result = await retry.value
        XCTAssertNotNil(result)
        XCTAssertEqual(engine.activeForwards.map(\.status), [.active])
        let handles = await transport.startedHandles()
        XCTAssertEqual(handles.count, 1)
        engine.disconnect()
    }

    /// The port can still be taken when the user presses Retry. The row then goes on waiting for it.
    func testRetryThatComesTooEarlyStillStartsTheForwardOnceItsPortIsFree() async throws {
        let config = PortForwardConfig(type: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetAddress: "127.0.0.1", targetPort: 3000)
        let (engine, transport, driver, context) = try makeSSHEngine(portForwards: [config])
        await transport.setBindConflicts(true)
        engine.forwardStopWaitLimit = .milliseconds(100)
        engine.start(using: context)
        let restored = await eventually { engine.activeForwards.first?.status == .active }
        XCTAssertTrue(restored)

        // Only the stop of the old listener hangs.
        let oldStop = Gate()
        await transport.holdStops(until: oldStop)
        engine.disconnect()
        engine.start(using: context)
        let blocked = await eventually {
            engine.isConnected && driver.openCount() == 2 && engine.activeForwards.first?.status == .error
        }
        XCTAssertTrue(blocked)
        let open = Gate()
        await open.open()
        await transport.holdStops(until: open)
        let row = try XCTUnwrap(engine.activeForwards.first)
        let retried = await engine.retryForward(row)
        XCTAssertNil(retried, "the old listener still holds the port")

        await oldStop.open()
        let started = await eventually { engine.activeForwards.map(\.status) == [.active] }
        XCTAssertTrue(started, "after the early Retry nothing waited for the port any more")
        engine.disconnect()
    }

    func testDismissingAFailedForwardDoesNotStartIt() async throws {
        let (engine, transport, row) = try await engineWithAFailedForward()
        await engine.stopForward(row)
        let started = await eventually(timeout: 0.2) { await !transport.startedHandles().isEmpty }
        XCTAssertFalse(started)
        XCTAssertTrue(engine.activeForwards.isEmpty)
        let events = SessionEventStore.shared.recentEvents(for: engine.server.id).map(\.kind)
        XCTAssertFalse(events.contains("forward.retry"), "a start was already under way when the row went")
        engine.disconnect()
    }

    /// A web preview starts a forward each time it opens, so a long session can stop very many.
    func testStoppedForwardsAreForgottenOnceTheirRowsAreGone() async throws {
        let (engine, transport, _, _) = try await connectedSSHEngine()
        for _ in 0 ..< 10 {
            let started = await engine.startForward(firstForward, source: .preview)
            await engine.stopForward(try XCTUnwrap(started))
        }
        XCTAssertTrue(engine.activeForwards.isEmpty)
        XCTAssertLessThanOrEqual(engine.stopsByHandle.count, 1)
        let stopped = await transport.stoppedHandleIDs()
        XCTAssertEqual(stopped.count, 10)
        engine.disconnect()
    }

    func testForwardStartThatFinishesAfterTheShellHasEndedIsStopped() async throws {
        let (engine, transport, driver, _) = try await connectedSSHEngine()
        await transport.gateStarts(onPort: 8080)
        let pending = Task { await engine.startForward(firstForward, source: .manual) }
        let starting = await eventually { await transport.gatedStartCount() == 1 }
        XCTAssertTrue(starting)
        driver.session(attempt: 0)?.endOutput(.exited(status: 0))
        let ended = await eventually { !engine.isConnected }
        XCTAssertTrue(ended)

        await transport.releaseStarts()
        let result = await pending.value
        XCTAssertNil(result, "a forward without a shell was handed back as live")
        XCTAssertTrue(engine.activeForwards.isEmpty)
        let started = await transport.startedHandles().map(\.id)
        let stopped = await transport.stoppedHandleIDs()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(stopped, started)
        engine.disconnect()
    }

    /// The row of a forward added by hand is all that remembers it.
    func testRetryCutShortByTheEndOfTheShellLeavesTheForwardForTheReconnect() async throws {
        let (engine, transport, driver, context) = try await connectedSSHEngine()
        let startedForward = await engine.startForward(firstForward, source: .manual)
        let row = try XCTUnwrap(startedForward)
        await transport.gateStarts(onPort: 8080)
        let retry = Task { await engine.retryForward(row) }
        let starting = await eventually { await transport.gatedStartCount() == 1 }
        XCTAssertTrue(starting)
        driver.session(attempt: 0)?.endOutput(.connectionLost)
        let lost = await eventually { !engine.isConnected }
        XCTAssertTrue(lost)
        await transport.releaseStarts()
        let result = await retry.value
        XCTAssertNil(result)

        engine.requestReconnect(using: context)
        let restored = await eventually(timeout: 5) { engine.isConnected && engine.activeForwards.map(\.status) == [.active] }
        XCTAssertTrue(restored)
        engine.disconnect()
    }

    // MARK: - Session kind and recovery state (#59)

    func testConnectWithoutTmuxEstablishesPlainShellThatCannotResume() async throws {
        let (engine, driver, context) = try await connectTmuxEngine()
        driver.session(attempt: 0)?.emit(TmuxAttachResult.tmuxMissing.marker + "\r\n")
        let failed = await eventually { engine.pendingTmuxFailure == .tmuxMissing }
        XCTAssertTrue(failed)
        // The choice survives the closing transport.
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(engine.canRetryWithoutTmux, "Connect Without tmux vanished when the transport closed")
        XCTAssertNil(engine.establishedSessionKind)

        engine.requestReconnectWithoutTmux(using: context)
        let connected = await eventually(timeout: 5) { engine.isConnected }
        XCTAssertTrue(connected)
        XCTAssertEqual(engine.establishedSessionKind, .plainShell)
        XCTAssertEqual(engine.establishedSessionKind?.label, "Shell · No tmux")
        XCTAssertFalse(engine.canResumePersistentTmux, "a bypassed shell must not create a resume record")
        XCTAssertFalse(driver.session(attempt: 1)?.sentText.contains("attach-session -t") ?? false)

        engine.disconnect()
        XCTAssertNil(engine.establishedSessionKind)
    }

    func testOnlyAConfirmedTmuxAttachCountsAsUsingTmux() async throws {
        var counted: [TermexTelemetry.Feature] = []

        // Bypassed: the server's setting stays on, but the shell is a plain one.
        let (bypassed, driver, context) = try await connectTmuxEngine()
        bypassed.countFeatureUse = { counted.append($0) }
        driver.session(attempt: 0)?.emit(TmuxAttachResult.tmuxMissing.marker + "\r\n")
        let failed = await eventually { bypassed.pendingTmuxFailure == .tmuxMissing }
        XCTAssertTrue(failed)
        bypassed.requestReconnectWithoutTmux(using: context)
        let bypassConnected = await eventually(timeout: 5) { bypassed.isConnected }
        XCTAssertTrue(bypassConnected)
        XCTAssertEqual(bypassed.establishedSessionKind, .plainShell)
        XCTAssertEqual(counted, [])
        bypassed.disconnect()

        // Attached, lost and attached again: once for each connection.
        let (attached, attachedDriver, _) = try await connectTmuxEngine()
        attached.countFeatureUse = { counted.append($0) }
        attachedDriver.session(attempt: 0)?.emit(TmuxAttachResult.created.marker + "\r\n")
        let connected = await eventually { attached.isConnected }
        XCTAssertTrue(connected)
        XCTAssertEqual(counted, [.tmux])
        attachedDriver.session(attempt: 0)?.endOutput(.connectionLost)
        let attaching = await eventually(timeout: 5) {
            attachedDriver.session(attempt: 1)?.sentText.contains("attach-session -t") == true
        }
        XCTAssertTrue(attaching)
        XCTAssertEqual(counted, [.tmux], "an attach that is not confirmed is no use")
        attachedDriver.session(attempt: 1)?.emit(TmuxAttachResult.attached.marker + "\r\n")
        let reconnected = await eventually { attached.isConnected }
        XCTAssertTrue(reconnected)
        XCTAssertEqual(counted, [.tmux, .tmux])
        attached.disconnect()
    }

    func testSessionsWithoutTmuxDoNotCountAsUsingIt() async throws {
        var counted: [TermexTelemetry.Feature] = []
        let (plain, _, _, plainContext) = try makeSSHEngine()
        plain.countFeatureUse = { counted.append($0) }
        plain.start(using: plainContext)
        let plainConnected = await eventually { plain.isConnected }
        XCTAssertTrue(plainConnected)
        plain.disconnect()

        let context = ModelContext(try makeContainer())
        for isDemo in [true, false] {
            let server = ServerProfile(name: "Line", hostname: "example.com", username: "deploy")
            server.usePersistentTmux = true
            if !isDemo { server.connectionTransport = .local }
            context.insert(server)
            let driver = LifecycleDriverState()
            let engine = TerminalSessionEngine(
                server: server,
                isDemoModeEnabled: { isDemo },
                localSessionFactory: { _ in driver.makeNextSession() }
            )
            engine.countFeatureUse = { counted.append($0) }
            engine.start(using: context)
            let connected = await eventually { engine.isConnected }
            XCTAssertTrue(connected)
            engine.disconnect()
        }
        XCTAssertEqual(counted, [])
    }

    func testPersistentAttachEstablishesTmuxKindUntilDisconnect() async throws {
        let (engine, driver, _) = try await connectTmuxEngine()
        XCTAssertNil(engine.establishedSessionKind, "not confirmed until tmux attaches")
        driver.session(attempt: 0)?.emit(TmuxAttachResult.created.marker + "\r\n")
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        XCTAssertEqual(engine.establishedSessionKind, .persistentTmux)
        XCTAssertTrue(engine.canResumePersistentTmux)
        engine.disconnect()
        XCTAssertNil(engine.establishedSessionKind)
    }

    func testAttachFailureReasonSurvivesStreamClosureWithoutAutoReconnect() async throws {
        let (engine, driver, _) = try await connectTmuxEngine()
        driver.session(attempt: 0)?.emit(TmuxAttachResult.attachFailed.marker + "\r\n")
        let failed = await eventually { engine.pendingTmuxFailure == .attachFailed }
        XCTAssertTrue(failed)
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(engine.pendingTmuxFailure, .attachFailed)
        XCTAssertEqual(engine.statusText, "Failed to restore tmux session.")
        XCTAssertTrue(engine.showReconnectPrompt)
        XCTAssertNotNil(engine.connectionReport.lastError)
        XCTAssertEqual(driver.openCount(), 1, "a failed attach must not reconnect on its own")
        engine.disconnect()
    }

    func testDelayedCloseDoesNotSwallowReconnectAlreadyRequested() async throws {
        let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: true)
        let closeGate = Gate()
        driver.holdClose(attempt: 0, until: closeGate)
        engine.start(using: context)
        let attaching = await eventually { driver.session(attempt: 0)?.sentText.contains("attach-session -t") == true }
        XCTAssertTrue(attaching)
        driver.session(attempt: 0)?.emit(TmuxAttachResult.tmuxMissing.marker + "\r\n")
        let failed = await eventually { engine.pendingTmuxFailure == .tmuxMissing }
        XCTAssertTrue(failed)

        // Retry while the old shell is still closing, then let the close finish.
        engine.requestReconnectWithoutTmux(using: context)
        try? await Task.sleep(nanoseconds: 300_000_000)
        driver.session(attempt: 0)?.endOutput()
        await closeGate.open()

        let connected = await eventually(timeout: 5) { engine.isConnected }
        XCTAssertTrue(connected, "the late close swallowed the Retry")
        XCTAssertEqual(driver.openCount(), 2)
        XCTAssertEqual(engine.establishedSessionKind, .plainShell)
        XCTAssertFalse(engine.showReconnectPrompt)
        engine.disconnect()
    }

    // MARK: How a session ended

    func testExitOfAPlainShellIsNotReportedAsALostConnection() async throws {
        let (engine, _, driver, _) = try await connectedSSHEngine()
        driver.session(attempt: 0)?.endOutput(.exited(status: 130))
        let ended = await eventually { !engine.isConnected && engine.showReconnectPrompt }
        XCTAssertTrue(ended)
        XCTAssertEqual(engine.statusText, "Session ended.")
        XCTAssertEqual(engine.lifecycleState, .idle)
        XCTAssertNotEqual(engine.sessionBadge, .error)
        XCTAssertNil(engine.connectionReport.lastError)
        engine.disconnect()
    }

    func testDetachingFromTmuxDoesNotAttachAgain() async throws {
        for (end, status) in [
            (TmuxClientEnd.detached, "Detached from tmux. The session keeps running on the server."),
            (.sessionEnded, "The tmux session has ended."),
        ] as [(TmuxClientEnd, String)] {
            let (engine, driver, _) = try await connectTmuxEngine()
            driver.session(attempt: 0)?.emit(TmuxAttachResult.attached.marker)
            let connected = await eventually { engine.isConnected }
            XCTAssertTrue(connected)
            driver.session(attempt: 0)?.emit("[detached]\r\n" + end.marker + "\r\n")
            driver.session(attempt: 0)?.endOutput(.exited(status: 0))

            let ended = await eventually { !engine.isConnected && engine.showReconnectPrompt }
            XCTAssertTrue(ended)
            XCTAssertEqual(engine.statusText, status)
            let reopened = await eventually(timeout: 2) { driver.openCount() > 1 }
            XCTAssertFalse(reopened, "the app attached again after the user had left tmux")
            engine.disconnect()
        }
    }

    private func shownText(_ engine: TerminalSessionEngine) -> String {
        String(decoding: engine.terminalController.exportTranscript(), as: UTF8.self)
    }

    /// An engine that is attached to tmux.
    private func attachedTmuxEngine() async throws -> (TerminalSessionEngine, LifecycleDriverState, ModelContext) {
        let (engine, driver, context) = try await connectTmuxEngine()
        driver.session(attempt: 0)?.emit(TmuxAttachResult.attached.marker)
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        return (engine, driver, context)
    }

    func testAnEndMarkerInTwoPiecesCounts() async throws {
        let marker = TmuxClientEnd.detached.marker
        for length in [3, 20] {
            let (engine, driver, _) = try await attachedTmuxEngine()
            driver.session(attempt: 0)?.emit("[detached]\r\n" + marker.prefix(length))
            driver.session(attempt: 0)?.emit(marker.dropFirst(length) + "\r\n")
            driver.session(attempt: 0)?.endOutput(.exited(status: 0))

            let ended = await eventually { !engine.isConnected && engine.showReconnectPrompt }
            XCTAssertTrue(ended)
            XCTAssertEqual(engine.statusText, "Detached from tmux. The session keeps running on the server.")
            XCTAssertTrue(shownText(engine).contains("[detached]"))
            XCTAssertFalse(shownText(engine).contains("TERMEX"), "the marker is on the screen")
            engine.disconnect()
        }
    }

    func testAnEndMarkerWithAPauseInsideCounts() async throws {
        let marker = TmuxClientEnd.detached.marker
        let (engine, driver, _) = try await attachedTmuxEngine()
        driver.session(attempt: 0)?.emit("[detached]\r\n" + marker.prefix(5))
        let shown = await eventually { self.shownText(engine).hasSuffix(marker.prefix(5)) }
        XCTAssertTrue(shown)
        driver.session(attempt: 0)?.emit(marker.dropFirst(5) + "\r\n")
        driver.session(attempt: 0)?.endOutput(.exited(status: 0))
        let ended = await eventually { !engine.isConnected && engine.showReconnectPrompt }
        XCTAssertTrue(ended)
        XCTAssertEqual(engine.statusText, "Detached from tmux. The session keeps running on the server.")
        engine.disconnect()
    }

    func testLostConnectionReconnectsEvenAfterADetachMarkerInTwoPieces() async throws {
        let marker = TmuxClientEnd.detached.marker
        let (engine, driver, _) = try await attachedTmuxEngine()
        driver.session(attempt: 0)?.emit(String(marker.prefix(16)))
        driver.session(attempt: 0)?.emit(String(marker.dropFirst(16)))
        driver.session(attempt: 0)?.endOutput(.connectionLost)
        let reopened = await eventually(timeout: 5) { driver.openCount() == 2 }
        XCTAssertTrue(reopened)
        XCTAssertFalse(shownText(engine).contains("TERMEX"))
        engine.disconnect()
    }

    /// With the typed loader the login shell is still there after a detach, so Termex has to close it.
    func testAnEndMarkerInTwoPiecesClosesTheShellOfTheTypedLoader() async throws {
        let marker = TmuxClientEnd.detached.marker
        let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: true)
        driver.refuseCommand(attempt: 0)
        engine.start(using: context)
        let attaching = await eventually { driver.session(attempt: 0)?.sentText.contains("attach-session -t") == true }
        XCTAssertTrue(attaching)
        let session = try XCTUnwrap(driver.session(attempt: 0))
        session.emit(TmuxAttachResult.created.marker)
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        session.emit(String(marker.prefix(16)))
        session.emit(String(marker.dropFirst(16)))
        let closed = await eventually { session.isClosed && engine.showReconnectPrompt }
        XCTAssertTrue(closed)
        XCTAssertEqual(engine.statusText, "Detached from tmux. The session keeps running on the server.")
        engine.disconnect()
    }

    func testTextLikeTheStartOfAMarkerAppearsWithoutMoreOutput() async throws {
        let (engine, driver, _) = try await attachedTmuxEngine()
        for text in ["snake_", "__TERMEX_TMUX_"] {
            driver.session(attempt: 0)?.emit(text)
            let shown = await eventually(timeout: 5) { self.shownText(engine).hasSuffix(text) }
            XCTAssertTrue(shown, text)
        }
        engine.disconnect()
    }

    func testHeldTextAppearsWhenTheOutputEnds() async throws {
        let (engine, driver, _) = try await attachedTmuxEngine()
        driver.session(attempt: 0)?.emit("__TERMEX_TMUX_DET")
        driver.session(attempt: 0)?.endOutput(.exited(status: 0))
        let ended = await eventually(timeout: 1.5) { !engine.isConnected }
        XCTAssertTrue(ended)
        XCTAssertTrue(shownText(engine).hasSuffix("__TERMEX_TMUX_DET"))
        engine.disconnect()
    }

    func testAMarkerIsNotJoinedAcrossConnections() async throws {
        let (engine, driver, context) = try await attachedTmuxEngine()
        driver.session(attempt: 0)?.emit("ready__TERMEX_TMUX_DET")
        let held = await eventually { self.shownText(engine).hasSuffix("ready") }
        XCTAssertTrue(held)
        engine.disconnect()

        let restarted = await eventually(timeout: 5) {
            engine.start(using: context)
            return driver.session(attempt: 1)?.sentText.contains("attach-session -t") == true
        }
        XCTAssertTrue(restarted)
        driver.session(attempt: 1)?.emit(TmuxAttachResult.attached.marker)
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        driver.session(attempt: 1)?.emit("ACHED__")
        let shown = await eventually { self.shownText(engine).hasSuffix("ACHED__") }
        XCTAssertTrue(shown, "text of the new connection completed a marker of the old one")
        XCTAssertTrue(engine.isConnected)
        engine.disconnect()
    }

    func testDetachInTheBackgroundIsNotUndoneOnReturn() async throws {
        let (engine, driver, context) = try await connectTmuxEngine()
        driver.session(attempt: 0)?.emit(TmuxAttachResult.attached.marker)
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        engine.applicationDidEnterBackground()
        driver.session(attempt: 0)?.emit(TmuxClientEnd.detached.marker)
        driver.session(attempt: 0)?.endOutput(.exited(status: 0))
        let ended = await eventually { !engine.isConnected }
        XCTAssertTrue(ended)

        engine.applicationDidBecomeActive(using: context)
        let reopened = await eventually(timeout: 2) { driver.openCount() > 1 }
        XCTAssertFalse(reopened)
        XCTAssertTrue(engine.showReconnectPrompt)
        engine.disconnect()
    }

    /// Anything in the pane can print the marker. Only the end of the connection counts.
    func testLostConnectionReconnectsEvenAfterADetachMarker() async throws {
        let (engine, driver, _) = try await connectTmuxEngine()
        driver.session(attempt: 0)?.emit(TmuxAttachResult.attached.marker)
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        driver.session(attempt: 0)?.emit(TmuxClientEnd.detached.marker)
        driver.session(attempt: 0)?.endOutput(.connectionLost)
        let reopened = await eventually(timeout: 5) { driver.openCount() == 2 }
        XCTAssertTrue(reopened)
        engine.disconnect()
    }

    // MARK: Starting tmux without the login shell

    func testAttachScriptGoesOnlyToTheLoader() async throws {
        let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: true)
        driver.holdLoader(attempt: 0)
        engine.start(using: context)
        let attaching = await eventually { engine.connectionPhase == .attachingTmux }
        XCTAssertTrue(attaching)
        let session = try XCTUnwrap(driver.session(attempt: 0))
        XCTAssertEqual(session.command, TmuxSessionPlan.loaderCommand)

        engine.send(ArraySlice(Array("x".utf8)))
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(session.sentText, "", "something was typed into a program that never asked for the script")

        session.emit(TmuxSessionPlan.scriptReadyMarker + "\r\n")
        let sent = await eventually { session.sentText.contains("attach-session -t") }
        XCTAssertTrue(sent)
        engine.disconnect()
    }

    func testServerThatRefusesCommandsGetsTheLoaderTyped() async throws {
        let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: true)
        driver.refuseCommand(attempt: 0)
        engine.start(using: context)
        let attaching = await eventually { driver.session(attempt: 0)?.sentText.contains("attach-session -t") == true }
        XCTAssertTrue(attaching)
        let session = try XCTUnwrap(driver.session(attempt: 0))
        XCTAssertTrue(session.sentText.hasPrefix(TmuxSessionPlan.loaderInput))
        session.emit(TmuxAttachResult.created.marker)
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)

        // The login shell is still there after a detach. Nobody may work on in it.
        session.emit(TmuxClientEnd.detached.marker)
        let closed = await eventually { session.isClosed && engine.showReconnectPrompt }
        XCTAssertTrue(closed)
        XCTAssertEqual(engine.statusText, "Detached from tmux. The session keeps running on the server.")
        XCTAssertEqual(driver.openCount(), 1)
        engine.disconnect()
    }

    func testAccountThatEndsInsteadOfRunningTheCommandGetsTheLoaderTypedNextTime() async throws {
        let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: true)
        driver.holdLoader(attempt: 0)
        engine.start(using: context)
        let attaching = await eventually { engine.connectionPhase == .attachingTmux }
        XCTAssertTrue(attaching)
        driver.session(attempt: 0)?.endOutput(.exited(status: 1))

        let typed = await eventually(timeout: 5) {
            driver.session(attempt: 1)?.sentText.hasPrefix(TmuxSessionPlan.loaderInput) == true
        }
        XCTAssertTrue(typed)
        XCTAssertNil(driver.session(attempt: 1)?.command)
        engine.disconnect()
    }

    func testEveryAttachFailureOffersAConnectionWithoutTmux() async throws {
        for result in [TmuxAttachResult.tmuxTooOld, .attachFailed, .workingDirectoryMissing] {
            let (engine, driver, _) = try await connectTmuxEngine()
            driver.session(attempt: 0)?.emit(result.marker + "\r\n")
            let failed = await eventually { engine.pendingTmuxFailure == result }
            XCTAssertTrue(failed)
            XCTAssertTrue(engine.canRetryWithoutTmux, "\(result)")
            engine.disconnect()
        }
    }

    func testAttachTimeoutShowsWhatTheServerPrinted() async throws {
        let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: true)
        engine.persistentTmuxAttachTimeout = .milliseconds(500)
        driver.holdLoader(attempt: 0)
        engine.start(using: context)
        let attaching = await eventually { driver.session(attempt: 0) != nil }
        XCTAssertTrue(attaching)
        driver.session(attempt: 0)?.emit("You must change your password now.\r\n")

        let failed = await eventually(timeout: 5) { engine.pendingTmuxFailure == .attachFailed }
        XCTAssertTrue(failed)
        XCTAssertTrue(engine.terminalController.transcriptText().contains("You must change your password now."))
        XCTAssertTrue(engine.canRetryWithoutTmux)
        engine.disconnect()
    }

    /// The server has answered. A return to the app must neither ask again nor hide the answer,
    /// whichever comes first.
    func testDefinitiveAttachFailureIsNotRetriedByAReturnToTheApp() async throws {
        enum Order: CaseIterable { case returnFirst, failureInTheBackground, backgroundWhileClosing }
        for order in Order.allCases {
            for result in [TmuxAttachResult.tmuxMissing, .tmuxTooOld, .attachFailed, .workingDirectoryMissing, .sessionGone] {
                let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: true)
                let closeGate = Gate()
                driver.holdClose(attempt: 0, until: closeGate)
                engine.start(using: context)
                let attaching = await eventually { driver.session(attempt: 0)?.sentText.contains("attach-session -t") == true }
                XCTAssertTrue(attaching)
                let fail = {
                    driver.session(attempt: 0)?.emit(result.marker + "\r\n")
                    return await self.eventually { engine.pendingTmuxFailure == result }
                }
                let failed: Bool
                switch order {
                case .returnFirst:
                    suspendAndReturn(engine, context)
                    failed = await fail()
                    await closeGate.open()
                case .failureInTheBackground:
                    engine.applicationDidEnterBackground()
                    failed = await fail()
                    await closeGate.open()
                    try? await Task.sleep(for: .milliseconds(100))
                    engine.applicationDidBecomeActive(using: context)
                case .backgroundWhileClosing:
                    failed = await fail()
                    suspendAndReturn(engine, context)
                    await closeGate.open()
                }
                XCTAssertTrue(failed, "\(order), \(result)")
                let retried = await eventually(timeout: 0.2) {
                    driver.openCount() > 1 || engine.lifecycleState != .failed || engine.pendingTmuxFailure != result
                }
                XCTAssertFalse(retried, "\(order), \(result)")
                XCTAssertTrue(engine.showReconnectPrompt, "\(order), \(result)")
                XCTAssertNotNil(engine.connectionReport.lastError)

                engine.requestReconnect(using: context)
                let reopened = await eventually { driver.openCount() == 2 }
                XCTAssertTrue(reopened, "\(order), \(result): the user's Reconnect did nothing")
                engine.disconnect()
            }
        }
    }

    func testAttachTimeoutDoesNotCountTheTimeInTheBackground() async throws {
        let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: true)
        engine.persistentTmuxAttachTimeout = .milliseconds(300)
        driver.holdLoader(attempt: 0)
        engine.start(using: context)
        let attaching = await eventually { driver.session(attempt: 0) != nil && engine.lifecycleState == .attachingTmux }
        XCTAssertTrue(attaching)
        engine.applicationDidEnterBackground()
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(engine.pendingTmuxFailure)

        engine.applicationDidBecomeActive(using: context)
        XCTAssertNil(engine.pendingTmuxFailure)
        let failed = await eventually { engine.pendingTmuxFailure == .attachFailed }
        XCTAssertTrue(failed)
        let retried = await eventually(timeout: 0.3) { driver.openCount() > 1 }
        XCTAssertFalse(retried)
        engine.disconnect()
    }

    func testStuckForwardStopDoesNotKeepAFailedTmuxShellOpen() async throws {
        let config = PortForwardConfig(type: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetAddress: "127.0.0.1", targetPort: 3000)
        let (engine, transport, driver, context) = try makeSSHEngine(portForwards: [config], persistentTmux: true)
        engine.forwardStopWaitLimit = .milliseconds(200)
        engine.start(using: context)
        let started = await eventually { engine.activeForwards.first?.status == .active }
        XCTAssertTrue(started)
        let old = try XCTUnwrap(engine.activeForwards.first)
        let stopGate = Gate()
        await transport.holdStops(until: stopGate)

        driver.session(attempt: 0)?.emit(TmuxAttachResult.tmuxMissing.marker + "\r\n")
        let failed = await eventually { engine.pendingTmuxFailure == .tmuxMissing }
        XCTAssertTrue(failed)
        engine.requestReconnectWithoutTmux(using: context)
        let connected = await eventually { engine.isConnected && driver.openCount() == 2 }
        XCTAssertTrue(connected, "the shell stayed open behind a forward that did not stop")
        let restored = await eventually { engine.activeForwards.map(\.status) == [.active] }
        XCTAssertTrue(restored)

        await stopGate.open()
        let stopped = await eventually { await transport.stoppedHandleIDs().contains(old.handle.id) }
        XCTAssertTrue(stopped)
        try? await Task.sleep(for: .milliseconds(100))
        let stops = await transport.stoppedHandleIDs().filter { $0 == old.handle.id }
        XCTAssertEqual(stops.count, 1, "the forward was released twice")
        engine.disconnect()
    }

    // MARK: Idle timeout

    func testTmuxOutputDoesNotCountAsActivityButPlainShellOutputDoes() async throws {
        for persistentTmux in [true, false] {
            let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: persistentTmux)
            engine.start(using: context)
            let opened = await eventually { driver.session(attempt: 0) != nil }
            XCTAssertTrue(opened)
            if persistentTmux { driver.session(attempt: 0)?.emit(TmuxAttachResult.attached.marker) }
            let connected = await eventually { engine.isConnected }
            XCTAssertTrue(connected)

            engine.recordActivity(at: Date(timeIntervalSinceNow: -600))
            driver.session(attempt: 0)?.emit("12:01\r\n")
            let drawn = await eventually { engine.terminalController.transcriptText().contains("12:01") }
            XCTAssertTrue(drawn)
            XCTAssertEqual(engine.hasExceededIdleTimeout(300), persistentTmux)

            engine.send(ArraySlice(Array("\u{1B}[0n".utf8)))
            XCTAssertEqual(engine.hasExceededIdleTimeout(300), persistentTmux)
            engine.send(ArraySlice(Array("a".utf8)))
            XCTAssertFalse(engine.hasExceededIdleTimeout(300))
            engine.disconnect()
        }
    }

    func testStartupLinesKeepOutOfTheShellHistory() {
        let input = startupInput(
            environment: [
                ServerEnvironmentVariable(key: "EXAMPLE_B", value: "it's"),
                ServerEnvironmentVariable(key: "EXAMPLE_A", value: "synthetic"),
            ],
            commands: ["  uptime ", "", "cat <<END\nkept\nEND"]
        )
        XCTAssertEqual(
            input,
            " export EXAMPLE_A='synthetic'\n export EXAMPLE_B='it'\"'\"'s'\n uptime\n cat <<END\nkept\nEND\n"
        )
        XCTAssertNil(startupInput(environment: [], commands: [" "]))
    }

    func testInterruptedConnectionKeepsReasonAndOffersReconnect() async throws {
        let (engine, _, driver, _) = try await connectedSSHEngine()
        XCTAssertEqual(engine.establishedSessionKind, .plainShell)
        driver.session(attempt: 0)?.endOutput()
        let closed = await eventually { !engine.isConnected }
        XCTAssertTrue(closed)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(engine.establishedSessionKind)
        XCTAssertTrue(engine.showReconnectPrompt)
        XCTAssertEqual(engine.statusText, "Connection interrupted.")
        XCTAssertEqual(engine.connectionReport.lastError, "The connection closed unexpectedly.")
        XCTAssertEqual(engine.sessionBadge, .error)
        engine.disconnect()
    }

    // MARK: Returning to a suspended session (#60)

    private func suspendAndReturn(_ engine: TerminalSessionEngine, _ context: ModelContext) {
        engine.applicationDidEnterBackground()
        engine.applicationDidBecomeActive(using: context)
    }

    func testForegroundChecksConnectionAndKeepsBufferBeforeShowingConnected() async throws {
        let (engine, _, driver, context) = try await connectedSSHEngine()
        let session = try XCTUnwrap(driver.session(attempt: 0))
        session.emit("keep-me\r\n")
        let drawn = await eventually { engine.terminalController.transcriptText().contains("keep-me") }
        XCTAssertTrue(drawn)
        let gate = Gate()
        session.livenessGate = gate
        session.livenessAnswer = true

        suspendAndReturn(engine, context)

        XCTAssertEqual(engine.connectionPhase, .checkingConnection, "becoming active must not turn the session green")
        XCTAssertEqual(engine.statusText, "Checking connection")
        XCTAssertNotEqual(engine.sessionBadge, .connected)
        XCTAssertEqual(
            TerminalConnectionIndicator.resolve(
                isConnected: engine.isConnected,
                lifecycle: engine.lifecycleState,
                sessionBadge: engine.sessionBadge,
                hasError: false,
                kind: engine.establishedSessionKind
            ),
            .paused
        )
        XCTAssertTrue(engine.terminalController.transcriptText().contains("keep-me"), "the buffer must survive the check")

        await gate.open()
        let confirmed = await eventually { engine.connectionPhase == .connected }
        XCTAssertTrue(confirmed, "a quiet but responsive shell completes the check without output")
        XCTAssertNil(engine.statusText)
        XCTAssertEqual(engine.sessionBadge, .connected)
        XCTAssertEqual(driver.openCount(), 1)
        XCTAssertTrue(engine.terminalController.transcriptText().contains("keep-me"))
        engine.disconnect()
    }

    func testForegroundCheckFailureReconnectsInsteadOfTurningGreen() async throws {
        let (engine, _, driver, context) = try await connectedSSHEngine()
        let session = try XCTUnwrap(driver.session(attempt: 0))
        session.livenessAnswer = false

        suspendAndReturn(engine, context)

        let reopened = await eventually(timeout: 5) { driver.openCount() == 2 }
        XCTAssertTrue(reopened, "an unanswered check must take the reconnect path")
        let recovered = await eventually(timeout: 5) { engine.connectionPhase == .connected && engine.isConnected }
        XCTAssertTrue(recovered)
        XCTAssertEqual(driver.openCount(), 2)
        // The shell is another one, also after its first output.
        let drawn = await eventually {
            engine.terminalController.transcriptText().components(separatedBy: "~$").count == 3
        }
        XCTAssertTrue(drawn)
        XCTAssertEqual(engine.statusText, "Connected again in a new shell. The earlier shell ended.")
        XCTAssertEqual(engine.sessionBadge, .connected)
        engine.disconnect()
    }

    func testFailedCheckOfATmuxSessionReturnsToThatSession() async throws {
        let (engine, driver, context) = try await connectTmuxEngine()
        driver.session(attempt: 0)?.emit(TmuxAttachResult.attached.marker + "\r\n")
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        driver.session(attempt: 0)?.livenessAnswer = false

        suspendAndReturn(engine, context)

        let restoring = await eventually(timeout: 5) { driver.session(attempt: 1)?.sentText.contains("attach-session -t") == true }
        XCTAssertTrue(restoring, "an unanswered check must take the reconnect path")
        let script = try XCTUnwrap(driver.session(attempt: 1)).sentText
        XCTAssertTrue(script.contains(#"printf '\n%s\n' "$termex_tmux_marker_session_gone""#), "a reconnect must use the restore script")
        driver.session(attempt: 1)?.emit(TmuxAttachResult.attached.marker + "\r\n")
        let recovered = await eventually { engine.isConnected }
        XCTAssertTrue(recovered)
        XCTAssertEqual(engine.establishedSessionKind, .persistentTmux)
        XCTAssertEqual(driver.openCount(), 2)
        engine.disconnect()
    }

    /// The output can have waited on this device since before the interruption.
    func testOldOutputDoesNotCancelTheReconnectOfADeadConnection() async throws {
        let (engine, _, driver, context) = try await connectedSSHEngine()
        let session = try XCTUnwrap(driver.session(attempt: 0))
        let gate = Gate()
        session.livenessGate = gate
        session.livenessAnswer = false

        suspendAndReturn(engine, context)
        session.emit("stale\r\n")
        let shown = await eventually { engine.connectionPhase == .connected }
        XCTAssertTrue(shown)

        await gate.open()
        let reopened = await eventually(timeout: 5) { driver.openCount() == 2 }
        XCTAssertTrue(reopened, "old output took the dead connection for a live one")
        engine.disconnect()
    }

    /// The probe has failed, but the shell still delivers what it received before.
    func testOutputThatDrainsAfterAFailedCheckKeepsTheReconnect() async throws {
        let (engine, _, driver, context) = try makeSSHEngine()
        let closeGate = Gate()
        driver.holdClose(attempt: 0, until: closeGate)
        engine.start(using: context)
        let connected = await eventually { engine.terminalController.transcriptText().contains("~$") }
        XCTAssertTrue(connected)
        let session = try XCTUnwrap(driver.session(attempt: 0))
        session.livenessAnswer = false

        suspendAndReturn(engine, context)
        let checked = await eventually { engine.connectionPhase == .reconnecting }
        XCTAssertTrue(checked)
        session.emit("last words\r\n")
        let drained = await eventually { engine.terminalController.transcriptText().contains("last words") }
        XCTAssertTrue(drained)
        await closeGate.open()

        let reopened = await eventually(timeout: 5) { driver.openCount() == 2 && engine.isConnected }
        XCTAssertTrue(reopened, "the last output took the dead connection for a live one")
        let reopenedAgain = await eventually(timeout: 0.3) { driver.openCount() > 2 }
        XCTAssertFalse(reopenedAgain)
        engine.disconnect()
    }

    func testCheckWaitsForTheNetwork() async throws {
        let (engine, _, driver, context) = try await connectedSSHEngine()
        let session = try XCTUnwrap(driver.session(attempt: 0))
        session.livenessAnswer = true
        engine.isNetworkAvailable = { false }

        suspendAndReturn(engine, context)
        let waiting = await eventually { engine.statusText == "Waiting for the network" }
        XCTAssertTrue(waiting)
        XCTAssertEqual(session.livenessCheckCount, 0, "a probe without a network closes the connection")
        XCTAssertTrue(engine.isConnected)

        engine.isNetworkAvailable = { true }
        let confirmed = await eventually { engine.connectionPhase == .connected }
        XCTAssertTrue(confirmed)
        XCTAssertEqual(session.livenessCheckCount, 1)
        XCTAssertNil(engine.statusText)
        XCTAssertEqual(driver.openCount(), 1)
        engine.disconnect()
    }

    /// A return to the app queues a reconnect, which must not undo the planned close.
    func testIdleCloseAfterAQuietReturnStaysClosed() async throws {
        let (engine, _, driver, context) = try await connectedSSHEngine()
        suspendAndReturn(engine, context)
        let confirmed = await eventually { engine.connectionPhase == .connected }
        XCTAssertTrue(confirmed)

        engine.recordActivity(at: Date(timeIntervalSinceNow: -600))
        await engine.closeIfIdle(after: 300)
        let closed = await eventually { !engine.isConnected }
        XCTAssertTrue(closed)
        let reopened = await eventually(timeout: 1) { driver.openCount() > 1 }
        XCTAssertFalse(reopened)
        XCTAssertEqual(engine.statusText, idleDisconnectStatusMessage(after: 300))
        XCTAssertTrue(engine.showReconnectPrompt)
        engine.disconnect()
    }

    func testForwardInUseKeepsAQuietSessionOpen() async throws {
        let (engine, transport, _, _) = try await connectedSSHEngine()
        _ = await engine.startForward(firstForward, source: .manual)
        await transport.setUsedPorts([8080])
        engine.recordActivity(at: Date(timeIntervalSinceNow: -600))
        await engine.closeIfIdle(after: 300)
        XCTAssertTrue(engine.isConnected)

        await transport.setUsedPorts([])
        await engine.closeIfIdle(after: 300)
        XCTAssertTrue(engine.isConnected, "the time counts from the last use")
        engine.recordActivity(at: Date(timeIntervalSinceNow: -600))
        await engine.closeIfIdle(after: 300)
        let closed = await eventually { !engine.isConnected }
        XCTAssertTrue(closed)
        engine.disconnect()
    }

    func testRefusedLoginIsNotSentAgainAfterAnAppSwitch() async throws {
        let openGate = Gate()
        let (engine, _, driver, context) = try makeSSHEngine()
        driver.holdOpen(attempt: 0, until: openGate)
        driver.failOpen(attempt: 0, with: SSHCoreError.authenticationFailed)
        engine.start(using: context)
        let opening = await eventually { driver.openCount() == 1 }
        XCTAssertTrue(opening)
        suspendAndReturn(engine, context)

        await openGate.open()
        let failed = await eventually { engine.connectionError != nil }
        XCTAssertTrue(failed)
        let reopened = await eventually(timeout: 1) { driver.openCount() > 1 }
        XCTAssertFalse(reopened)
        XCTAssertNotNil(engine.connectionError)
        XCTAssertTrue(engine.showReconnectPrompt)
        engine.disconnect()
    }

    // MARK: Passwords typed after a refused login

    private func password(_ authentication: SSHAuthentication?) -> String? {
        guard case .password(let password)? = authentication else { return nil }
        return password
    }

    func testPasswordTypedForAJumpHostGoesOnlyThere() async throws {
        let (engine, _, driver, context) = try makeSSHEngine()
        let jumpHost = ServerProfile(
            name: "Bastion", hostname: "jump.example.com", username: "ada", passwordKeychainID: savedPasswordID
        )
        context.insert(jumpHost)
        engine.server.jumpHostID = jumpHost.id
        try context.save()
        driver.failOpen(
            attempt: 0,
            with: SSHConnectionFailure(
                reason: .authenticationFailed,
                jumpHost: SSHJumpHost(hostname: "jump.example.com", port: 22, username: "ada", index: 0),
                banner: nil
            )
        )
        engine.start(using: context)
        let refused = await eventually { engine.connectionError != nil }
        XCTAssertTrue(refused)
        XCTAssertFalse(engine.canSaveTypedPassword, "the password is not that of this server")

        try await answerPassword("typed", engine, context)
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        let plan = try XCTUnwrap(driver.plan(attempt: 1))
        XCTAssertEqual(password(plan.proxyHops.first?.authentication), "typed")
        XCTAssertEqual(password(plan.auth), "secret", "the jump host's password was sent to the server")
        engine.disconnect()
    }

    func testTypedPasswordServesTheSessionUntilTheUserDisconnects() async throws {
        let (engine, _, driver, context) = try makeSSHEngine()
        driver.failOpen(attempt: 0, with: SSHCoreError.authenticationFailed)
        engine.start(using: context)
        try await answerPassword("typed", engine, context)
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        XCTAssertEqual(password(driver.plan(attempt: 1)?.auth), "typed")

        driver.session(attempt: 1)?.endOutput()
        let lost = await eventually { !engine.isConnected }
        XCTAssertTrue(lost)
        engine.requestReconnect(using: context)
        let reconnected = await eventually(timeout: 5) { engine.isConnected }
        XCTAssertTrue(reconnected)
        XCTAssertEqual(password(driver.plan(attempt: 2)?.auth), "typed", "the reconnect forgot the typed password")

        engine.disconnect()
        XCTAssertEqual(savedPassword, "secret", "nobody asked to save it")
        engine.start(using: context)
        let startedAgain = await eventually { engine.isConnected }
        XCTAssertTrue(startedAgain)
        XCTAssertEqual(password(driver.plan(attempt: 3)?.auth), "secret")
        engine.disconnect()
    }

    /// A pane that is on screen gets no onAppear, which would connect it.
    func testShortcutConnectsATerminalThatIsAlreadyOnScreen() async throws {
        let (engine, _, driver, context) = try await connectedSSHEngine()
        driver.session(attempt: 0)?.endOutput()
        let lost = await eventually { !engine.isConnected && engine.showReconnectPrompt }
        XCTAssertTrue(lost)
        let store = TermexShortcutRequestStore()
        store.request(.runSnippet(serverID: engine.server.id, snippetID: UUID()))
        guard case .request(let envelope) = store.consumePending() else { return XCTFail("expected request") }
        store.activate(envelope)
        defer { _ = store.discardActive(requestID: envelope.id) }

        let delivery = ShortcutSnippetDelivery(viewModel: TerminalSessionViewModel(engine: engine), modelContext: context) { _ in
            XCTFail("the snippet does not exist")
        }
        let delivering = Task { await delivery.deliver() }
        let connected = await eventually(timeout: 5) { engine.isConnected && driver.openCount() == 2 }
        XCTAssertTrue(connected)
        await delivering.value
        engine.disconnect()
    }

    func testShortcutSnippetThatCannotBeReadIsNotReportedAsDeleted() async throws {
        let (engine, _, _, context) = try await connectedSSHEngine()
        let snippet = Snippet(name: "Uptime", command: "uptime")
        context.insert(snippet)
        try context.save()
        let store = TermexShortcutRequestStore()
        let feedback = ShortcutFeedbackCenter.shared
        defer { feedback.dismiss() }
        var reads = 0
        var delivered: [UUID] = []
        var delivery = ShortcutSnippetDelivery(
            viewModel: TerminalSessionViewModel(engine: engine),
            modelContext: context,
            run: { delivered.append($0.id) },
            fetchSnippets: { _, _ in
                reads += 1
                throw CocoaError(.fileReadUnknown)
            }
        )

        let failed = try activateShortcut(.runSnippet(serverID: engine.server.id, snippetID: snippet.id))
        defer { _ = store.discardActive(requestID: failed.id) }
        await delivery.deliver()
        let message = try XCTUnwrap(feedback.current)
        XCTAssertEqual(message.kind, .failure)
        XCTAssertEqual(message.requestID, failed.id)
        XCTAssertTrue(message.text.contains("could not be loaded"), message.text)
        XCTAssertTrue(message.text.contains("Nothing was sent"), message.text)
        XCTAssertTrue(message.text.contains("Run the shortcut again"), message.text)
        XCTAssertFalse(message.text.contains("no longer exists"), message.text)

        // The store works again, but the request was claimed: only a new one sends the snippet.
        await delivery.deliver()
        XCTAssertEqual(reads, 1)
        delivery.fetchSnippets = { try $0.fetch($1) }
        await delivery.deliver()
        XCTAssertEqual(delivered, [], "a failed request was replayed")

        let retry = try activateShortcut(.runSnippet(serverID: engine.server.id, snippetID: snippet.id))
        defer { _ = store.discardActive(requestID: retry.id) }
        await delivery.deliver()
        await delivery.deliver()
        XCTAssertEqual(delivered, [snippet.id])
        XCTAssertEqual(feedback.current?.kind, .success)
        XCTAssertEqual(feedback.current?.requestID, retry.id)
        engine.disconnect()
    }

    func testShortcutReportsADeletedSnippetOnlyWhenTheReadFindsNone() async throws {
        let (engine, _, _, context) = try await connectedSSHEngine()
        // Another snippet exists, so only the id decides.
        context.insert(Snippet(name: "Other", command: "date"))
        try context.save()
        let store = TermexShortcutRequestStore()
        let feedback = ShortcutFeedbackCenter.shared
        defer { feedback.dismiss() }
        let request = try activateShortcut(.runSnippet(serverID: engine.server.id, snippetID: UUID()))
        defer { _ = store.discardActive(requestID: request.id) }

        await ShortcutSnippetDelivery(
            viewModel: TerminalSessionViewModel(engine: engine),
            modelContext: context,
            run: { _ in XCTFail("the snippet does not exist") }
        ).deliver()

        let message = try XCTUnwrap(feedback.current)
        XCTAssertEqual(message.kind, .failure)
        XCTAssertEqual(message.requestID, request.id)
        XCTAssertTrue(message.text.contains("no longer exists"), message.text)
        XCTAssertTrue(message.text.contains("Nothing was sent"), message.text)
        engine.disconnect()
    }

    func testExpiredOrSupersededShortcutNeitherReadsNorSendsItsSnippet() async throws {
        let (engine, _, _, context) = try await connectedSSHEngine()
        let store = TermexShortcutRequestStore()
        let feedback = ShortcutFeedbackCenter.shared
        feedback.dismiss()
        let delivery = ShortcutSnippetDelivery(
            viewModel: TerminalSessionViewModel(engine: engine),
            modelContext: context,
            run: { _ in XCTFail("an outdated request was sent") },
            fetchSnippets: { _, _ in
                XCTFail("an outdated request read the store")
                return []
            }
        )

        let expired = ShortcutRequestEnvelope(
            request: .runSnippet(serverID: engine.server.id, snippetID: UUID()),
            createdAt: Date(timeIntervalSinceNow: -TermexShortcutRequestStore.requestExpiry - 1)
        )
        store.activate(expired)
        defer { _ = store.discardActive(requestID: expired.id) }
        await delivery.deliver()

        let older = try activateShortcut(.runSnippet(serverID: engine.server.id, snippetID: UUID()))
        defer { _ = store.discardActive(requestID: older.id) }
        store.request(.openServer(serverID: UUID()))
        defer { _ = store.consumePending() }
        await delivery.deliver()

        // The expiry watcher and the newer request report these, not the terminal.
        XCTAssertNil(feedback.current)
        engine.disconnect()
    }

    /// Queues a shortcut request and hands it to its terminal, as the root view does.
    private func activateShortcut(_ request: PendingShortcutRequest) throws -> ShortcutRequestEnvelope {
        let store = TermexShortcutRequestStore()
        store.request(request)
        guard case .request(let envelope) = store.consumePending() else {
            throw CocoaError(.coderValueNotFound)
        }
        store.activate(envelope)
        return envelope
    }

    /// Sync can leave two copies of a snippet. The one that runs is the one that Shortcuts offered.
    func testShortcutRunsTheCopyOfASnippetThatWasOffered() async throws {
        let (engine, _, _, context) = try await connectedSSHEngine()
        let id = UUID()
        let date = Date(timeIntervalSince1970: 1_000_000)
        for command in ["uptime", "date"] {
            context.insert(Snippet(id: id, name: "Check", command: command, createdAt: date))
            try context.save()
        }
        let store = TermexShortcutRequestStore()
        store.request(.runSnippet(serverID: engine.server.id, snippetID: id))
        guard case .request(let envelope) = store.consumePending() else { return XCTFail("expected request") }
        XCTAssertTrue(store.handOver(envelope))
        defer { _ = store.discardActive(requestID: envelope.id) }

        let stored = try context.fetch(FetchDescriptor<Snippet>(sortBy: ShortcutRecords.snippetOrder))
        let offered = ShortcutRecords.entities(from: stored) { $0.command }
        var ran: [String] = []
        await ShortcutSnippetDelivery(
            viewModel: TerminalSessionViewModel(engine: engine),
            modelContext: context,
            run: { ran.append($0.command) }
        ).deliver()
        XCTAssertEqual(ran, ["date"])
        XCTAssertEqual(ran, offered)
        engine.disconnect()
    }

    func testTypedPasswordStaysWithItsHostWhenTheServerIsEdited() async throws {
        let (engine, _, driver, context) = try makeSSHEngine()
        driver.failOpen(attempt: 0, with: SSHCoreError.authenticationFailed)
        engine.start(using: context)
        try await answerPassword("typed", engine, context)
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)

        engine.server.hostname = "elsewhere.example.com"
        driver.session(attempt: 1)?.endOutput()
        let lost = await eventually { !engine.isConnected }
        XCTAssertTrue(lost)
        engine.requestReconnect(using: context)
        let reconnected = await eventually(timeout: 5) { engine.isConnected }
        XCTAssertTrue(reconnected)
        XCTAssertEqual(driver.plan(attempt: 2)?.host.hostname, "elsewhere.example.com")
        XCTAssertEqual(password(driver.plan(attempt: 2)?.auth), "secret", "the typed password went to another host")
        engine.disconnect()
    }

    func testTypedPasswordIsSavedOnlyOnceTheServerHasAcceptedIt() async throws {
        let (engine, _, driver, context) = try makeSSHEngine()
        driver.failOpen(attempt: 0, with: SSHCoreError.authenticationFailed)
        driver.failOpen(attempt: 1, with: SSHCoreError.authenticationFailed)
        engine.start(using: context)
        try await answerPassword("wrong", saving: true, engine, context)
        try await answerPassword("right", saving: true, engine, context)
        XCTAssertEqual(savedPassword, "secret", "a refused password replaced the saved one")
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        XCTAssertEqual(savedPassword, "right")
        engine.disconnect()
    }

    /// Waits for the error sheet and answers its password field.
    private func answerPassword(
        _ password: String,
        saving: Bool = false,
        _ engine: TerminalSessionEngine,
        _ context: ModelContext
    ) async throws {
        // The cleanup of the failed attempt runs after its error appears.
        let asked = await eventually { engine.connectionError != nil && engine.showReconnectPrompt }
        XCTAssertTrue(asked)
        try await Task.sleep(for: .milliseconds(100))
        engine.connectionError = nil
        engine.savesTypedPassword = saving
        engine.connectWithPassword(password, using: context)
    }

    func testFailedReconnectDoesNotNameTheKeysSkippedBefore() async throws {
        let (engine, _, driver, context) = try makeSSHEngine()
        let key = KeyRecord(name: "Lost key", keyType: "ssh-ed25519", keychainID: "lifecycle-lost-key")
        context.insert(key)
        engine.server.authMode = .auto
        engine.server.preferredKeyIDs = [key.keychainID]
        try context.save()
        engine.start(using: context)
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        XCTAssertEqual(engine.connectionReport.skippedKeys?.count, 1)
        driver.session(attempt: 0)?.endOutput()
        let lost = await eventually { !engine.isConnected }
        XCTAssertTrue(lost)

        // Without a key and a password, the next attempt fails before it has a report.
        context.delete(key)
        engine.server.preferredKeyIDs = []
        try context.save()
        secureStore.adapter.delete(savedPasswordID)
        engine.requestReconnect(using: context)
        let failed = await eventually { engine.connectionError != nil }
        XCTAssertTrue(failed)
        XCTAssertEqual(driver.openCount(), 1)
        XCTAssertNil(engine.connectionReport.skippedKeys)
        XCTAssertNotNil(engine.connectionReport.lastError)
        engine.disconnect()
    }

    func testPassphraseEnteredInAnotherPaneAnswersThisPrompt() async throws {
        let (engine, _, _, _) = try await connectedSSHEngine()
        let key = KeyPrompt(keychainID: "lifecycle-shared-\(UUID().uuidString)", displayName: "Shared")
        defer { KeyUnlockCache.shared.clear(id: key.keychainID) }
        let generation = engine.connectionGeneration
        let request = Task { await engine.requestPassphrase(for: key, generation: generation) }
        let prompted = await eventually { engine.passphrasePrompt != nil }
        XCTAssertTrue(prompted)

        KeyUnlockCache.shared.storePassphrase("synthetic", for: key.keychainID)
        let answer = await request.value
        XCTAssertEqual(answer, "synthetic")
        XCTAssertNil(engine.passphrasePrompt)
        engine.disconnect()
    }

    func testOutputDuringCheckConfirmsConnection() async throws {
        let (engine, _, driver, context) = try await connectedSSHEngine()
        let session = try XCTUnwrap(driver.session(attempt: 0))
        let gate = Gate()
        session.livenessGate = gate
        session.livenessAnswer = true

        suspendAndReturn(engine, context)
        XCTAssertEqual(engine.connectionPhase, .checkingConnection)
        let checking = await eventually { session.livenessCheckCount == 1 }
        XCTAssertTrue(checking)
        session.emit("fresh\r\n")

        let confirmed = await eventually { engine.connectionPhase == .connected }
        XCTAssertTrue(confirmed)
        engine.disconnect()
        await gate.open()
    }

    func testNetworkRestoreWhileConnectedChecksConnection() async throws {
        let (engine, _, driver, context) = try await connectedSSHEngine()
        let session = try XCTUnwrap(driver.session(attempt: 0))
        let gate = Gate()
        session.livenessGate = gate
        session.livenessAnswer = true

        engine.networkDidRestore(using: context)

        XCTAssertEqual(engine.connectionPhase, .checkingConnection)
        await gate.open()
        let confirmed = await eventually { engine.connectionPhase == .connected }
        XCTAssertTrue(confirmed)
        XCTAssertEqual(session.livenessCheckCount, 1)
        engine.disconnect()
    }

    /// Unlike a return to the app, a restored network has queued no reconnect before the check.
    func testFailedCheckAfterNetworkRestoreReconnects() async throws {
        let (engine, _, driver, context) = try await connectedSSHEngine()
        driver.session(attempt: 0)?.livenessAnswer = false

        engine.networkDidRestore(using: context)

        let recovered = await eventually(timeout: 5) { driver.openCount() == 2 && engine.connectionPhase == .connected }
        XCTAssertTrue(recovered)
        XCTAssertTrue(engine.isConnected)
        engine.disconnect()
    }

    func testLocalReconnectNoticesStayOutOfTranscriptAndAreReported() async throws {
        let (engine, _, driver, context) = try await connectedSSHEngine()
        let session = try XCTUnwrap(driver.session(attempt: 0))
        session.emit("output of the first shell\r\n")
        let drewFirst = await eventually {
            engine.terminalController.transcriptText().contains("output of the first shell")
        }
        XCTAssertTrue(drewFirst)
        session.livenessAnswer = false

        suspendAndReturn(engine, context)
        let reopened = await eventually(timeout: 5) {
            driver.openCount() == 2 && engine.connectionPhase == .connected
        }
        XCTAssertTrue(reopened)
        try XCTUnwrap(driver.session(attempt: 1)).emit("output of the second shell\r\n")
        let drewSecond = await eventually {
            engine.terminalController.transcriptText().contains("output of the second shell")
        }
        XCTAssertTrue(drewSecond)

        // Only what the two shells printed, each once and in order. The control sequences between them set the
        // terminal back for the new shell.
        let transcript = engine.terminalController.transcriptText()
        let export = String(decoding: engine.terminalController.exportTranscript(), as: UTF8.self)
        for text in [transcript, export] {
            XCTAssertEqual(
                text.replacingOccurrences(
                    of: #"\x1B(\[[0-9;?<]*[A-Za-z]|\(B|[78])"#, with: "", options: .regularExpression
                ),
                "~$ output of the first shell\r\n~$ output of the second shell\r\n"
            )
        }
        let reported = SessionEventStore.shared.recentEvents(for: engine.server.id).map(\.kind)
        for kind in ["connection.check.started", "connection.check.failed", "shell.replaced"] {
            XCTAssertEqual(reported.filter { $0 == kind }.count, 1, "\(kind) in \(reported)")
        }
        engine.disconnect()
    }

    // MARK: - Reconnecting without the user

    private func loseAttachedTmuxSession(_ engine: TerminalSessionEngine, _ driver: LifecycleDriverState) async {
        driver.session(attempt: 0)?.emit(TmuxAttachResult.attached.marker + "\r\n")
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        driver.session(attempt: 0)?.endOutput()
        let lost = await eventually { !engine.isConnected }
        XCTAssertTrue(lost)
    }

    // MARK: Statuses that go away by themselves (#343)

    /// Attaches the given attempt to its tmux session and waits until its clear timer runs.
    private func resumeTmuxSession(
        _ engine: TerminalSessionEngine, _ driver: LifecycleDriverState, attempt: Int, _ clock: StatusClock
    ) async {
        let attaching = await eventually(timeout: 8) {
            driver.session(attempt: attempt)?.sentText.contains("attach-session -t") == true
        }
        XCTAssertTrue(attaching)
        let timers = clock.startedCount
        driver.session(attempt: attempt)?.emit(TmuxAttachResult.attached.marker + "\r\n")
        let resumed = await eventually { engine.sessionBadge == .reconnected && clock.startedCount == timers + 1 }
        XCTAssertTrue(resumed)
    }

    private func dropConnection(_ engine: TerminalSessionEngine, _ driver: LifecycleDriverState, attempt: Int) async {
        driver.session(attempt: attempt)?.endOutput()
        let dropped = await eventually { !engine.isConnected }
        XCTAssertTrue(dropped)
        XCTAssertEqual(engine.statusText, "Reconnecting")
    }

    func testReconnectTimerKeepsTheStatusOfALaterDrop() async throws {
        let (engine, driver, _) = try await connectTmuxEngine()
        let clock = StatusClock()
        engine.waitToClearStatus = clock.wait
        await loseAttachedTmuxSession(engine, driver)
        await resumeTmuxSession(engine, driver, attempt: 1, clock)

        await dropConnection(engine, driver, attempt: 1)
        await clock.advance(to: 2.5)
        XCTAssertEqual(clock.waitingCount, 0)
        // The next attempt can already show its own progress here, but never nothing.
        XCTAssertNotNil(engine.statusText, "the timer of the earlier resume cleared the reconnect status")
        engine.disconnect()
    }

    func testTimersOfTwoQuickResumesKeepNewerStatuses() async throws {
        let (engine, driver, context) = try await connectTmuxEngine()
        let clock = StatusClock()
        engine.waitToClearStatus = clock.wait
        await loseAttachedTmuxSession(engine, driver)
        await resumeTmuxSession(engine, driver, attempt: 1, clock)
        await clock.advance(to: 1)
        await dropConnection(engine, driver, attempt: 1)
        await resumeTmuxSession(engine, driver, attempt: 2, clock)
        await dropConnection(engine, driver, attempt: 2)

        await clock.advance(to: 2.5)
        XCTAssertEqual(clock.waitingCount, 1, "only the first timer is due")
        XCTAssertNotNil(engine.statusText, "the timer of the first resume cleared a newer status")

        engine.disconnect()
        XCTAssertNil(engine.statusText)
        engine.start(using: context)
        let attaching = await eventually { engine.lifecycleState == .attachingTmux }
        XCTAssertTrue(attaching)
        let status = try XCTUnwrap(engine.statusText)
        await clock.advance(to: 3.5)
        XCTAssertEqual(clock.waitingCount, 0)
        XCTAssertEqual(engine.statusText, status, "a timer from before the disconnect cleared a newer status")
        engine.disconnect()
    }

    func testHeldNoticeOfTheSecondQuickReconnectClearsAtItsOwnDeadline() async throws {
        let (engine, _, driver, context) = try await connectedSSHEngine()
        let clock = StatusClock()
        engine.waitToClearStatus = clock.wait
        let notice = "Connected again in a new shell. The earlier shell ended."
        for attempt in 1...2 {
            driver.session(attempt: attempt - 1)?.livenessAnswer = false
            suspendAndReturn(engine, context)
            let reconnected = await eventually(timeout: 5) {
                clock.startedCount == attempt && engine.statusText == notice
                    && engine.terminalController.transcriptText().components(separatedBy: "~$").count == attempt + 2
            }
            XCTAssertTrue(reconnected)
            if attempt == 1 { await clock.advance(to: 2) }
        }

        await clock.advance(to: 6)
        XCTAssertEqual(clock.waitingCount, 1, "only the first timer is due")
        XCTAssertEqual(engine.statusText, notice, "the first timer cleared the second notice")
        await clock.advance(to: 8)
        XCTAssertEqual(clock.waitingCount, 0)
        XCTAssertNil(engine.statusText)
        engine.disconnect()
    }

    func testAutomaticReconnectGoesOnAfterAttemptsThatCannotReachTheServer() async throws {
        let (engine, driver, context) = try await connectTmuxEngine()
        driver.failOpen(attempt: 1, with: ChannelError.ioOnClosedChannel)
        driver.failOpen(attempt: 2, with: SSHCoreError.timeout)
        await loseAttachedTmuxSession(engine, driver)

        let failedTwice = await eventually(timeout: 8) {
            driver.openCount() == 3 && engine.connectionReport.lastError != nil
        }
        XCTAssertTrue(failedTwice, "one failed attempt ended the automatic reconnect")
        XCTAssertNil(engine.connectionError, "the error sheet opened over a reconnect that goes on")
        XCTAssertNotEqual(engine.sessionBadge, .error)
        XCTAssertEqual(engine.lifecycleState, .reconnecting)

        // The path comes back: the next attempt does not wait for the long delay.
        try? await Task.sleep(nanoseconds: 100_000_000)
        engine.networkDidRestore(using: context)
        XCTAssertEqual(engine.statusText, "Network restored. Attempting to reconnect")
        let attaching = await eventually(timeout: 5) {
            driver.session(attempt: 3)?.sentText.contains("attach-session -t") == true
        }
        XCTAssertTrue(attaching)
        driver.session(attempt: 3)?.emit(TmuxAttachResult.attached.marker + "\r\n")
        let recovered = await eventually { engine.isConnected }
        XCTAssertTrue(recovered)
        engine.disconnect()
    }

    func testAutomaticReconnectStopsAtAnErrorOnlyTheUserCanCure() async throws {
        let (engine, driver, _) = try await connectTmuxEngine()
        driver.failOpen(attempt: 1, with: SSHCoreError.authenticationFailed)
        await loseAttachedTmuxSession(engine, driver)

        let failed = await eventually(timeout: 5) { engine.connectionError != nil }
        XCTAssertTrue(failed)
        XCTAssertEqual(engine.lifecycleState, .failed)
        XCTAssertTrue(engine.showReconnectPrompt)
        engine.disconnect()
    }

    func testFirstConnectionThatFailsIsNotRetried() async throws {
        let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: true)
        driver.failOpen(attempt: 0, with: ChannelError.ioOnClosedChannel)
        engine.start(using: context)
        let failed = await eventually { engine.lifecycleState == .failed }
        XCTAssertTrue(failed)
        XCTAssertNotNil(engine.connectionError)
        XCTAssertTrue(engine.showReconnectPrompt)
        engine.disconnect()
    }

    func testScheduledReconnectWaitsForTheForeground() async throws {
        let (engine, driver, context) = try await connectTmuxEngine()
        await loseAttachedTmuxSession(engine, driver)
        XCTAssertEqual(engine.lifecycleState, .reconnecting)

        engine.applicationDidEnterBackground()
        let reopened = await eventually(timeout: 2) { driver.openCount() > 1 }
        XCTAssertFalse(reopened, "a connection was opened while the app was in the background")
        XCTAssertEqual(engine.lifecycleState, .suspended)

        engine.applicationDidBecomeActive(using: context)
        let resumed = await eventually(timeout: 5) { driver.openCount() == 2 }
        XCTAssertTrue(resumed)
        engine.disconnect()
    }

    func testConnectionMadeInTheBackgroundIsCheckedOnReturn() async throws {
        let openGate = Gate()
        let (engine, _, driver, context) = try makeSSHEngine()
        driver.holdOpen(attempt: 0, until: openGate)
        engine.start(using: context)
        let opening = await eventually { driver.openCount() == 1 }
        XCTAssertTrue(opening)

        engine.applicationDidEnterBackground()
        await openGate.open()
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        let session = try XCTUnwrap(driver.session(attempt: 0))
        let livenessGate = Gate()
        session.livenessGate = livenessGate
        session.livenessAnswer = true

        engine.applicationDidBecomeActive(using: context)
        XCTAssertEqual(engine.connectionPhase, .checkingConnection)
        await livenessGate.open()
        let confirmed = await eventually { engine.connectionPhase == .connected }
        XCTAssertTrue(confirmed)
        engine.disconnect()
    }

    /// The store can be unreadable only because the device is locked, so the return tries again.
    func testReturnReconnectsAfterRecordsCouldNotBeReadInTheBackground() async throws {
        let openGate = Gate()
        let (engine, _, driver, context) = try makeSSHEngine()
        driver.holdOpen(attempt: 0, until: openGate)
        driver.failOpen(attempt: 0, with: ConnectionStoreReadError(records: .keys, underlying: CocoaError(.fileReadNoPermission)))
        engine.start(using: context)
        let opening = await eventually { driver.openCount() == 1 }
        XCTAssertTrue(opening)

        engine.applicationDidEnterBackground()
        await openGate.open()
        let failed = await eventually { engine.connectionReport.lastError != nil }
        XCTAssertTrue(failed)
        engine.applicationDidBecomeActive(using: context)

        let reconnected = await eventually(timeout: 5) { driver.openCount() == 2 && engine.isConnected }
        XCTAssertTrue(reconnected)
        engine.disconnect()
    }

    func testReconnectPressedWhileConnectingLeavesLaterRecoveryWorking() async throws {
        let openGate = Gate()
        let (engine, _, driver, context) = try makeSSHEngine()
        driver.holdOpen(attempt: 0, until: openGate)
        engine.start(using: context)
        let opening = await eventually { driver.openCount() == 1 }
        XCTAssertTrue(opening)

        engine.requestReconnect(using: context)
        await openGate.open()
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)

        driver.session(attempt: 0)?.endOutput()
        let offered = await eventually { !engine.isConnected && engine.showReconnectPrompt }
        XCTAssertTrue(offered, "the answered Reconnect still suppressed the prompt")
        XCTAssertEqual(engine.statusText, "Connection interrupted.")
        engine.disconnect()
    }

    func testShellThatKeepsClosingBeforeTheAttachStopsReconnecting() async throws {
        let (engine, driver, _) = try await connectTmuxEngine()
        for attempt in 0..<3 {
            let attaching = await eventually(timeout: 5) {
                driver.session(attempt: attempt)?.sentText.contains("attach-session -t") == true
            }
            XCTAssertTrue(attaching)
            driver.session(attempt: attempt)?.emit("This account is not available.\r\n")
            driver.session(attempt: attempt)?.endOutput()
        }

        let stopped = await eventually { engine.pendingTmuxFailure == .attachFailed }
        XCTAssertTrue(stopped, "the engine kept reconnecting to a server that closes every shell")
        XCTAssertTrue(engine.showReconnectPrompt)
        XCTAssertEqual(engine.lifecycleState, .failed)
        XCTAssertTrue(engine.terminalController.transcriptText().contains("This account is not available."))
        engine.disconnect()
    }

    private func connectWithoutTmux() async throws -> (TerminalSessionEngine, LifecycleDriverState, ModelContext) {
        let (engine, driver, context) = try await connectTmuxEngine()
        driver.session(attempt: 0)?.emit(TmuxAttachResult.tmuxMissing.marker + "\r\n")
        let failed = await eventually { engine.pendingTmuxFailure == .tmuxMissing }
        XCTAssertTrue(failed)
        engine.requestReconnectWithoutTmux(using: context)
        let connected = await eventually(timeout: 5) { engine.isConnected }
        XCTAssertTrue(connected)
        return (engine, driver, context)
    }

    func testLostShellWithoutTmuxIsReportedInsteadOfTryingTmuxAgain() async throws {
        let (engine, driver, _) = try await connectWithoutTmux()
        driver.session(attempt: 1)?.endOutput()
        let offered = await eventually { !engine.isConnected && engine.showReconnectPrompt }
        XCTAssertTrue(offered)
        XCTAssertEqual(engine.statusText, "Connection interrupted.")
        XCTAssertNotEqual(engine.lifecycleState, .reconnecting)
        engine.disconnect()
    }

    func testShellWithoutTmuxStaysWithoutTmuxAfterTheBackground() async throws {
        let (engine, driver, context) = try await connectWithoutTmux()
        engine.applicationDidEnterBackground()
        driver.session(attempt: 1)?.endOutput()
        let lost = await eventually { !engine.isConnected }
        XCTAssertTrue(lost)

        engine.applicationDidBecomeActive(using: context)
        let resumed = await eventually(timeout: 5) { engine.isConnected }
        XCTAssertTrue(resumed)
        XCTAssertEqual(engine.establishedSessionKind, .plainShell)
        XCTAssertEqual(driver.session(attempt: 2)?.sentText.contains("attach-session -t"), false)
        engine.disconnect()
    }

    func testSavedSessionOfAnEarlierLaunchIsRestoredNotReplaced() async throws {
        let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: true, savedTmuxSession: true)
        engine.start(using: context)
        let attaching = await eventually { driver.session(attempt: 0)?.sentText.contains("attach-session -t") == true }
        XCTAssertTrue(attaching)
        let script = try XCTUnwrap(driver.session(attempt: 0)).sentText
        XCTAssertTrue(script.contains(#"printf '\n%s\n' "$termex_tmux_marker_session_gone""#), "a saved session that ended would be replaced silently")
        engine.disconnect()
    }

    func testFirstConnectionInterruptedByTheBackgroundIsStillAFirstConnection() async throws {
        let openGate = Gate()
        let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: true)
        driver.holdOpen(attempt: 0, until: openGate)
        driver.failOpen(attempt: 0, with: ChannelError.ioOnClosedChannel)
        engine.start(using: context)
        let opening = await eventually { driver.openCount() == 1 }
        XCTAssertTrue(opening)
        engine.applicationDidEnterBackground()
        await openGate.open()
        let failed = await eventually { engine.lifecycleState == .failed }
        XCTAssertTrue(failed)

        engine.applicationDidBecomeActive(using: context)
        let attaching = await eventually(timeout: 5) {
            driver.session(attempt: 1)?.sentText.contains("attach-session -t") == true
        }
        XCTAssertTrue(attaching)
        let script = try XCTUnwrap(driver.session(attempt: 1)).sentText
        XCTAssertFalse(script.contains(#"printf '\n%s\n' "$termex_tmux_marker_session_gone""#), "no session was ever attached, so none can have ended")
        engine.disconnect()
    }

    // MARK: - What a new session starts from

    func testNewSessionDoesNotInheritTerminalModesOfTheLostOne() async throws {
        let (engine, _, driver, context) = try await connectedSSHEngine()
        let emulator = TerminalEmulatorView(
            controller: engine.terminalController,
            onPaste: { _ in true },
            onInput: { _ in },
            onResize: { _, _ in }
        )
        let coordinator = emulator.makeCoordinator()
        // A display link keeps the view alive until then.
        defer { engine.terminalController.dispose() }
        let view = engine.terminalController.makeOrReuseView(
            delegate: coordinator,
            fontName: "Menlo",
            fontSize: 14,
            foregroundColor: .green,
            backgroundColor: .black,
            rendererBackend: .swiftTerm,
            allowMouseReporting: true,
            optionAsMetaKey: true,
            allowClipboardWriting: true
        )
        // A full-screen program that never gets to clean up.
        driver.session(attempt: 0)?.emit("\u{1B}[?1049h\u{1B}[?1000h\u{1B}[?1h\u{1B}[>1u\u{1B}[?2004h")
        let modesOn = await eventually {
            view.getTerminal().bracketedPasteMode && view.getTerminal().isCurrentBufferAlternate
        }
        XCTAssertTrue(modesOn)

        driver.session(attempt: 0)?.endOutput()
        let lost = await eventually { !engine.isConnected }
        XCTAssertTrue(lost)
        engine.requestReconnect(using: context)
        let modesOff = await eventually(timeout: 5) {
            driver.openCount() == 2 && !view.getTerminal().bracketedPasteMode
        }
        XCTAssertTrue(modesOff, "the new shell inherited the modes of the lost program")
        let terminal = view.getTerminal()
        XCTAssertFalse(terminal.isCurrentBufferAlternate)
        XCTAssertFalse(terminal.applicationCursor)
        XCTAssertTrue(terminal.mouseMode == .off)
        XCTAssertTrue(terminal.keyboardEnhancementFlags.isEmpty)
        engine.disconnect()
    }

    func testBannerLinesStartAtTheLeftEdgeWithoutControlCharacters() async throws {
        let (engine, _, driver, context) = try makeSSHEngine()
        driver.setBanner("Notice\nSecond line\r\n\u{1B}[1mThird\tline", attempt: 0)
        engine.start(using: context)
        let drawn = await eventually { engine.terminalController.transcriptText().contains("~$") }
        XCTAssertTrue(drawn)
        let bytes = String(decoding: engine.terminalController.exportTranscript(), as: UTF8.self)
        XCTAssertEqual(bytes, "Notice\r\nSecond line\r\n[1mThird\tline\r\n~$ ")
        engine.disconnect()
    }

    func testAuthenticationIsRecordedOnlyWhenTheServerAccepted() async throws {
        let (engine, _, driver, context) = try makeSSHEngine()
        let serverID = engine.server.id
        driver.failOpen(attempt: 0, with: SSHCoreError.authenticationFailed)
        engine.start(using: context)
        let failed = await eventually { engine.lifecycleState == .failed }
        XCTAssertTrue(failed)
        var states = SessionEventStore.shared.recentEvents(for: serverID).map(\.state)
        XCTAssertTrue(states.contains("connect.failed"))
        XCTAssertFalse(states.contains("auth.success"), "a refused login was recorded as authenticated")

        engine.requestReconnect(using: context)
        let connected = await eventually(timeout: 5) { engine.isConnected }
        XCTAssertTrue(connected)
        states = SessionEventStore.shared.recentEvents(for: serverID).map(\.state)
        XCTAssertTrue(states.contains("auth.success"))
        engine.disconnect()
    }

    func testForwardTheUserStoppedStaysStoppedOverAReconnect() async throws {
        let config = PortForwardConfig(type: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetAddress: "127.0.0.1", targetPort: 3000)
        let (engine, _, driver, context) = try makeSSHEngine(portForwards: [config])
        engine.start(using: context)
        let restored = await eventually { engine.activeForwards.first?.status == .active }
        XCTAssertTrue(restored)
        let row = try XCTUnwrap(engine.activeForwards.first)
        await engine.stopForward(row)
        XCTAssertEqual(engine.activeForwards.map(\.status), [.inactive], "the row is where the forward can be started again")
        XCTAssertNil(engine.forwardError, "a stopped forward is no fault")

        driver.session(attempt: 0)?.endOutput()
        let lost = await eventually { !engine.isConnected }
        XCTAssertTrue(lost)
        engine.requestReconnect(using: context)
        let reconnected = await eventually(timeout: 5) { engine.isConnected && driver.openCount() == 2 }
        XCTAssertTrue(reconnected)
        let restarted = await eventually(timeout: 0.5) { engine.activeForwards.contains { $0.status == .active } }
        XCTAssertFalse(restarted, "the reconnect started a forward the user had stopped")
        let stopped = try XCTUnwrap(engine.activeForwards.first)
        XCTAssertTrue(stopped.isStoppedByUser)
        let retried = await engine.retryForward(stopped)
        XCTAssertNotNil(retried)
        XCTAssertEqual(engine.activeForwards.map(\.status), [.active])

        // A connection the user makes anew starts from the settings again.
        engine.disconnect()
        engine.start(using: context)
        let startedAgain = await eventually { engine.activeForwards.first?.status == .active }
        XCTAssertTrue(startedAgain)
        engine.disconnect()
    }

    /// A forward that the user added exists only in the list, so every failure must leave it there.
    func testForwardAddedByHandSurvivesAFailedTmuxAttach() async throws {
        let (engine, _, driver, context) = try makeSSHEngine(persistentTmux: true)
        engine.start(using: context)
        let attaching = await eventually { driver.session(attempt: 0)?.sentText.contains("attach-session -t") == true }
        XCTAssertTrue(attaching)
        driver.session(attempt: 0)?.emit(TmuxAttachResult.attached.marker)
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        _ = await engine.startForward(firstForward, source: .manual)

        driver.session(attempt: 0)?.endOutput(.connectionLost)
        let attachingAgain = await eventually(timeout: 5) {
            driver.session(attempt: 1)?.sentText.contains("attach-session -t") == true
        }
        XCTAssertTrue(attachingAgain)
        driver.session(attempt: 1)?.emit(TmuxAttachResult.tmuxMissing.marker)
        let failed = await eventually { engine.pendingTmuxFailure == .tmuxMissing }
        XCTAssertTrue(failed)
        XCTAssertEqual(engine.activeForwards.map(\.status), [.inactive])

        engine.requestReconnectWithoutTmux(using: context)
        let restored = await eventually(timeout: 5) { engine.activeForwards.map(\.status) == [.active] }
        XCTAssertTrue(restored)
        XCTAssertEqual(engine.activeForwards.map(\.forward.bindPort), [8080])
        engine.disconnect()
    }

    func testForwardAddedByHandSurvivesADropWhileItWaitsForItsRestore() async throws {
        let stopGate = Gate()
        let (engine, transport, driver, context) = try await connectedSSHEngine()
        _ = await engine.startForward(firstForward, source: .manual)
        await transport.holdStops(until: stopGate)
        driver.session(attempt: 0)?.endOutput()
        let lost = await eventually { !engine.isConnected }
        XCTAssertTrue(lost)

        // The restore of this connection waits for the old listener when the connection drops again.
        engine.requestReconnect(using: context)
        let reconnected = await eventually(timeout: 5) { engine.isConnected }
        XCTAssertTrue(reconnected)
        driver.session(attempt: 1)?.endOutput()
        let lostAgain = await eventually { !engine.isConnected }
        XCTAssertTrue(lostAgain)
        XCTAssertEqual(engine.activeForwards.map(\.forward.bindPort), [8080], "the forward is gone without a message")

        await stopGate.open()
        engine.requestReconnect(using: context)
        let restored = await eventually(timeout: 5) { engine.activeForwards.map(\.status) == [.active] }
        XCTAssertTrue(restored)
        engine.disconnect()
    }

    func testTwoForwardsOnOnePortNameTheConflict() async throws {
        let configs = [3000, 3000, 4000].map {
            PortForwardConfig(type: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetAddress: "127.0.0.1", targetPort: $0)
        }
        let (engine, transport, _, context) = try makeSSHEngine(portForwards: configs)
        engine.start(using: context)
        let settled = await eventually { engine.activeForwards.count == 2 && engine.forwardError != nil }
        XCTAssertTrue(settled)
        XCTAssertEqual(engine.activeForwards.map(\.status), [.active, .error])
        XCTAssertEqual(engine.activeForwards.last?.forward.targetPort, 4000)
        XCTAssertTrue(engine.activeForwards.last?.lastError?.contains("same address and port") == true)
        let started = await transport.startedHandles()
        XCTAssertEqual(started.count, 1, "the same forward twice is started once")
        engine.disconnect()
    }

    // MARK: - Text encoding and banner

    func testLatin1SessionIsConvertedInBothDirections() async throws {
        let (engine, _, driver, context) = try makeSSHEngine()
        engine.server.textEncoding = .isoLatin1
        engine.start(using: context)
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        let session = try XCTUnwrap(driver.session(attempt: 0))
        session.emit(bytes: [0x63, 0x61, 0x66, 0xE9])
        let drawn = await eventually { engine.terminalController.transcriptText().contains("café") }
        XCTAssertTrue(drawn)
        engine.send(ArraySlice(Array("é".utf8)))
        let sent = await eventually { session.sentBytes == Data([0xE9]) }
        XCTAssertTrue(sent)
        engine.disconnect()
    }

    func testBannerIsShownWhileTheLoginStillWaits() async throws {
        let openGate = Gate()
        let (engine, _, driver, context) = try makeSSHEngine()
        driver.setBanner("Approve at https://example.com/login", attempt: 0)
        driver.holdOpen(attempt: 0, until: openGate)
        engine.start(using: context)
        let shown = await eventually {
            engine.statusText == "Message from example.com: Approve at https://example.com/login"
        }
        XCTAssertTrue(shown)
        await openGate.open()
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        engine.disconnect()
    }

    // MARK: - Servers saved with Mosh

    func testAServerSavedWithMoshAttachesItsTmuxSessionOverSSH() async throws {
        let (engine, _, driver, context) = try makeSSHEngine(
            persistentTmux: true, storedTransport: ConnectionTransport.removedMoshRawValue
        )
        let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)

        engine.start(using: context)
        let attaching = await eventually { driver.session(attempt: 0)?.sentText.contains("attach-session -t") == true }
        XCTAssertTrue(attaching, "the SSH shell never got the attach script")
        XCTAssertEqual(driver.session(attempt: 0)?.command, TmuxSessionPlan.loaderCommand)
        // The script still looks for the name that a Mosh connection gave its session.
        let compactID = server.id.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        XCTAssertEqual(driver.session(attempt: 0)?.sentText.contains("termex_\(compactID.prefix(12))$"), true)

        driver.session(attempt: 0)?.emit(TmuxAttachResult.attached.marker + "\r\n")
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        XCTAssertEqual(engine.establishedSessionKind, .persistentTmux)
        XCTAssertEqual(server.connectionTransportRaw, ConnectionTransport.removedMoshRawValue)

        driver.session(attempt: 0)?.emit(TmuxClientEnd.detached.marker)
        driver.session(attempt: 0)?.endOutput(.exited(status: 0))
        let detached = await eventually { !engine.isConnected && engine.showReconnectPrompt }
        XCTAssertTrue(detached)
        XCTAssertEqual(engine.statusText, "Detached from tmux. The session keeps running on the server.")
        engine.disconnect()
    }

    func testIdleDisconnectMessageExplainsCause() {
        XCTAssertEqual(idleDisconnectStatusMessage(after: 300), "Disconnected after 5 minutes of inactivity (Settings)")
        XCTAssertEqual(idleDisconnectStatusMessage(after: 60), "Disconnected after 1 minute of inactivity (Settings)")
    }

    func testDemoSessionIsDistinctKind() async throws {
        let context = ModelContext(try makeContainer())
        let server = ServerProfile(name: "Demo", hostname: "example.com", username: "deploy")
        context.insert(server)
        let engine = TerminalSessionEngine(server: server, isDemoModeEnabled: { true })
        engine.start(using: context)
        XCTAssertEqual(engine.establishedSessionKind, .demo)
        engine.disconnect()
        XCTAssertNil(engine.establishedSessionKind)
    }

    func testExitInTheDemoTerminalOffersAWayOn() async throws {
        let context = ModelContext(try makeContainer())
        let server = ServerProfile(name: "Demo", hostname: "example.com", username: "deploy")
        context.insert(server)
        let engine = TerminalSessionEngine(server: server, isDemoModeEnabled: { true })
        engine.start(using: context)
        engine.send(ArraySlice(Array("exit\r".utf8)))
        let ended = await eventually { !engine.isConnected && engine.showReconnectPrompt }
        XCTAssertTrue(ended)
        XCTAssertEqual(engine.statusText, "Session ended.")
        XCTAssertEqual(engine.lifecycleState, .idle)

        engine.requestReconnect(using: context)
        let connected = await eventually { engine.isConnected }
        XCTAssertTrue(connected)
        XCTAssertFalse(engine.showReconnectPrompt)
        engine.disconnect()
    }

    func testConnectionIndicatorOnlyShowsGreenWhenConfirmed() {
        func resolve(
            connected: Bool,
            _ lifecycle: SessionLifecycleState,
            badge: SessionBadge? = nil,
            error: Bool = false,
            kind: EstablishedSessionKind? = nil
        ) -> TerminalConnectionIndicator {
            .resolve(isConnected: connected, lifecycle: lifecycle, sessionBadge: badge, hasError: error, kind: kind)
        }
        XCTAssertEqual(resolve(connected: false, .idle), .idle)
        XCTAssertEqual(resolve(connected: false, .attachingTmux), .pending)
        XCTAssertEqual(resolve(connected: false, .connected), .disconnected)
        XCTAssertEqual(resolve(connected: false, .failed, badge: .error), .failed)
        XCTAssertEqual(resolve(connected: false, .idle, error: true), .failed)
        XCTAssertEqual(resolve(connected: true, .connected, kind: .plainShell), .connected)
        XCTAssertEqual(resolve(connected: true, .connected, kind: .persistentTmux), .connected)
        XCTAssertEqual(resolve(connected: true, .connected, kind: .demo), .demo)
        XCTAssertEqual(resolve(connected: true, .connected, kind: .local), .local)
        XCTAssertEqual(resolve(connected: true, .suspended, badge: .paused, kind: .plainShell), .paused)
        XCTAssertNotEqual(TerminalConnectionIndicator.idle.color, .green)
        XCTAssertNotEqual(TerminalConnectionIndicator.demo.color, TerminalConnectionIndicator.local.color)
    }

    // MARK: - Helpers

    private var savedPasswordID = ""
    private var secureStore = LifecycleSecureStore()
    private var savedPassword: String? {
        secureStore.adapter.read(savedPasswordID).map { String(decoding: $0, as: UTF8.self) }
    }

    func testPlainShellBuildsNoTmuxConfiguration() async throws {
        var configs: [TmuxSessionConfig] = []
        let (engine, _, driver, context) = try makeSSHEngine(startupSnippets: ["uptime"]) { configs.append($0) }

        engine.start(using: context)
        let connected = await eventually { engine.connectionPhase == .connected }
        XCTAssertTrue(connected)
        let typed = await eventually { driver.session(attempt: 0)?.sentText.contains("uptime") == true }
        XCTAssertTrue(typed)
        XCTAssertTrue(configs.isEmpty)
        engine.disconnect()
    }

    func testTmuxConfigurationIsBuiltOnceFromTheCommandsThatCanRun() async throws {
        var configs: [TmuxSessionConfig] = []
        let (engine, _, driver, context) = try makeSSHEngine(
            persistentTmux: true,
            startupSnippets: ["uptime", "ssh {{host}}", "cd /srv"]
        ) { configs.append($0) }

        engine.start(using: context)
        let sent = await eventually { driver.session(attempt: 0)?.sentText.contains("cd /srv") == true }
        XCTAssertTrue(sent)

        XCTAssertEqual(configs.count, 1)
        XCTAssertEqual(configs.first?.startupCommand, StartupCommandPlan.joinCommands(["uptime", "cd /srv"]))
        XCTAssertEqual(configs.first?.terminalIsUTF8, true)
        let text = try XCTUnwrap(driver.session(attempt: 0)).sentText
        XCTAssertTrue(text.contains("uptime"))
        XCTAssertFalse(text.contains("{{host}}"))
        engine.disconnect()
    }

    private func makeSSHEngine(
        portForwards: [PortForwardConfig] = [],
        persistentTmux: Bool = false,
        savedTmuxSession: Bool = false,
        storedTransport: String? = nil,
        startupSnippets: [String] = [],
        onTmuxConfig: @escaping (TmuxSessionConfig) -> Void = { _ in }
    ) throws -> (TerminalSessionEngine, ForwardCheckTransport, LifecycleDriverState, ModelContext) {
        let context = ModelContext(try makeContainer())
        let passwordID = "lifecycle-\(UUID().uuidString)"
        let server = ServerProfile(name: "Lifecycle", hostname: "example.com", username: "deploy", passwordKeychainID: passwordID)
        server.portForwards = portForwards
        server.usePersistentTmux = persistentTmux
        server.connectionTransportRaw = storedTransport
        server.startupSnippetCommands = startupSnippets
        context.insert(server)
        try context.save()

        savedPasswordID = passwordID
        secureStore = LifecycleSecureStore()
        secureStore.seed(id: passwordID, data: Data("secret".utf8))
        let transport = ForwardCheckTransport()
        let driver = LifecycleDriverState()
        let registry = TerminalTransportRegistry(
            sshDriver: AnyTerminalTransportDriver(LifecycleSSHDriver(state: driver))
        )
        let engine = TerminalSessionEngine(
            server: server,
            isDemoModeEnabled: { false },
            transport: transport.adapter,
            transportRegistry: registry,
            secureStore: secureStore.adapter,
            hasSavedTmuxSession: { _ in savedTmuxSession },
            makeTmuxSessionConfig: { server, commands, isUTF8 in
                let config = server.tmuxSessionConfig(startupCommands: commands, terminalIsUTF8: isUTF8)
                onTmuxConfig(config)
                return config
            }
        )
        engine.isNetworkAvailable = { true }
        return (engine, transport, driver, context)
    }

    private func connectedSSHEngine() async throws -> (TerminalSessionEngine, ForwardCheckTransport, LifecycleDriverState, ModelContext) {
        let made = try makeSSHEngine()
        made.0.start(using: made.3)
        let connected = await eventually { made.0.connectionPhase == .connected }
        XCTAssertTrue(connected)
        // The session queues its "~$ " prompt before connecting. Wait until the
        // output loop has drawn it: output that arrives after a return to the
        // foreground counts as fresh evidence and would cancel the queued
        // reconnect (see the output loop in TerminalSessionEngine.connect).
        let promptDrawn = await eventually { made.0.terminalController.transcriptText().contains("~$") }
        XCTAssertTrue(promptDrawn, "the initial prompt must be drained before the test acts")
        return made
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([ServerProfile.self, KeyRecord.self, CertificateRecord.self, KnownHostRecord.self, Workplace.self, Snippet.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func eventually(timeout: TimeInterval = 2, _ condition: @MainActor () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return await condition()
    }
}

/// Stands in for the time that a status waits before it clears itself. It moves only when a test says so.
@MainActor
private final class StatusClock {
    private var now: TimeInterval = 0
    private var waiting: [(deadline: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = []
    private(set) var startedCount = 0
    var waitingCount: Int { waiting.count }

    func wait(_ delay: TimeInterval) async {
        startedCount += 1
        await withCheckedContinuation { waiting.append((now + delay, $0)) }
    }

    /// Wakes the timers that are due and gives them time to act.
    func advance(to time: TimeInterval) async {
        now = time
        let due = waiting.filter { $0.deadline <= time }
        waiting.removeAll { $0.deadline <= time }
        due.forEach { $0.continuation.resume() }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
}

/// A one-shot latch: `wait()` suspends until `open()`.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume() }
    }
}

private struct ForwardBindConflict: Error {}

/// SSH transport stub whose forward checks can be held suspended for one bind port.
private actor ForwardCheckTransport {
    private var activeBindPorts: Set<Int> = []
    private var gatedPort: Int?
    private var gate = Gate()
    private var checks = 0
    private var gatedChecks = 0
    private var bindConflicts = false
    private var heldPorts: [Int: UUID] = [:]
    private var started: [SSHForwardHandle] = []
    private var stopped: [UUID] = []
    private var startGatePort: Int?
    private var startGateAfterBind = false
    private var startGate = Gate()
    private var gatedStarts = 0
    private var stopGate: Gate?
    private var heldStops = 0
    private var failsNextStart = false
    func failNextStart() { failsNextStart = true }

    nonisolated var adapter: SSHTransportAdapter {
        SSHTransportAdapter(
            openShell: { _, _, _, _, _, _, _, _, _, _, _, _ in throw ChannelError.ioOnClosedChannel },
            disconnect: { _ in },
            startForward: { [self] _, _, forward, _, _, _, _, _ in try await start(forward) },
            stopForward: { [self] _, handle in await stop(handle) },
            checkForward: { [self] _, handle in await check(handle) },
            setNetworkPolicy: { _ in },
            forwardIsInUse: { [self] handle in await isInUse(handle) }
        )
    }

    private var usedPorts: Set<Int> = []
    func setUsedPorts(_ ports: Set<Int>) { usedPorts = ports }
    private func isInUse(_ handle: SSHForwardHandle) -> Bool { usedPorts.contains(handle.boundPort ?? -1) }

    func setActiveBindPorts(_ ports: Set<Int>) { activeBindPorts = ports }
    func setBindConflicts(_ enabled: Bool) { bindConflicts = enabled }
    /// Holds the next start on `port` (one-shot), before or after its bind.
    func gateStarts(onPort port: Int, afterBind: Bool = false) {
        startGatePort = port
        startGateAfterBind = afterBind
        startGate = Gate()
    }
    func releaseStarts() async { startGatePort = nil; await startGate.open() }
    func gatedStartCount() -> Int { gatedStarts }
    func holdStops(until gate: Gate) { stopGate = gate }
    func heldStopCount() -> Int { heldStops }
    func startedHandles() -> [SSHForwardHandle] { started }
    func stoppedHandleIDs() -> [UUID] { stopped }
    func heldPortCount() -> Int { heldPorts.count }

    /// Models a listener: with bind conflicts on, a port stays held until its
    /// handle is stopped, and a second bind on it fails.
    private func start(_ forward: SSHForward) async throws -> SSHForwardHandle {
        let gated = startGatePort == forward.bindPort
        if gated {
            startGatePort = nil
            gatedStarts += 1
            if !startGateAfterBind { await startGate.wait() }
        }
        if bindConflicts, heldPorts[forward.bindPort] != nil {
            throw ForwardBindConflict()
        }
        if failsNextStart {
            failsNextStart = false
            throw ForwardBindConflict()
        }
        let handle = SSHForwardHandle(id: UUID(), boundAddress: forward.bindAddress, boundPort: forward.bindPort)
        heldPorts[forward.bindPort] = handle.id
        started.append(handle)
        if gated, startGateAfterBind { await startGate.wait() }
        return handle
    }

    private func stop(_ handle: SSHForwardHandle) async {
        if let stopGate {
            heldStops += 1
            await stopGate.wait()
        }
        stopped.append(handle.id)
        if let port = handle.boundPort, heldPorts[port] == handle.id {
            heldPorts[port] = nil
        }
    }
    func gateChecks(onPort port: Int) { gatedPort = port; gate = Gate() }
    func releaseChecks() async { gatedPort = nil; await gate.open() }
    func checkCount() -> Int { checks }
    func gatedCheckCount() -> Int { gatedChecks }

    private func check(_ handle: SSHForwardHandle) async -> Bool {
        checks += 1
        if let gatedPort, handle.boundPort == gatedPort {
            gatedChecks += 1
            await gate.wait()
        }
        return activeBindPorts.contains(handle.boundPort ?? -1)
    }
}

private final class LifecycleDriverState: @unchecked Sendable {
    private let lock = NSLock()
    private var opens = 0
    private var sessions: [Int: LifecycleSession] = [:]
    private var openGates: [Int: Gate] = [:]
    private var closeGates: [Int: Gate] = [:]
    private var openErrors: [Int: any Error] = [:]
    private var banners: [Int: String] = [:]
    private var heldLoaders: Set<Int> = []
    private var refusedCommands: Set<Int> = []
    private var plans: [Int: ConnectionPlan] = [:]

    func notePlan(_ plan: ConnectionPlan?, attempt: Int) { lock.withLock { plans[attempt] = plan } }
    func plan(attempt: Int) -> ConnectionPlan? { lock.withLock { plans[attempt] } }
    func banner(attempt: Int) -> String? { lock.withLock { banners[attempt] } }

    /// The session does not answer like the loader, as when something else runs on the terminal.
    func holdLoader(attempt: Int) { lock.withLock { _ = heldLoaders.insert(attempt) } }
    /// The server opens a login shell instead of running the command.
    func refuseCommand(attempt: Int) { lock.withLock { _ = refusedCommands.insert(attempt) } }
    func failOpen(attempt: Int, with error: any Error) { lock.withLock { openErrors[attempt] = error } }
    func openError(attempt: Int) -> (any Error)? { lock.withLock { openErrors[attempt] } }
    func setBanner(_ banner: String, attempt: Int) { lock.withLock { banners[attempt] = banner } }
    func holdOpen(attempt: Int, until gate: Gate) { lock.withLock { openGates[attempt] = gate } }
    func holdClose(attempt: Int, until gate: Gate) { lock.withLock { closeGates[attempt] = gate } }
    func openCount() -> Int { lock.withLock { opens } }
    func session(attempt: Int) -> LifecycleSession? { lock.withLock { sessions[attempt] } }

    func beginOpen() -> (attempt: Int, gate: Gate?) {
        lock.withLock {
            defer { opens += 1 }
            return (opens, openGates[opens])
        }
    }

    func makeSession(
        attempt: Int,
        command: String? = nil,
        textEncoding: TerminalTextEncoding = .utf8
    ) -> LifecycleSession {
        lock.withLock {
            let refused = refusedCommands.contains(attempt)
            let session = LifecycleSession(
                closeGate: closeGates[attempt],
                bannerMessage: banners[attempt],
                command: refused ? nil : command,
                textEncoding: textEncoding,
                needsTypedCommand: refused,
                answersLoader: !heldLoaders.contains(attempt)
            )
            sessions[attempt] = session
            return session
        }
    }

    func makeNextSession(command: String? = nil) -> LifecycleSession {
        makeSession(attempt: beginOpen().attempt, command: command)
    }
}

private struct LifecycleSSHDriver: TerminalTransportDriver {
    let kind: ConnectionTransport = .ssh
    let state: LifecycleDriverState

    func open(
        context: TerminalTransportContext,
        progress: (@Sendable (SSHConnectionProgress) -> Void)?
    ) async throws -> TerminalTransportSession {
        let (attempt, gate) = state.beginOpen()
        state.notePlan(context.connectionPlan, attempt: attempt)
        progress?(.connectingTransport)
        progress?(.authenticating)
        if let banner = state.banner(attempt: attempt) {
            context.loginBanner?(SSHLoginBanner(hostname: "example.com", port: 22, text: banner))
        }
        // Ignores cancellation on purpose, like a handshake that cannot be interrupted.
        await gate?.wait()
        if let error = state.openError(attempt: attempt) { throw error }
        progress?(.openingShell)
        return state.makeSession(
            attempt: attempt,
            command: context.command,
            textEncoding: context.runtimeSettings.textEncoding
        )
    }
}

private final class LifecycleSession: TerminalTransportSession, @unchecked Sendable {
    let output: AsyncStream<[UInt8]>
    let bannerMessage: String?
    /// What the server runs on the terminal; nil for a login shell.
    let command: String?
    let textEncoding: TerminalTextEncoding
    let needsTypedCommand: Bool
    private let answersLoader: Bool
    private let continuation: AsyncStream<[UInt8]>.Continuation
    private let closeGate: Gate?
    private let lock = NSLock()
    private var closed = false
    private var sent = Data()

    init(
        closeGate: Gate?,
        bannerMessage: String?,
        command: String?,
        textEncoding: TerminalTextEncoding,
        needsTypedCommand: Bool,
        answersLoader: Bool
    ) {
        let (stream, continuation) = AsyncStream.makeStream(of: [UInt8].self)
        output = stream
        self.continuation = continuation
        self.closeGate = closeGate
        self.bannerMessage = bannerMessage
        self.command = command
        self.textEncoding = textEncoding
        self.needsTypedCommand = needsTypedCommand
        self.answersLoader = answersLoader
        continuation.yield(Array("~$ ".utf8))
        if command != nil { answerLoader() }
    }

    var isClosed: Bool { lock.withLock { closed } }

    /// Server output, and a server-side shell exit (EOF) without a client close.
    func emit(_ text: String) { emit(bytes: Array(text.utf8)) }
    func emit(bytes: [UInt8]) { continuation.yield(bytes) }
    var sentBytes: Data { lock.withLock { sent } }
    func endOutput(_ end: SSHShellEnd? = nil) {
        lock.withLock { _end = end }
        continuation.finish()
    }
    private var _end: SSHShellEnd?
    var end: SSHShellEnd? { lock.withLock { _end } }

    private func answerLoader() {
        guard answersLoader else { return }
        emit("\r\n" + TmuxSessionPlan.scriptReadyMarker + "\r\n")
    }

    /// What was sent, followed by the attach script in it, if any, as the loader reads it.
    var sentText: String {
        let raw = lock.withLock { String(decoding: sent, as: UTF8.self) }
        guard let script = raw.components(separatedBy: TmuxSessionPlan.loaderInput).last,
              script.contains(#"\0"#) else { return raw }
        var bytes: [UInt8] = []
        var rest = Array(script.utf8).filter { $0 != UInt8(ascii: "\n") }[...]
        while let byte = rest.first {
            if rest.starts(with: Array(#"\0"#.utf8)),
               let value = UInt8(String(decoding: rest.dropFirst(2).prefix(3), as: UTF8.self), radix: 8) {
                bytes.append(value)
                rest = rest.dropFirst(5)
            } else {
                bytes.append(byte)
                rest = rest.dropFirst()
            }
        }
        return raw + String(decoding: bytes, as: UTF8.self)
    }

    func send(_ data: Data) async throws {
        lock.withLock { sent.append(data) }
        if data.starts(with: Data(TmuxSessionPlan.loaderInput.utf8)) { answerLoader() }
    }
    func resize(columns: Int, rows: Int, pixelWidth: Int, pixelHeight: Int) {}

    /// nil: no probe. Otherwise the answer. The stream stays open after false, so that only the
    /// engine's own reaction to the answer can end it.
    var livenessAnswer: Bool? {
        get { lock.withLock { _livenessAnswer } }
        set { lock.withLock { _livenessAnswer = newValue } }
    }
    var livenessGate: Gate?
    private var _livenessAnswer: Bool?
    private var livenessChecks = 0
    var livenessCheckCount: Int { lock.withLock { livenessChecks } }

    func checkConnectionLiveness() async -> Bool? {
        lock.withLock { livenessChecks += 1 }
        await livenessGate?.wait()
        return livenessAnswer
    }

    func close() async {
        await closeGate?.wait()
        continuation.finish()
        lock.withLock { closed = true }
    }
}

private final class LifecycleSecureStore: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    func seed(id: String, data: Data) { lock.withLock { storage[id] = data } }

    var adapter: SecureStoreAdapter {
        SecureStoreAdapter(
            read: { [self] id in lock.withLock { storage[id] } },
            presenceStatus: { [self] id in lock.withLock { storage[id] == nil ? .missing : .present } },
            save: { [self] id, data in lock.withLock { storage[id] = data } },
            delete: { [self] id in lock.withLock { _ = storage.removeValue(forKey: id) } }
        )
    }
}
