import ConfigKit
import NIOCore
import SSHCore
import SwiftData
import TerminalKit
import XCTest
@testable import Termex

@MainActor
final class RuntimeReliabilityTests: XCTestCase {
    func testAutoResumeReconnectBudgetAllowsMultipleAttempts() {
        var budget = TerminalSessionViewModel.AutoResumeReconnectBudget()

        XCTAssertFalse(budget.consume())

        budget.arm()
        XCTAssertTrue(budget.consume())
        XCTAssertTrue(budget.consume())
        XCTAssertTrue(budget.consume())
        XCTAssertFalse(budget.consume())

        budget.arm()
        budget.clear()
        XCTAssertFalse(budget.consume())
    }

    func testIdleTimeoutTracksLatestUserActivity() {
        let viewModel = TerminalSessionViewModel(
            server: ServerProfile(name: "Test", hostname: "example.com", username: "root")
        )
        let start = Date(timeIntervalSince1970: 100)

        viewModel.recordActivity(at: start)
        XCTAssertFalse(viewModel.hasExceededIdleTimeout(60, now: start.addingTimeInterval(59)))

        viewModel.recordActivity(at: start.addingTimeInterval(30))
        XCTAssertFalse(viewModel.hasExceededIdleTimeout(60, now: start.addingTimeInterval(89)))
        XCTAssertTrue(viewModel.hasExceededIdleTimeout(60, now: start.addingTimeInterval(91)))
    }

    /// The idle timeout must not mistake an answer of the terminal for the user, or the reverse.
    func testAutomaticTerminalRepliesAreToldApartFromInput() {
        let replies = ["\u{1B}[?65;4;1;2;6;21;22;17;28c", "\u{1B}[>0;276;0c", "\u{1B}[12;40R", "\u{1B}[0n", "\u{1B}[?1u", "\u{1B}]11;rgb:0000/0000/0000\u{1B}\\"]
        for reply in replies {
            XCTAssertTrue(isAutomaticTerminalReply(Array(reply.utf8)[...]), reply.debugDescription)
        }
        let input = ["a", "\r", "\u{03}", "\u{1B}", "\u{1B}[A", "\u{1B}OP", "\u{1B}[<64;10;5M", "\u{1B}[<0;10;5m", "\u{1B}[M !!", "\u{1B}[97;5u", "\u{1B}[200~x\u{1B}[201~"]
        for bytes in input {
            XCTAssertFalse(isAutomaticTerminalReply(Array(bytes.utf8)[...]), bytes.debugDescription)
        }
    }

    func testTerminalSessionViewStateOwnsStatusOverlayPolicy() {
        XCTAssertTrue(TerminalSessionViewState(statusText: "Connecting", isConnected: false, sessionBadge: nil).showsProgress)
        XCTAssertFalse(TerminalSessionViewState(statusText: "Connected", isConnected: true, sessionBadge: nil).showsProgress)
        XCTAssertFalse(TerminalSessionViewState(statusText: "Failed", isConnected: false, sessionBadge: .error).showsProgress)
        XCTAssertFalse(
            TerminalSessionViewState(
                statusText: "Session ended.", isConnected: false, sessionBadge: nil, offersReconnect: true
            ).showsProgress
        )
    }


    func testTerminalSessionEngineDemoInterfaceAvoidsNetworkLifecycle() async throws {
        let context = ModelContext(try makeContainer())
        let transport = RecordingSSHTransport()
        let engine = TerminalSessionEngine(
            server: ServerProfile(name: "Demo", hostname: "demo.termex.app", username: "demo"),
            isDemoModeEnabled: { true },
            transport: transport.adapter,
            makeDemoForwardListener: { _, onEvent in
                Task { @MainActor in onEvent(.ready) }
                return IdleDemoListener()
            }
        )

        engine.start(using: context)
        engine.send(ArraySlice(Array("help\r".utf8)))
        engine.applicationDidEnterBackground()
        engine.applicationDidBecomeActive(using: context)
        await engine.startForward(
            SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 0),
            source: .manual
        )
        await engine.updateForwardStatus()

        XCTAssertEqual(engine.lifecycleState, .connected)
        XCTAssertEqual(engine.connectionPhase, .connected)
        XCTAssertNil(engine.statusText)
        // Demo forwards and Files run against the simulated server.
        XCTAssertEqual(engine.activeForwards.map(\.status), [.active])
        XCTAssertNotNil(engine.transferConnectionContext)

        engine.disconnect()

        XCTAssertEqual(engine.lifecycleState, .idle)
        XCTAssertEqual(engine.connectionPhase, .idle)
        let totalTransportCalls = await transport.totalCalls()
        XCTAssertEqual(totalTransportCalls, 0)
    }

    func testTerminalSessionEngineLocalTransportAvoidsSSH() async throws {
        let context = ModelContext(try makeContainer())
        let transport = RecordingSSHTransport()
        let server = ServerProfile(name: "Local", hostname: "localhost", username: "local")
        server.connectionTransport = .local
        let engine = TerminalSessionEngine(
            server: server,
            isDemoModeEnabled: { false },
            transport: transport.adapter
        )

        engine.start(using: context)
        XCTAssertTrue(engine.isConnected)
        XCTAssertEqual(engine.connectionPhase, .connected)
        XCTAssertEqual(engine.establishedSessionKind, .local)
        engine.send(ArraySlice(Array("env\r".utf8)))
        let answered = await waitFor { engine.terminalController.transcriptText().contains("TERM=xterm-256color") }
        XCTAssertTrue(answered, "the local shell did not run the command")
        engine.disconnect()

        XCTAssertEqual(engine.lifecycleState, .idle)
        XCTAssertEqual(engine.connectionPhase, .idle)
        let totalTransportCalls = await transport.totalCalls()
        XCTAssertEqual(totalTransportCalls, 0)
    }

    func testManualReconnectShowsWaitingStateWhenPreviousSessionStaysOpen() async throws {
        let context = ModelContext(try makeContainer())
        let server = ServerProfile(name: "Local", hostname: "localhost", username: "local")
        server.connectionTransport = .local
        let engine = TerminalSessionEngine(
            server: server,
            isDemoModeEnabled: { false },
            transport: .live
        )

        engine.start(using: context)
        let reachedConnected = await waitFor { engine.connectionPhase == .connected }
        XCTAssertTrue(reachedConnected)

        engine.requestReconnect(using: context)

        let showedWaitingState = await waitFor(timeout: 3.5) {
            engine.showReconnectPrompt
                && engine.statusText == "Reconnect is still waiting for the previous session to close."
        }
        XCTAssertTrue(showedWaitingState)
        XCTAssertEqual(engine.connectionPhase, .connected)
        XCTAssertEqual(
            engine.connectionReport.lastStatus,
            "Reconnect is still waiting for the previous session to close."
        )

        engine.disconnect()
    }

    func testManualReconnectRetriesAfterPreviousSessionFinallyCloses() async throws {
        let context = ModelContext(try makeContainer())
        let server = ServerProfile(name: "Local", hostname: "localhost", username: "local")
        server.connectionTransport = .local
        let factory = ManualLocalSessionFactory()
        let engine = TerminalSessionEngine(
            server: server,
            isDemoModeEnabled: { false },
            transport: .live,
            localSessionFactory: factory.makeSession(username:)
        )

        engine.start(using: context)
        let reachedConnected = await waitFor { engine.connectionPhase == ConnectionPhase.connected }
        XCTAssertTrue(reachedConnected)
        let initialCreatedCount = factory.createdCount()
        XCTAssertEqual(initialCreatedCount, 1)

        engine.requestReconnect(using: context)

        let showedWaitingState = await waitFor(timeout: 3.5) {
            engine.showReconnectPrompt
                && engine.statusText == "Reconnect is still waiting for the previous session to close."
        }
        XCTAssertTrue(showedWaitingState)

        let maybeFirstSession = factory.session(at: 0)
        let firstSession = try XCTUnwrap(maybeFirstSession)
        await firstSession.finish()

        let reconnected = await waitFor {
            engine.connectionPhase == ConnectionPhase.connected
                && !engine.showReconnectPrompt
                && engine.connectionReport.lastStatus == "Connected locally"
        }
        XCTAssertTrue(reconnected)
        let finalCreatedCount = factory.createdCount()
        XCTAssertEqual(finalCreatedCount, 2)

        engine.disconnect()
    }

    func testAutoResumeReconnectRetriesAfterPreviousSessionFinallyCloses() async throws {
        let context = ModelContext(try makeContainer())
        let server = ServerProfile(name: "Local", hostname: "localhost", username: "local")
        server.connectionTransport = .local
        let factory = ManualLocalSessionFactory()
        let engine = TerminalSessionEngine(
            server: server,
            isDemoModeEnabled: { false },
            transport: .live,
            localSessionFactory: factory.makeSession(username:)
        )

        engine.start(using: context)
        let reachedConnected = await waitFor { engine.connectionPhase == ConnectionPhase.connected }
        XCTAssertTrue(reachedConnected)
        XCTAssertEqual(factory.createdCount(), 1)
        let greetingArrived = await waitFor(timeout: 1.0) {
            engine.terminalController.transcriptText().contains("Termex local terminal")
        }
        XCTAssertTrue(greetingArrived)

        engine.applicationDidEnterBackground()
        engine.applicationDidBecomeActive(using: context)

        let firstSession = try XCTUnwrap(factory.session(at: 0))
        await firstSession.finish()

        let recovered = await waitFor(timeout: 3.5) {
            engine.connectionPhase == ConnectionPhase.connected
                && !engine.showReconnectPrompt
                && engine.connectionReport.lastStatus == "Connected locally"
                && factory.createdCount() == 2
        }
        XCTAssertTrue(recovered)
        XCTAssertEqual(factory.createdCount(), 2)

        engine.disconnect()
    }

    func testAutoResumeReconnectClearsWhenPreviousSessionResumesOutput() async throws {
        let context = ModelContext(try makeContainer())
        let server = ServerProfile(name: "Local", hostname: "localhost", username: "local")
        server.connectionTransport = .local
        let factory = ManualLocalSessionFactory()
        let engine = TerminalSessionEngine(
            server: server,
            isDemoModeEnabled: { false },
            transport: .live,
            localSessionFactory: factory.makeSession(username:)
        )

        engine.start(using: context)
        let reachedConnected = await waitFor { engine.connectionPhase == ConnectionPhase.connected }
        XCTAssertTrue(reachedConnected)
        XCTAssertEqual(factory.createdCount(), 1)
        let greetingArrived = await waitFor(timeout: 1.0) {
            engine.terminalController.transcriptText().contains("Termex local terminal")
        }
        XCTAssertTrue(greetingArrived)

        engine.applicationDidEnterBackground()
        engine.applicationDidBecomeActive(using: context)

        let firstSession = try XCTUnwrap(factory.session(at: 0))
        await firstSession.emit("still here\r\n")

        let stayedOnOriginalSession = await waitFor(timeout: 1.0) {
            engine.connectionPhase == ConnectionPhase.connected
                && !engine.showReconnectPrompt
                && factory.createdCount() == 1
                && engine.terminalController.transcriptText().contains("still here")
        }
        XCTAssertTrue(stayedOnOriginalSession)

        await firstSession.finish()

        let endedWithoutReconnect = await waitFor(timeout: 2.0) {
            !engine.isConnected
                && engine.showReconnectPrompt
                && engine.statusText == "Session ended."
        }
        XCTAssertTrue(endedWithoutReconnect)
        let reconnected = await waitFor(timeout: 0.5) { factory.createdCount() > 1 }
        XCTAssertFalse(reconnected)

        engine.disconnect()
    }

    func testAutoResumeRestoresConfiguredForwardAndPreviewOnItsPort() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let passwordID = "forward-recovery-password"
        let server = ServerProfile(
            name: "Forward Recovery",
            hostname: "example.com",
            username: "deploy",
            passwordKeychainID: passwordID
        )
        server.portForwards = [
            PortForwardConfig(
                type: .local,
                bindAddress: "127.0.0.1",
                bindPort: 8080,
                targetAddress: "127.0.0.1",
                targetPort: 3000
            )
        ]
        context.insert(server)
        try context.save()

        let secureStore = MemorySecureStore()
        secureStore.seed(id: passwordID, data: Data("secret".utf8))
        let factory = ManualLocalSessionFactory()
        let transport = ForwardRecoverySSHTransport()
        let registry = TerminalTransportRegistry(
            sshDriver: AnyTerminalTransportDriver(
                ManualSSHTransportDriver(factory: factory)
            )
        )
        let engine = TerminalSessionEngine(
            server: server,
            isDemoModeEnabled: { false },
            transport: transport.adapter,
            transportRegistry: registry,
            secureStore: secureStore.adapter
        )
        engine.isNetworkAvailable = { true }

        engine.start(using: context)
        let reachedConnected = await waitFor { engine.connectionPhase == .connected }
        XCTAssertTrue(reachedConnected)

        let initialForwardRestored = await waitFor(timeout: 1.0) {
            engine.activeForwards.count == 1
                && engine.activeForwards.first?.forward.bindPort == 8080
                && engine.activeForwards.first?.status == .active
        }
        XCTAssertTrue(initialForwardRestored)

        let previewForward = SSHForward(
            kind: .local,
            bindAddress: "127.0.0.1",
            bindPort: 0,
            targetHost: "127.0.0.1",
            targetPort: 3000
        )
        let startedPreview = await engine.startForward(previewForward, source: .preview)
        XCTAssertNotNil(startedPreview)
        XCTAssertEqual(engine.activeForwards.count, 2)

        engine.applicationDidEnterBackground()
        engine.applicationDidBecomeActive(using: context)

        let firstSession = try XCTUnwrap(factory.session(at: 0))
        await firstSession.finish()

        // Both rows stay in the list during the drop, so wait for the second connection first.
        let recovered = await waitFor(timeout: 3.5) {
            factory.createdCount() == 2
                && engine.connectionPhase == .connected
                && engine.activeForwards.count == 2
                && engine.activeForwards.contains(where: {
                    $0.source == .config
                        && $0.forward.bindPort == 8080
                        && $0.status == .active
                })
                && engine.activeForwards.contains(where: {
                    $0.source == .preview
                        && $0.forward.bindPort == 49152
                        && $0.status == .active
                })
                && engine.forwardError == nil
        }
        XCTAssertTrue(recovered)
        XCTAssertEqual(factory.createdCount(), 2)
        let startedPorts = await transport.startedBindPorts()
        XCTAssertEqual(startedPorts, [8080, 0, 8080, 49152])

        let previewRow = try XCTUnwrap(engine.activeForwards.first(where: { $0.source == .preview }))
        XCTAssertEqual(ForwardWebPreviewPlanner.previewURL(for: previewRow)?.absoluteString, "http://127.0.0.1:49152/")

        engine.disconnect()
    }

    func testTerminalSessionEngineUsesTrustProgressEventsForAwaitingTrust() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let passwordID = "trust-progress-password"
        let server = ServerProfile(
            name: "Trust Progress",
            hostname: "example.com",
            username: "deploy",
            passwordKeychainID: passwordID
        )
        context.insert(server)
        try context.save()

        let secureStore = MemorySecureStore()
        secureStore.seed(id: passwordID, data: Data("secret".utf8))
        let trustProgress = ManualTrustProgress()
        let transport = TrustProgressSSHTransport()
        let engine = TerminalSessionEngine(
            server: server,
            isDemoModeEnabled: { false },
            transport: transport.adapter,
            secureStore: secureStore.adapter,
            trustProgress: trustProgress.adapter
        )

        engine.start(using: context)
        let reachedAuthenticating = await waitFor { engine.connectionPhase == .authenticating }
        XCTAssertTrue(reachedAuthenticating)

        trustProgress.publish(
            activePrompt: KnownHostTrustRequest(
                hostname: "other.example.com",
                port: 22,
                fingerprint: "SHA256:other",
                keyType: "ssh-ed25519"
            )
        )
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(engine.connectionPhase, .authenticating, "another server's question is not this one's")

        trustProgress.publish(
            activePrompt: KnownHostTrustRequest(
                hostname: "example.com",
                port: 22,
                fingerprint: "SHA256:test",
                keyType: "ssh-ed25519"
            )
        )
        let reachedAwaitingTrust = await waitFor { engine.connectionPhase == .awaitingTrust }
        XCTAssertTrue(reachedAwaitingTrust)
        XCTAssertEqual(engine.connectionReport.lastStatus, ConnectionPhase.awaitingTrust.statusText)

        trustProgress.publish(activePrompt: nil)
        let returnedToAuthenticating = await waitFor { engine.connectionPhase == .authenticating }
        XCTAssertTrue(returnedToAuthenticating)
        XCTAssertEqual(engine.connectionReport.lastStatus, ConnectionPhase.authenticating.statusText)

        engine.disconnect()
    }

    func testInactiveForwardMessageUsesForwardShape() {
        XCTAssertEqual(
            inactiveForwardMessage(
                for: SSHForward(
                    kind: .local,
                    bindAddress: "127.0.0.1",
                    bindPort: 8080,
                    targetHost: "127.0.0.1",
                    targetPort: 3000
                )
            ),
            "Forward became inactive: L 127.0.0.1:8080 -> 127.0.0.1:3000"
        )
        XCTAssertEqual(
            inactiveForwardMessage(
                for: SSHForward(kind: .dynamic, bindAddress: "127.0.0.1", bindPort: 1080)
            ),
            "Forward became inactive: D 127.0.0.1:1080"
        )
    }

    func testForwardRecoveryClearsBannerOnlyWhenNoOtherInactiveForwardsRemain() {
        var inactive = ForwardSession(
            handle: SSHForwardHandle(id: UUID()),
            forward: SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetHost: "127.0.0.1", targetPort: 3000),
            source: .manual
        )
        inactive.status = .inactive
        inactive.lastError = "Forward is no longer active."
        let active = ForwardSession(
            handle: SSHForwardHandle(id: UUID()),
            forward: SSHForward(kind: .dynamic, bindAddress: "127.0.0.1", bindPort: 1080),
            source: .manual
        )

        XCTAssertTrue(
            shouldClearForwardErrorAfterRecovery(
                activeForwards: [active],
                recoveredIndex: 0
            )
        )
        XCTAssertFalse(
            shouldClearForwardErrorAfterRecovery(
                activeForwards: [active, inactive],
                recoveredIndex: 0
            )
        )
    }

    func testInactiveAndErrorForwardsOfferDismiss() {
        let inactive = ForwardSession(
            handle: SSHForwardHandle(id: UUID()),
            forward: SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetHost: "127.0.0.1", targetPort: 3000),
            source: .manual,
            status: .inactive,
            lastError: "Bind port 0 cannot be restored reliably after reconnect."
        )
        let failed = ForwardSession(
            handle: SSHForwardHandle(id: UUID()),
            forward: SSHForward(kind: .dynamic, bindAddress: "127.0.0.1", bindPort: 1080),
            source: .config,
            status: .error,
            lastError: "Permission denied."
        )

        XCTAssertFalse(inactive.requiresRemoteStop)
        XCTAssertFalse(failed.requiresRemoteStop)
        XCTAssertEqual(inactive.actionTitle, "Dismiss")
        XCTAssertEqual(failed.actionTitle, "Dismiss")
    }

    func testInactiveForwardDoesNotExposePreviewURL() {
        let inactive = ForwardSession(
            handle: SSHForwardHandle(id: UUID(), boundAddress: "127.0.0.1", boundPort: 8080),
            forward: SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetHost: "127.0.0.1", targetPort: 3000),
            source: .preview,
            status: .inactive,
            lastError: "Bind port 0 cannot be restored reliably after reconnect."
        )

        XCTAssertNil(ForwardWebPreviewPlanner.previewURL(for: inactive))
        XCTAssertEqual(inactive.lastError, "Bind port 0 cannot be restored reliably after reconnect.")
    }

    func testRetriedForwardFailureMessagePrefersCurrentBanner() {
        let session = ForwardSession(
            handle: SSHForwardHandle(id: UUID()),
            forward: SSHForward(kind: .dynamic, bindAddress: "127.0.0.1", bindPort: 1080),
            source: .manual,
            status: .inactive,
            lastError: "Old reason."
        )

        XCTAssertEqual(
            retriedForwardFailureMessage(
                session: session,
                forwardError: "No active connection."
            ),
            "No active connection."
        )
        XCTAssertEqual(
            retriedForwardFailureMessage(
                session: session,
                forwardError: "   "
            ),
            "Old reason."
        )
    }

    func testRetryForwardKeepsRemainingInactiveBanner() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let passwordID = "retry-forward-banner-password"
        let server = ServerProfile(
            name: "Retry Forward Banner",
            hostname: "example.com",
            username: "deploy",
            passwordKeychainID: passwordID
        )
        context.insert(server)
        try context.save()

        let secureStore = MemorySecureStore()
        secureStore.seed(id: passwordID, data: Data("secret".utf8))
        let factory = ManualLocalSessionFactory()
        let transport = ForwardRecoverySSHTransport()
        let registry = TerminalTransportRegistry(
            sshDriver: AnyTerminalTransportDriver(
                ManualSSHTransportDriver(factory: factory)
            )
        )
        let engine = TerminalSessionEngine(
            server: server,
            isDemoModeEnabled: { false },
            transport: transport.adapter,
            transportRegistry: registry,
            secureStore: secureStore.adapter
        )

        engine.start(using: context)
        let reachedConnected = await waitFor { engine.connectionPhase == .connected }
        XCTAssertTrue(reachedConnected)

        let firstForward = SSHForward(
            kind: .local,
            bindAddress: "127.0.0.1",
            bindPort: 8080,
            targetHost: "127.0.0.1",
            targetPort: 3000
        )
        let secondForward = SSHForward(
            kind: .local,
            bindAddress: "127.0.0.1",
            bindPort: 9090,
            targetHost: "127.0.0.1",
            targetPort: 4000
        )
        _ = await engine.startForward(firstForward, source: .manual)
        _ = await engine.startForward(secondForward, source: .manual)
        XCTAssertEqual(engine.activeForwards.count, 2)

        await transport.setActiveBindPorts([])
        await engine.updateForwardStatus()

        let inactiveBanner = inactiveForwardMessage(for: secondForward)
        let remainingBanner = inactiveForwardMessage(for: firstForward)
        XCTAssertEqual(engine.forwardError, inactiveBanner)

        let retriedSession = try XCTUnwrap(
            engine.activeForwards.first(where: { $0.forward.bindPort == 9090 })
        )
        let restarted = await engine.retryForward(retriedSession)

        XCTAssertNotNil(restarted)
        XCTAssertEqual(engine.activeForwards.count, 2)
        XCTAssertTrue(
            engine.activeForwards.contains(where: {
                $0.forward.bindPort == 8080 && $0.status == .inactive
            })
        )
        XCTAssertTrue(
            engine.activeForwards.contains(where: {
                $0.forward.bindPort == 9090 && $0.status == .active
            })
        )
        XCTAssertEqual(engine.forwardError, remainingBanner)

        engine.disconnect()
    }

    func testDismissInactiveForwardRefreshesBannerToRemainingIssueThenClears() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let passwordID = "dismiss-forward-banner-password"
        let server = ServerProfile(
            name: "Dismiss Forward Banner",
            hostname: "example.com",
            username: "deploy",
            passwordKeychainID: passwordID
        )
        context.insert(server)
        try context.save()

        let secureStore = MemorySecureStore()
        secureStore.seed(id: passwordID, data: Data("secret".utf8))
        let factory = ManualLocalSessionFactory()
        let transport = ForwardRecoverySSHTransport()
        let registry = TerminalTransportRegistry(
            sshDriver: AnyTerminalTransportDriver(
                ManualSSHTransportDriver(factory: factory)
            )
        )
        let engine = TerminalSessionEngine(
            server: server,
            isDemoModeEnabled: { false },
            transport: transport.adapter,
            transportRegistry: registry,
            secureStore: secureStore.adapter
        )

        engine.start(using: context)
        let reachedConnected = await waitFor { engine.connectionPhase == .connected }
        XCTAssertTrue(reachedConnected)

        let firstForward = SSHForward(
            kind: .local,
            bindAddress: "127.0.0.1",
            bindPort: 8080,
            targetHost: "127.0.0.1",
            targetPort: 3000
        )
        let secondForward = SSHForward(
            kind: .local,
            bindAddress: "127.0.0.1",
            bindPort: 9090,
            targetHost: "127.0.0.1",
            targetPort: 4000
        )
        _ = await engine.startForward(firstForward, source: .manual)
        _ = await engine.startForward(secondForward, source: .manual)

        await transport.setActiveBindPorts([])
        await engine.updateForwardStatus()
        XCTAssertEqual(engine.forwardError, inactiveForwardMessage(for: secondForward))

        let secondSession = try XCTUnwrap(
            engine.activeForwards.first(where: { $0.forward.bindPort == 9090 })
        )
        let firstSession = try XCTUnwrap(
            engine.activeForwards.first(where: { $0.forward.bindPort == 8080 })
        )
        let stoppedBefore = await transport.stoppedHandleIDs()
        XCTAssertEqual(stoppedBefore, [])
        await engine.stopForward(secondSession)

        // An inactive row can still hold its listener, so dismissing it has to stop that one.
        let stoppedFirst = await transport.stoppedHandleIDs()
        XCTAssertEqual(stoppedFirst, [secondSession.handle.id])
        XCTAssertEqual(engine.activeForwards.map(\.id), [firstSession.id])
        XCTAssertEqual(engine.forwardError, inactiveForwardMessage(for: firstForward))

        await engine.stopForward(firstSession)

        let stoppedBoth = await transport.stoppedHandleIDs()
        XCTAssertEqual(stoppedBoth, [secondSession.handle.id, firstSession.handle.id])
        XCTAssertTrue(engine.activeForwards.isEmpty)
        XCTAssertNil(engine.forwardError)

        engine.disconnect()
    }

    func testFailedRetryOnInactiveForwardStopsFutureAutoRecovery() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let passwordID = "retry-failed-forward-password"
        let server = ServerProfile(
            name: "Retry Failed Forward",
            hostname: "example.com",
            username: "deploy",
            passwordKeychainID: passwordID
        )
        context.insert(server)
        try context.save()

        let secureStore = MemorySecureStore()
        secureStore.seed(id: passwordID, data: Data("secret".utf8))
        let factory = ManualLocalSessionFactory()
        let transport = ForwardRecoverySSHTransport()
        let registry = TerminalTransportRegistry(
            sshDriver: AnyTerminalTransportDriver(
                ManualSSHTransportDriver(factory: factory)
            )
        )
        let engine = TerminalSessionEngine(
            server: server,
            isDemoModeEnabled: { false },
            transport: transport.adapter,
            transportRegistry: registry,
            secureStore: secureStore.adapter
        )

        engine.start(using: context)
        let reachedConnected = await waitFor { engine.connectionPhase == .connected }
        XCTAssertTrue(reachedConnected)

        let forward = SSHForward(
            kind: .local,
            bindAddress: "127.0.0.1",
            bindPort: 8080,
            targetHost: "127.0.0.1",
            targetPort: 3000
        )
        _ = await engine.startForward(forward, source: .manual)
        XCTAssertEqual(engine.activeForwards.count, 1)

        await transport.setActiveBindPorts([])
        await engine.updateForwardStatus()
        XCTAssertEqual(engine.forwardError, inactiveForwardMessage(for: forward))

        await transport.setFailStartBindPorts([8080])
        let deadSession = try XCTUnwrap(engine.activeForwards.first)
        let restarted = await engine.retryForward(deadSession)

        XCTAssertNil(restarted)
        let failedRetry = try XCTUnwrap(engine.activeForwards.first)
        XCTAssertEqual(failedRetry.status, .error)
        XCTAssertFalse(failedRetry.shouldAttemptRecovery)
        XCTAssertEqual(
            recoveredNonConfigForwards(from: engine.activeForwards).count,
            0
        )
        XCTAssertNotNil(engine.forwardError)

        engine.disconnect()
    }

    func testRecoveredNonConfigForwardsIncludePreviewAndManualOnlyWhenRecoverable() {
        let manual = ForwardSession(
            handle: SSHForwardHandle(id: UUID()),
            forward: SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetHost: "127.0.0.1", targetPort: 3000),
            source: .manual
        )
        let preview = ForwardSession(
            handle: SSHForwardHandle(id: UUID()),
            forward: SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 0, targetHost: "127.0.0.1", targetPort: 3000),
            source: .preview
        )
        let config = ForwardSession(
            handle: SSHForwardHandle(id: UUID()),
            forward: SSHForward(kind: .dynamic, bindAddress: "127.0.0.1", bindPort: 1080),
            source: .config
        )
        let failedPreview = ForwardSession(
            handle: SSHForwardHandle(id: UUID()),
            forward: SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 0, targetHost: "127.0.0.1", targetPort: 3000),
            source: .preview,
            status: .inactive,
            lastError: "Bind port 0 cannot be restored reliably after reconnect.",
            shouldAttemptRecovery: false
        )

        let recovered = recoveredNonConfigForwards(from: [manual, preview, config, failedPreview])

        XCTAssertEqual(recovered.map(\.id), [manual.id, preview.id])
    }

    func testPersistentTmuxDoesNotAutoReconnectAfterAttachFailure() {
        XCTAssertFalse(
            shouldAutoReconnectPersistentTmux(
                appInBackground: false,
                usePersistentTmux: true,
                pendingTmuxFailure: TmuxAttachResult.attachFailed
            )
        )
        XCTAssertTrue(
            shouldAutoReconnectPersistentTmux(
                appInBackground: false,
                usePersistentTmux: true,
                pendingTmuxFailure: nil
            )
        )
    }

    func testFirstConnectPhaseUsesDeterministicStatusCopy() {
        XCTAssertEqual(ConnectionPhase.resolvingConfig.statusText, "Resolving connection")
        XCTAssertEqual(ConnectionPhase.awaitingTrust.statusText, "Waiting for host trust")
        XCTAssertEqual(ConnectionPhase.authenticating.statusText, "Authenticating")
        XCTAssertEqual(ConnectionPhase.openingShell.statusText, "Opening shell")
        XCTAssertEqual(ConnectionPhase.failed.statusText, nil)
    }

    func testForwardsOfTheServerWinOverTheSSHConfigAndRemovedOnesStayAway() throws {
        let suite = "forward-merge-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = ServerProfile(name: "Merge", hostname: "example.com", username: "deploy")
        func config(ports: [Int]) -> ResolvedHostConfig {
            ResolvedHostConfig(
                hostAlias: "example.com",
                hostName: "example.com",
                localForwards: ports.map {
                    SSHForwardSpec(kind: .local, bindAddress: "127.0.0.1", bindPort: $0, targetHost: "db1", targetPort: 5432)
                }
            )
        }
        func forwards(_ config: ResolvedHostConfig?) -> [String] {
            ForwardingCoordinator.configuredForwards(
                config: config, server: ServerSnapshot(server: server), defaults: defaults
            ).forwards.map { "\($0.bindPort) \($0.targetHost ?? "")" }
        }

        XCTAssertEqual(forwards(config(ports: [5432, 6432])), ["5432 db1", "6432 db1"], "an empty list takes the config's")

        server.portForwards = [
            PortForwardConfig(type: .local, bindPort: 5432, targetAddress: "db2", targetPort: 5432),
            PortForwardConfig(type: .remote, bindPort: 6432, targetAddress: "db2", targetPort: 5432),
        ]
        XCTAssertEqual(forwards(config(ports: [5432, 6432])), ["5432 db2", "6432 db2", "6432 db1"])

        server.portForwards = []
        XCTAssertEqual(forwards(nil), [], "a config that cannot be read changes nothing")
        XCTAssertEqual(forwards(config(ports: [5432, 6432])), ["6432 db1"], "a removed forward came back")
        XCTAssertEqual(forwards(config(ports: [6432])), ["6432 db1"])
        XCTAssertEqual(forwards(config(ports: [5432, 6432])), ["5432 db1", "6432 db1"], "new in the config again")

        ForwardingCoordinator.noteForwardsTakenOver(
            [PortForwardConfig(type: .local, bindPort: 6432)], serverID: server.id, defaults: defaults
        )
        XCTAssertEqual(forwards(config(ports: [5432, 6432])), ["5432 db1"])
    }

    func testForwardRemovedInTheFirstRunSetupStaysAwayAfterTheSave() throws {
        let suite = "forward-setup-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let context = ModelContext(try makeContainer())
        let store = ArchiveImportMemoryStore()
        func entry(_ alias: String, ports: [Int]) -> ResolvedHostConfig {
            ResolvedHostConfig(
                hostAlias: alias,
                hostName: "example.com",
                localForwards: ports.map {
                    SSHForwardSpec(kind: .local, bindAddress: "127.0.0.1", bindPort: $0, targetHost: "db1", targetPort: 5432)
                }
            )
        }
        /// The draft that the setup makes once an entry was applied and its rows were edited.
        func draft(_ entry: ResolvedHostConfig, keeping forwards: [PortForwardConfig]) throws -> OnboardingServerDraft {
            try XCTUnwrap(ServerProfileDraftBuilder(
                name: entry.hostAlias, hostname: entry.hostName, port: "22", username: "deploy", password: "",
                authMode: .auto, selectedKeyIDs: ["key"], selectedCertificateIDs: [], identitiesOnly: false,
                portForwards: forwards, jumpHost: .direct,
                configForwards: SSHConfigImportSupport.portForwards(from: entry)
            ).makeDraft())
        }
        func started(_ entry: ResolvedHostConfig, on id: UUID) throws -> [String] {
            let server = try XCTUnwrap(context.fetch(FetchDescriptor<ServerProfile>()).first { $0.id == id })
            return ForwardingCoordinator.configuredForwards(
                config: entry, server: ServerSnapshot(server: server), defaults: defaults
            ).forwards.map { "\($0.bindPort) \($0.targetHost ?? "")" }
        }
        let first = entry("first", ports: [5432, 6432])
        var offered = SSHConfigImportSupport.portForwards(from: first)
        offered[0].targetAddress = "db2"
        let own = PortForwardConfig(type: .local, bindPort: 7432, targetAddress: "db3", targetPort: 5432)

        // One changed, one removed and one new. A failed save notes nothing; the same draft can be saved again.
        let edited = try draft(first, keeping: [offered[0], own])
        XCTAssertThrowsError(
            try OnboardingCompletionPolicy.save(edited, context: context, secureStore: store.adapter, defaults: defaults) { _ in
                throw CocoaError(.fileWriteOutOfSpace)
            }
        )
        XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
        let id = try OnboardingCompletionPolicy.save(
            edited, context: context, secureStore: store.adapter, defaults: defaults
        )
        XCTAssertEqual(try started(first, on: id), ["5432 db2", "7432 db3"])
        XCTAssertEqual(try started(entry("first", ports: [5432, 6432, 8432]), on: id), ["5432 db2", "7432 db3", "8432 db1"])

        // Only the entry that was applied last counts, and only for the server that was saved from it.
        let second = entry("second", ports: [6432])
        let other = try OnboardingCompletionPolicy.save(
            draft(second, keeping: []), context: context, secureStore: store.adapter, defaults: defaults
        )
        XCTAssertEqual(try started(second, on: other), [])
        XCTAssertEqual(try started(first, on: other), ["5432 db1"])
    }

    func testOnlyAddressesOfTheLocalNetworkAskForItsPermission() {
        for host in ["192.168.1.4", "10.0.0.1", "nas.local", "fd00::1", "fc00::1", "FE80::1%en0", "[fd12::1]", "::1"] {
            XCTAssertTrue(LocalNetworkPermissionTrigger.requiresLocalNetworkPermission(for: host), host)
        }
        for host in ["fd.example.com", "fcserver", "fdroid.example.org", "2001:db8::1", "192.0.2.10", "example.com"] {
            XCTAssertFalse(LocalNetworkPermissionTrigger.requiresLocalNetworkPermission(for: host), host)
        }
    }

    func testForwardRestoreSummaryIncludesPrimaryIssueForRecovery() {
        let summary = ForwardRestoreSummary(
            successfulCount: 0,
            skippedCount: 1,
            failedCount: 0,
            totalCount: 1,
            isRecovery: true,
            primaryIssue: "Skipped L 127.0.0.1:0 -> 127.0.0.1:3000: Bind port 0 cannot be restored reliably after reconnect."
        )

        XCTAssertEqual(
            summary.userMessage,
            "Forward recovery restored 0 of 1; skipped 1, failed 0. First issue: Skipped L 127.0.0.1:0 -> 127.0.0.1:3000: Bind port 0 cannot be restored reliably after reconnect."
        )
    }

    func testForwardRestoreSummaryOmitsPrimaryIssueWhenNoneExists() {
        let summary = ForwardRestoreSummary(
            successfulCount: 1,
            skippedCount: 0,
            failedCount: 1,
            totalCount: 2,
            isRecovery: false,
            primaryIssue: nil
        )

        XCTAssertEqual(
            summary.userMessage,
            "Started 1 of 2 port forwards; skipped 0, failed 1."
        )
    }

    func testSSHConnectionTimeoutDefaultsFavorInteractiveTrustFlow() {
        XCTAssertEqual(SSHConnectionTimeouts.default.transportConnect, 15)
        XCTAssertEqual(SSHConnectionTimeouts.default.interactiveHandshake, 60)
        XCTAssertEqual(SSHConnectionTimeouts.default.shellChannelOpen, 15)
    }

    func testTmuxAttachWindowSuppressesDeviceAttributeRepliesOnlyTemporarily() {
        let response = ArraySlice(Array("\u{1b}[?65;4;1;2;6;21;22;17;28c".utf8))

        XCTAssertFalse(
            shouldForwardTerminalGeneratedInput(
                now: Date(timeIntervalSince1970: 10),
                suppressTerminalDeviceAttributesUntil: Date(timeIntervalSince1970: 20),
                data: response
            )
        )
        XCTAssertTrue(
            shouldForwardTerminalGeneratedInput(
                now: Date(timeIntervalSince1970: 30),
                suppressTerminalDeviceAttributesUntil: Date(timeIntervalSince1970: 20),
                data: response
            )
        )
        XCTAssertTrue(
            shouldForwardTerminalGeneratedInput(
                now: Date(timeIntervalSince1970: 10),
                suppressTerminalDeviceAttributesUntil: Date(timeIntervalSince1970: 20),
                data: ArraySlice(Array("ls -la".utf8))
            )
        )
    }

    /// The archive is written by hand, because an export never holds two keys for one endpoint.
    func testArchiveImportKeepsTheOlderOfTwoKeysForOneEndpoint() throws {
        let olderID = UUID()
        let newerID = UUID()
        let archiveURL = try ArchiveImportFixture.writeArchive(knownHosts: [
            ArchiveImportFixture.knownHost(
                id: newerID, hostname: "example.com", fingerprint: "SHA256:newer",
                createdAt: Date(timeIntervalSince1970: 2_000)
            ),
            ArchiveImportFixture.knownHost(
                id: olderID, hostname: "example.com", fingerprint: "SHA256:older",
                createdAt: Date(timeIntervalSince1970: 1_000)
            )
        ])
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        let targetContext = ModelContext(try makeContainer())

        let summary = try TermexArchiveTransfer.importArchive(
            from: archiveURL,
            password: ArchiveImportFixture.password,
            into: targetContext, secureStore: ArchiveImportMemoryStore().adapter,
            options: TermexArchiveImportOptions(configLookup: { _ in nil })
        )

        let knownHosts = try targetContext.fetch(FetchDescriptor<KnownHostRecord>())
        XCTAssertEqual(knownHosts.map(\.id), [olderID])
        XCTAssertEqual(knownHosts.map(\.keyFingerprint), ["SHA256:older"])
        XCTAssertEqual(summary.insertedKnownHosts, 1)
        XCTAssertEqual(summary.plan.conflicts.map(\.id), [newerID])
        XCTAssertEqual(
            summary.plan.conflicts.map(\.action),
            [.conflict(.hostKeyChanged(trustedFingerprint: "SHA256:older", incomingFingerprint: "SHA256:newer"))]
        )
    }

    func testArchiveExportHoldsTheOlderOfTwoKeysForOneEndpoint() throws {
        let context = ModelContext(try makeContainer())
        context.insert(KnownHostRecord(
            hostname: "example.com", port: 22, keyFingerprint: "SHA256:newer", keyType: "ssh-ed25519",
            createdAt: Date(timeIntervalSince1970: 2_000)
        ))
        context.insert(KnownHostRecord(
            hostname: "Example.com", port: 22, keyFingerprint: "SHA256:older", keyType: "ssh-ed25519",
            createdAt: Date(timeIntervalSince1970: 1_000)
        ))
        try context.save()

        let archiveURL = try TermexArchiveTransfer.exportArchive(
            from: context, password: "archive-secret", secureStore: ArchiveImportMemoryStore().adapter,
            in: try makeFixtureDirectory()
        )

        let export = try ArchiveImportFixture.readExport(from: archiveURL, password: "archive-secret")
        let knownHosts = try XCTUnwrap(export.payload["knownHosts"] as? [[String: Any]])
        XCTAssertEqual(knownHosts.map { $0["keyFingerprint"] as? String }, ["SHA256:older"])
    }

    func testArchiveImportSkipsConflictingKnownHostFingerprint() throws {
        let sourceContainer = try makeContainer()
        let sourceContext = ModelContext(sourceContainer)
        sourceContext.insert(
            KnownHostRecord(
                hostname: "example.com",
                port: 22,
                keyFingerprint: "SHA256:imported",
                keyType: "ssh-ed25519"
            )
        )
        try sourceContext.save()

        let archiveURL = try TermexArchiveTransfer.exportArchive(
            from: sourceContext, password: "archive-secret", secureStore: ArchiveImportMemoryStore().adapter,
            in: try makeFixtureDirectory()
        )
        let targetContainer = try makeContainer()
        let targetContext = ModelContext(targetContainer)
        let localRecord = KnownHostRecord(
            id: UUID(),
            hostname: "example.com",
            port: 22,
            keyFingerprint: "SHA256:local",
            keyType: "ssh-ed25519",
            createdAt: Date(timeIntervalSince1970: 100)
        )
        let duplicateLocalRecord = KnownHostRecord(
            id: UUID(),
            hostname: "example.com",
            port: 22,
            keyFingerprint: "SHA256:local-duplicate",
            keyType: "ssh-ed25519",
            createdAt: Date(timeIntervalSince1970: 200)
        )
        targetContext.insert(localRecord)
        targetContext.insert(duplicateLocalRecord)
        try targetContext.save()

        _ = try TermexArchiveTransfer.importArchive(
            from: archiveURL,
            password: "archive-secret",
            into: targetContext, secureStore: ArchiveImportMemoryStore().adapter,
            options: TermexArchiveImportOptions(configLookup: { _ in nil })
        )

        let knownHosts = try targetContext.fetch(FetchDescriptor<KnownHostRecord>())
        XCTAssertEqual(knownHosts.count, 1)
        XCTAssertEqual(knownHosts[0].id, localRecord.id)
        XCTAssertEqual(knownHosts[0].keyFingerprint, "SHA256:local")
    }

    func testArchiveManifestPolicyRejectsPayloadCountDrift() throws {
        let policy = TermexArchiveManifestPolicy()
        let plaintext = Data("payload".utf8)
        let expectedCounts = TermexArchiveCountsV2(
            servers: 1,
            keys: 0,
            certificates: 0,
            knownHosts: 1,
            workplaces: 0
        )
        let actualCounts = TermexArchiveCountsV2(
            servers: 1,
            keys: 0,
            certificates: 0,
            knownHosts: 2,
            workplaces: 0
        )
        let manifest = policy.makeManifest(
            appVersion: "test",
            createdAt: Date(timeIntervalSince1970: 100),
            counts: expectedCounts,
            plaintext: plaintext
        )

        XCTAssertThrowsError(
            try policy.validate(manifest, plaintext: plaintext, payloadCounts: actualCounts)
        ) { error in
            guard case .invalidArchive = error as? TermexArchiveTransferError else {
                return XCTFail("Wrong error: \(error)")
            }
        }
    }

    func testKnownHostRestorePolicyKeepsLocalConflictAfterDuplicateCleanup() throws {
        let localID = UUID()
        let duplicateID = UUID()
        let localRecord = KnownHostRecord(
            id: localID,
            hostname: "Example.com",
            port: 22,
            keyFingerprint: "SHA256:local",
            keyType: "ssh-ed25519",
            createdAt: Date(timeIntervalSince1970: 100)
        )
        let duplicateRecord = KnownHostRecord(
            id: duplicateID,
            hostname: "example.com",
            port: 22,
            keyFingerprint: "SHA256:duplicate",
            keyType: "ssh-ed25519",
            createdAt: Date(timeIntervalSince1970: 200)
        )
        let imported = ArchivedKnownHost(
            id: UUID(),
            hostname: "example.com",
            port: 22,
            keyFingerprint: "SHA256:imported",
            keyType: "ssh-ed25519",
            createdAt: Date(timeIntervalSince1970: 300)
        )
        let policy = TermexArchiveRestorePolicy()

        let plan = policy.prepareKnownHosts([duplicateRecord, localRecord])
        let decision = policy.resolveKnownHost(imported, state: plan.state)

        XCTAssertEqual(plan.duplicatesToDelete.map(\.id), [duplicateID])
        guard case .skipConflict(let record) = decision else {
            return XCTFail("Expected conflict skip")
        }
        XCTAssertEqual(record.id, localID)
        XCTAssertEqual(record.keyFingerprint, "SHA256:local")
    }

    func testArchiveImportRollsBackSecureWritesOnFailure() throws {
        let serverID = UUID()
        let archiveURL = try ArchiveImportFixture.writeArchive(servers: [
            ArchiveImportFixture.server(
                id: serverID, name: "Test", hostname: "example.com", passwordData: Data("new password".utf8)
            ),
            ArchiveImportFixture.server(
                id: UUID(), name: "Second", hostname: "second.example.com", passwordData: Data("second".utf8)
            )
        ])
        defer { try? FileManager.default.removeItem(at: archiveURL) }

        // This device has the first server already, so the first write replaces a password.
        let targetContext = ModelContext(try makeContainer())
        targetContext.insert(ServerProfile(
            id: serverID, name: "Device", hostname: "example.com", username: "deploy",
            passwordKeychainID: "device-password"
        ))
        try targetContext.save()
        let secureStore = FailingSecureStore(
            storage: ["device-password": Data("old password".utf8)], failingSave: 2
        )

        XCTAssertThrowsError(
            try TermexArchiveTransfer.importArchive(
                from: archiveURL,
                password: ArchiveImportFixture.password,
                into: targetContext,
                secureStore: secureStore.adapter
            )
        ) { XCTAssertTrue($0 is FailingSecureStore.InjectedFailure, "\($0)") }

        XCTAssertEqual(secureStore.firstSave?.id, "device-password")
        XCTAssertEqual(secureStore.firstSave?.data, Data("new password".utf8))
        XCTAssertEqual(secureStore.storage, ["device-password": Data("old password".utf8)])
        XCTAssertFalse(targetContext.hasChanges)
        for context in [targetContext, ModelContext(targetContext.container)] {
            let servers = try context.fetch(FetchDescriptor<ServerProfile>())
            XCTAssertEqual(servers.map(\.name), ["Device"])
            XCTAssertEqual(servers.map(\.passwordKeychainID), ["device-password"])
        }
    }

    func testResumeTargetRoundTripsItsDisposition() {
        let defaults = MemoryDefaults().adapter
        let serverID = UUID()
        let target = ResumeTarget(
            serverIDs: [UUID(), serverID],
            primaryServerID: serverID,
            // Neither value is one that a missing disposition would be filled in with.
            disposition: .tmux(serverID: serverID, workspaceID: UUID(), sessionName: "build"),
            expectsPersistentTmux: true,
            lastUpdatedAt: Date(timeIntervalSince1970: 100)
        )

        SessionResumeStore.save(target, defaults: defaults)

        XCTAssertEqual(SessionResumeStore.load(defaults: defaults), target)
        SessionResumeStore.clear(defaults: defaults)
        XCTAssertNil(SessionResumeStore.load(defaults: defaults))
    }

    func testResumeTargetOfAnEarlierVersionGetsItsDisposition() throws {
        let defaults = MemoryDefaults().adapter
        let serverID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let legacyPayload: [String: Any] = [
            "serverIDs": [serverID.uuidString],
            "primaryServerID": serverID.uuidString,
            "expectsPersistentTmux": true,
            "lastUpdatedAt": 100
        ]
        defaults.setData(try JSONSerialization.data(withJSONObject: legacyPayload), SessionResumeStore.storageKey)

        let loaded = try XCTUnwrap(SessionResumeStore.load(defaults: defaults))

        XCTAssertEqual(loaded.serverIDs, [serverID])
        XCTAssertEqual(loaded.primaryServerID, serverID)
        XCTAssertTrue(loaded.expectsPersistentTmux)
        XCTAssertEqual(loaded.disposition, .tmux(serverID: serverID, workspaceID: nil, sessionName: nil))
    }

    func testArchiveImportRejectsFutureManifestVersion() throws {
        let sourceContainer = try makeContainer()
        let sourceContext = ModelContext(sourceContainer)
        sourceContext.insert(
            ServerProfile(
                name: "Test",
                hostname: "example.com",
                username: "root"
            )
        )
        try sourceContext.save()

        let archiveURL = try TermexArchiveTransfer.exportArchive(
            from: sourceContext, password: "archive-secret", secureStore: ArchiveImportMemoryStore().adapter,
            in: try makeFixtureDirectory()
        )
        let tamperedURL = archiveURL.deletingLastPathComponent()
            .appendingPathComponent("future-\(archiveURL.lastPathComponent)")

        let archiveData = try Data(contentsOf: archiveURL)
        let archiveObject = try JSONSerialization.jsonObject(with: archiveData)
        guard var archiveJSON = archiveObject as? [String: Any],
              var manifest = archiveJSON["manifest"] as? [String: Any]
        else {
            XCTFail("Archive shape changed")
            return
        }
        manifest["archiveVersion"] = 999
        archiveJSON["manifest"] = manifest
        let tamperedData = try JSONSerialization.data(withJSONObject: archiveJSON)
        try tamperedData.write(to: tamperedURL, options: .atomic)

        let targetContainer = try makeContainer()
        let targetContext = ModelContext(targetContainer)

        XCTAssertThrowsError(
            try TermexArchiveTransfer.importArchive(
                from: tamperedURL,
                password: "archive-secret",
                into: targetContext, secureStore: ArchiveImportMemoryStore().adapter,
                options: TermexArchiveImportOptions(configLookup: { _ in nil })
            )
        ) { error in
            guard case .futureArchiveVersion(999) = error as? TermexArchiveTransferError else {
                return XCTFail("Wrong error: \(error)")
            }
        }
    }

    func testArchiveImportRejectsUnsupportedIterationCount() throws {
        let sourceContainer = try makeContainer()
        let sourceContext = ModelContext(sourceContainer)
        sourceContext.insert(
            ServerProfile(
                name: "Test",
                hostname: "example.com",
                username: "root"
            )
        )
        try sourceContext.save()

        let archiveURL = try TermexArchiveTransfer.exportArchive(
            from: sourceContext, password: "archive-secret", secureStore: ArchiveImportMemoryStore().adapter,
            in: try makeFixtureDirectory()
        )
        let tamperedURL = archiveURL.deletingLastPathComponent()
            .appendingPathComponent("iterations-\(archiveURL.lastPathComponent)")
        let archiveData = try Data(contentsOf: archiveURL)
        let archiveObject = try JSONSerialization.jsonObject(with: archiveData)
        guard var archiveJSON = archiveObject as? [String: Any],
              var envelope = archiveJSON["envelope"] as? [String: Any]
        else {
            XCTFail("Archive shape changed")
            return
        }
        envelope["iterations"] = 5_000_000
        archiveJSON["envelope"] = envelope
        let tamperedData = try JSONSerialization.data(withJSONObject: archiveJSON)
        try tamperedData.write(to: tamperedURL, options: .atomic)

        let targetContainer = try makeContainer()
        let targetContext = ModelContext(targetContainer)

        XCTAssertThrowsError(
            try TermexArchiveTransfer.importArchive(
                from: tamperedURL,
                password: "archive-secret",
                into: targetContext, secureStore: ArchiveImportMemoryStore().adapter,
                options: TermexArchiveImportOptions(configLookup: { _ in nil })
            )
        ) { error in
            guard case .unsupportedSecurityParameters = error as? TermexArchiveTransferError else {
                return XCTFail("Wrong error: \(error)")
            }
        }
    }

    func testDiagnosticsArchiveIncludesMirroredLogFile() throws {
        let folder = try makeFixtureDirectory()
        let log = folder.appendingPathComponent("mirror.txt")
        Log.mirror(category: "Session", level: "info", message: "mirror me", serverID: nil, at: log)
        try Log.flushMirroredLogs(at: log)

        let archiveURL = try DiagnosticsArchiveBuilder.buildArchive(
            for: DiagnosticsArchiveRequest(
                scopeName: "app",
                serverID: nil,
                connectionReport: nil,
                transcript: nil
            ),
            in: folder.appendingPathComponent("exports", isDirectory: true),
            inputs: .init(readMirroredLog: { try? Data(contentsOf: log) })
        )
        let mirroredLogURL = archiveURL.appendingPathComponent("app-log.txt")

        XCTAssertTrue(FileManager.default.fileExists(atPath: mirroredLogURL.path))
        let contents = try String(contentsOf: mirroredLogURL, encoding: .utf8)
        XCTAssertTrue(contents.contains("mirror me"))
    }

    func testServerScopedDiagnosticsArchiveFiltersMirroredLogs() throws {
        let folder = try makeFixtureDirectory()
        let log = folder.appendingPathComponent("mirror.txt")
        let keepID = UUID()
        let dropID = UUID()
        Log.mirror(category: "Session", level: "info", message: "keep me", serverID: keepID, at: log)
        Log.mirror(category: "Session", level: "info", message: "drop me", serverID: dropID, at: log)
        try Log.flushMirroredLogs(at: log)

        let archiveURL = try DiagnosticsArchiveBuilder.buildArchive(
            for: DiagnosticsArchiveRequest(
                scopeName: "server",
                serverID: keepID,
                connectionReport: nil,
                transcript: nil
            ),
            in: folder.appendingPathComponent("exports", isDirectory: true),
            inputs: .init(readMirroredLog: { try? Data(contentsOf: log) })
        )
        let mirroredLogURL = archiveURL.appendingPathComponent("app-log.txt")

        XCTAssertTrue(FileManager.default.fileExists(atPath: mirroredLogURL.path))
        let contents = try String(contentsOf: mirroredLogURL, encoding: .utf8)
        XCTAssertTrue(contents.contains("keep me"))
        XCTAssertFalse(contents.contains("drop me"))
    }

    func testDiagnosticsArchiveRedactsSensitiveTranscriptAndMirroredLogs() throws {
        let sensitive = """
        Authorization: Bearer top-secret-token
        Cookie: session=very-secret-cookie; HttpOnly
        X-API-Key: api-key-secret
        password=hunter2
        -----BEGIN OPENSSH PRIVATE KEY-----
        super-secret-key-material
        -----END OPENSSH PRIVATE KEY-----
        """
        let folder = try makeFixtureDirectory()
        let log = folder.appendingPathComponent("mirror.txt")
        Log.mirror(category: "Session", level: "info", message: sensitive, serverID: nil, at: log)
        try Log.flushMirroredLogs(at: log)

        let archiveURL = try DiagnosticsArchiveBuilder.buildArchive(
            for: DiagnosticsArchiveRequest(
                scopeName: "redacted",
                serverID: nil,
                connectionReport: nil,
                transcript: Data(sensitive.utf8)
            ),
            in: folder.appendingPathComponent("exports", isDirectory: true),
            inputs: .init(readMirroredLog: { try? Data(contentsOf: log) })
        )

        let transcript = try String(
            contentsOf: archiveURL.appendingPathComponent("transcript.txt"),
            encoding: .utf8
        )
        let mirroredLog = try String(
            contentsOf: archiveURL.appendingPathComponent("app-log.txt"),
            encoding: .utf8
        )

        XCTAssertFalse(transcript.contains("top-secret-token"))
        XCTAssertFalse(transcript.contains("very-secret-cookie"))
        XCTAssertFalse(transcript.contains("api-key-secret"))
        XCTAssertFalse(transcript.contains("hunter2"))
        XCTAssertFalse(transcript.contains("super-secret-key-material"))
        XCTAssertTrue(transcript.contains("<redacted>"))
        XCTAssertTrue(transcript.contains("<redacted-private-key>"))

        XCTAssertFalse(mirroredLog.contains("top-secret-token"))
        XCTAssertFalse(mirroredLog.contains("very-secret-cookie"))
        XCTAssertFalse(mirroredLog.contains("api-key-secret"))
        XCTAssertFalse(mirroredLog.contains("hunter2"))
        XCTAssertFalse(mirroredLog.contains("super-secret-key-material"))
        XCTAssertTrue(mirroredLog.contains("<redacted>"))
        XCTAssertTrue(mirroredLog.contains("<redacted-private-key>"))
    }

    func testDiagnosticsArchiveRedactsStructuredMessages() throws {
        let serverID = UUID()
        let inputs = DiagnosticsArchiveBuilder.Inputs(
            sessionEvents: [
                SessionEvent(
                    timestamp: Date(), subsystem: "fixture", state: "failed",
                    serverID: serverID, message: "password=letmein"
                )
            ],
            diagnosticsEntries: [
                DiagnosticsLogEntry(
                    id: UUID(), date: Date(), serverID: serverID, category: "SSH",
                    level: "error", message: "Authorization: Bearer abc123"
                ),
                DiagnosticsLogEntry(
                    id: UUID(), date: Date(), serverID: serverID, category: "HTTP",
                    level: "error", message: "X-API-Key: key-123"
                ),
            ]
        )
        let report = ConnectionReport(
            serverName: "Prod",
            effectiveHost: "root@example.com",
            authSummary: "Key",
            proxySummary: "Direct",
            configSummary: "Host prod",
            identitySummary: "id_ed25519",
            keepAliveSummary: "30s",
            lastStatus: "Connected",
            lastError: "Cookie: session=xyz987"
        )

        let archiveURL = try DiagnosticsArchiveBuilder.buildArchive(
            for: DiagnosticsArchiveRequest(
                scopeName: "structured",
                serverID: serverID,
                connectionReport: report,
                transcript: nil
            ),
            in: try makeFixtureDirectory(),
            inputs: inputs
        )

        let sessionEvents = try String(
            contentsOf: archiveURL.appendingPathComponent("session-events.json"),
            encoding: .utf8
        )
        let diagnosticsLog = try String(
            contentsOf: archiveURL.appendingPathComponent("diagnostics-log.json"),
            encoding: .utf8
        )
        let connectionReport = try String(
            contentsOf: archiveURL.appendingPathComponent("connection-report.json"),
            encoding: .utf8
        )

        XCTAssertFalse(sessionEvents.contains("letmein"))
        XCTAssertTrue(sessionEvents.contains("<redacted>"))

        XCTAssertFalse(diagnosticsLog.contains("abc123"))
        XCTAssertFalse(diagnosticsLog.contains("key-123"))
        XCTAssertTrue(diagnosticsLog.contains("<redacted>"))

        XCTAssertFalse(connectionReport.contains("xyz987"))
        XCTAssertTrue(connectionReport.contains("<redacted>"))
    }

    func testShellIntegrationInstallCommandChecksExactManagedMarker() {
        let command = ShellIntegrationInstaller.installCommand(
            rcPath: "~/.zshrc",
            snippet: ShellIntegrationSnippet.zsh
        )

        XCTAssertTrue(command.contains("grep -Fq"))
        XCTAssertTrue(command.contains(ShellIntegrationSnippet.marker))
        XCTAssertTrue(command.contains(ShellIntegrationSnippet.endMarker))
    }

    func testShellIntegrationUninstallCommandUsesExplicitEndMarker() {
        let command = ShellIntegrationInstaller.uninstallCommand(rcPath: "~/.zshrc")

        XCTAssertTrue(command.contains(ShellIntegrationSnippet.marker))
        XCTAssertTrue(command.contains(ShellIntegrationSnippet.endMarker))
        XCTAssertFalse(command.contains("skip && NF==0"))
    }

    private func makeFixtureDirectory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("RuntimeReliabilityTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            ServerProfile.self,
            KeyRecord.self,
            CertificateRecord.self,
            KnownHostRecord.self,
            Workplace.self,
            Snippet.self,
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func waitFor(
        timeout: TimeInterval = 2,
        condition: @MainActor @escaping () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }
}

@MainActor
private final class ManualTrustProgress {
    private var snapshot = KnownHostTrustSnapshot(
        activePrompt: nil,
        queuedRequestCount: 0,
        latestEvent: nil
    )
    private var continuations: [AsyncStream<KnownHostTrustSnapshot>.Continuation] = []

    var adapter: KnownHostsTrustProgressAdapter {
        KnownHostsTrustProgressAdapter(
            snapshots: { [weak self] in
                guard let self else {
                    return AsyncStream { continuation in continuation.finish() }
                }
                return self.snapshots()
            },
            currentSnapshot: { [weak self] in
                self?.snapshot ?? KnownHostTrustSnapshot(
                    activePrompt: nil,
                    queuedRequestCount: 0,
                    latestEvent: nil
                )
            }
        )
    }

    func publish(activePrompt: KnownHostTrustRequest?) {
        snapshot = KnownHostTrustSnapshot(
            activePrompt: activePrompt,
            queuedRequestCount: 0,
            latestEvent: activePrompt.map { .presented($0, queuedCount: 0) }
        )
        for continuation in continuations {
            continuation.yield(snapshot)
        }
    }

    private func snapshots() -> AsyncStream<KnownHostTrustSnapshot> {
        AsyncStream { continuation in
            continuations.append(continuation)
            continuation.yield(snapshot)
        }
    }
}

private final class MemoryDefaults: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    var adapter: DefaultsAdapter {
        var adapter = DefaultsAdapter.live
        adapter.data = { [self] key in lock.withLock { values[key] } }
        adapter.setData = { [self] data, key in lock.withLock { values[key] = data } }
        adapter.remove = { [self] key in lock.withLock { _ = values.removeValue(forKey: key) } }
        return adapter
    }
}

private final class MemorySecureStore: @unchecked Sendable {
    private var storage: [String: Data] = [:]

    func seed(id: String, data: Data) {
        storage[id] = data
    }

    var adapter: SecureStoreAdapter {
        SecureStoreAdapter(
            read: { [weak self] id in self?.storage[id] },
            presenceStatus: { [weak self] id in
                self?.storage[id] == nil ? .missing : .present
            },
            save: { [weak self] id, data in self?.storage[id] = data },
            delete: { [weak self] id in self?.storage.removeValue(forKey: id) }
        )
    }
}

/// Refuses one save and takes the ones before and after it, so that a rollback can put things back.
private final class FailingSecureStore: @unchecked Sendable {
    struct InjectedFailure: Error {}

    private let lock = NSLock()
    private var backingStorage: [String: Data]
    private let failingSave: Int
    private var saves: [(id: String, data: Data)] = []

    init(storage: [String: Data], failingSave: Int) {
        backingStorage = storage
        self.failingSave = failingSave
    }

    var storage: [String: Data] { lock.withLock { backingStorage } }
    var firstSave: (id: String, data: Data)? { lock.withLock { saves.first } }

    var adapter: SecureStoreAdapter {
        SecureStoreAdapter(
            read: { [self] id in storage[id] },
            presenceStatus: { [self] id in storage[id] == nil ? .missing : .present },
            save: { [self] id, data in
                try lock.withLock {
                    saves.append((id, data))
                    if saves.count == failingSave { throw InjectedFailure() }
                    backingStorage[id] = data
                }
            },
            delete: { [self] id in lock.withLock { _ = backingStorage.removeValue(forKey: id) } }
        )
    }
}

private struct IdleDemoListener: DemoForwardListener {
    func stop() {}
    func waitUntilClosed() async {}
}

private actor RecordingSSHTransport {
    private var openShellCalls = 0
    private var disconnectCalls = 0
    private var startForwardCalls = 0
    private var stopForwardCalls = 0
    private var checkForwardCalls = 0
    private var networkPolicyCalls = 0

    nonisolated var adapter: SSHTransportAdapter {
        SSHTransportAdapter(
            openShell: { [self] _, _, _, _, _, _, _, _, _, _, _, _ in
                await recordOpenShell()
                throw RecordingSSHTransportError.unexpectedNetwork
            },
            disconnect: { [self] _ in
                await recordDisconnect()
            },
            startForward: { [self] _, _, _, _, _, _, _, _ in
                await recordStartForward()
                throw RecordingSSHTransportError.unexpectedNetwork
            },
            stopForward: { [self] _, _ in
                await recordStopForward()
            },
            checkForward: { [self] _, _ in
                await recordCheckForward()
                return false
            },
            setNetworkPolicy: { [self] _ in
                await recordNetworkPolicy()
            }
        )
    }

    func totalCalls() -> Int {
        openShellCalls
            + disconnectCalls
            + startForwardCalls
            + stopForwardCalls
            + checkForwardCalls
            + networkPolicyCalls
    }

    private func recordOpenShell() {
        openShellCalls += 1
    }

    private func recordDisconnect() {
        disconnectCalls += 1
    }

    private func recordStartForward() {
        startForwardCalls += 1
    }

    private func recordStopForward() {
        stopForwardCalls += 1
    }

    private func recordCheckForward() {
        checkForwardCalls += 1
    }

    private func recordNetworkPolicy() {
        networkPolicyCalls += 1
    }
}

private enum RecordingSSHTransportError: Error {
    case unexpectedNetwork
}

private actor TrustProgressSSHTransport {
    nonisolated var adapter: SSHTransportAdapter {
        SSHTransportAdapter(
            openShell: { _, _, _, _, _, _, _, _, _, _, progress, _ in
                progress?(.authenticating)
                try await Task.sleep(nanoseconds: 2_000_000_000)
                throw CancellationError()
            },
            disconnect: { _ in },
            startForward: { _, _, _, _, _, _, _, _ in
                throw RecordingSSHTransportError.unexpectedNetwork
            },
            stopForward: { _, _ in },
            checkForward: { _, _ in false },
            setNetworkPolicy: { _ in }
        )
    }
}

private actor ForwardRecoverySSHTransport {
    private var startedForwards: [SSHForward] = []
    private var activeBindPorts: Set<Int> = []
    private var failStartBindPorts: Set<Int> = []
    private var stoppedHandles: [UUID] = []

    nonisolated var adapter: SSHTransportAdapter {
        SSHTransportAdapter(
            openShell: { _, _, _, _, _, _, _, _, _, _, _, _ in
                throw RecordingSSHTransportError.unexpectedNetwork
            },
            disconnect: { _ in },
            startForward: { [self] _, _, forward, _, _, _, _, _ in
                await started(forward)
                if await shouldFailStart(for: forward.bindPort) {
                    throw ChannelError.eof
                }
                if forward.bindPort == 0 {
                    return SSHForwardHandle(
                        id: UUID(),
                        boundAddress: forward.bindAddress,
                        boundPort: 49152
                    )
                }
                return SSHForwardHandle(
                    id: UUID(),
                    boundAddress: forward.bindAddress,
                    boundPort: forward.bindPort
                )
            },
            stopForward: { [self] _, handle in await stopped(handle) },
            checkForward: { [self] _, handle in
                await isActive(handle)
            },
            setNetworkPolicy: { _ in }
        )
    }

    func started(_ forward: SSHForward) {
        startedForwards.append(forward)
    }

    func startedBindPorts() -> [Int] {
        startedForwards.map(\.bindPort)
    }

    /// In the order of the calls, with every repetition.
    func stoppedHandleIDs() -> [UUID] { stoppedHandles }

    private func stopped(_ handle: SSHForwardHandle) {
        stoppedHandles.append(handle.id)
    }

    func setActiveBindPorts(_ ports: Set<Int>) {
        activeBindPorts = ports
    }

    func setFailStartBindPorts(_ ports: Set<Int>) {
        failStartBindPorts = ports
    }

    private func isActive(_ handle: SSHForwardHandle) -> Bool {
        guard let port = handle.boundPort else { return false }
        return activeBindPorts.contains(port)
    }

    private func shouldFailStart(for bindPort: Int) -> Bool {
        failStartBindPorts.contains(bindPort)
    }
}


private final class ManualLocalSessionFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var sessions: [ManualTerminalTransportSession] = []

    func makeSession(username: String) -> any TerminalTransportSession {
        let session = ManualTerminalTransportSession(username: username)
        lock.withLock {
            sessions.append(session)
        }
        return session
    }

    func createdCount() -> Int {
        lock.withLock { sessions.count }
    }

    func session(at index: Int) -> ManualTerminalTransportSession? {
        lock.withLock {
            guard sessions.indices.contains(index) else { return nil }
            return sessions[index]
        }
    }
}

private struct ManualSSHTransportDriver: TerminalTransportDriver {
    let kind: ConnectionTransport = .ssh
    let factory: ManualLocalSessionFactory

    func open(
        context: TerminalTransportContext,
        progress: (@Sendable (SSHConnectionProgress) -> Void)?
    ) async throws -> TerminalTransportSession {
        progress?(.connectingTransport)
        progress?(.authenticating)
        progress?(.openingShell)
        return factory.makeSession(username: context.server.username)
    }
}

private final class ManualTerminalTransportSession: TerminalTransportSession, @unchecked Sendable {
    let output: AsyncStream<[UInt8]>
    var bannerMessage: String? { nil }

    private let continuation: AsyncStream<[UInt8]>.Continuation

    init(username: String) {
        var streamContinuation: AsyncStream<[UInt8]>.Continuation?
        output = AsyncStream { continuation in
            streamContinuation = continuation
            continuation.yield(Array("Termex local terminal\r\n~$ ".utf8))
        }
        self.continuation = streamContinuation!
        _ = username
    }

    func send(_ data: Data) async throws {
        _ = data
    }

    func resize(columns: Int, rows: Int, pixelWidth: Int, pixelHeight: Int) {
        _ = (columns, rows, pixelWidth, pixelHeight)
    }

    func close() async {
        continuation.finish()
    }

    func finish() async {
        continuation.finish()
    }

    func emit(_ text: String) async {
        continuation.yield(Array(text.utf8))
    }
}
