import Observation
import SSHCore
import SwiftData
import SwiftUI
import TerminalKit
import UIKit
import XCTest
@testable import Termex

/// How SessionStore keeps, resumes, ends and remembers sessions. Every session runs on
/// a stub transport, and the resume record stays in memory.
@MainActor
final class SessionStoreTests: XCTestCase {

    // MARK: - Resume record

    func testTmuxSessionIsRememberedFromAttachUntilTheUserDisconnects() async throws {
        let defaults = MemoryDefaults()
        let driver = StubDriver()
        let store = makeStore(defaults: defaults, driver: driver)
        let context = ModelContext(try makeContainer())
        let server = try makeServer(in: context, persistentTmux: true)
        let viewModel = try XCTUnwrap(store.viewModel(for: server))

        viewModel.connect(using: context)
        let attaching = await eventually { viewModel.connectionPhase == .attachingTmux }
        XCTAssertTrue(attaching)
        driver.sessions.first?.emit(TmuxAttachResult.created.marker + "\r\n")
        let connected = await eventually { viewModel.isConnected }
        XCTAssertTrue(connected)
        // The engine reports to the shared store only, so the test passes its state on.
        store.updateConnectionStatus(for: server.id, connected: true)
        XCTAssertEqual(defaults.resumeTarget?.serverIDs, [server.id])

        driver.sessions.first?.endOutput()
        let dropped = await eventually { !viewModel.isConnected }
        XCTAssertTrue(dropped)
        store.updateConnectionStatus(for: server.id, connected: false)
        XCTAssertEqual(defaults.resumeTarget?.serverIDs, [server.id], "a dropped connection must not forget tmux")

        store.remove(serverID: server.id)
        XCTAssertNil(defaults.resumeTarget)
    }

    func testDisconnectAsksOnlyForAShellThatNothingKeepsRunning() async throws {
        for persistentTmux in [true, false] {
            let driver = StubDriver()
            let store = makeStore(driver: driver)
            let context = ModelContext(try makeContainer())
            let server = try makeServer(in: context, persistentTmux: persistentTmux)
            XCTAssertFalse(store.hasSession(for: server.id))
            let viewModel = try XCTUnwrap(store.viewModel(for: server))
            XCTAssertFalse(store.disconnectStopsCommands(for: server.id), "nothing runs before the login")

            viewModel.connect(using: context)
            if persistentTmux {
                let attaching = await eventually { viewModel.connectionPhase == .attachingTmux }
                XCTAssertTrue(attaching)
                driver.sessions.first?.emit(TmuxAttachResult.created.marker + "\r\n")
            }
            let connected = await eventually { viewModel.isConnected }
            XCTAssertTrue(connected)
            XCTAssertEqual(store.disconnectStopsCommands(for: server.id), !persistentTmux)
            XCTAssertTrue(store.hasSession(for: server.id))

            store.remove(serverID: server.id)
            XCTAssertFalse(store.hasSession(for: server.id))
            XCTAssertFalse(store.disconnectStopsCommands(for: server.id))
        }
    }

    func testDisconnectQuestionEndsOnlyTheSessionItWasAskedAbout() async throws {
        let driver = StubDriver()
        let store = makeStore(driver: driver)
        let context = ModelContext(try makeContainer())
        let server = try makeServer(in: context)
        let other = try makeServer(in: context)
        for profile in [server, other] { try await connect(profile, in: store, using: context) }
        var disconnects = 0
        func disconnect(_ id: UUID) {
            disconnects += 1
            store.remove(serverID: id)
        }

        let question = try XCTUnwrap(store.requestDisconnect(of: server.id) { disconnect(server.id) })
        XCTAssertEqual(question.serverID, server.id)
        XCTAssertEqual(question.serverName, server.displayName)
        XCTAssertEqual(disconnects, 0, "nothing ends before the answer, and Cancel gives none")
        XCTAssertEqual(store.sessionServerIDs, [server.id, other.id])

        // The other pane takes over the focus and is asked about too: each answer keeps its own session.
        let otherQuestion = try XCTUnwrap(store.requestDisconnect(of: other.id) { disconnect(other.id) })
        store.confirmDisconnect(question) { disconnect(question.serverID) }
        XCTAssertEqual(store.sessionServerIDs, [other.id])
        store.confirmDisconnect(question) { disconnect(question.serverID) }
        XCTAssertEqual(disconnects, 1, "a second yes does nothing")

        // The session ends elsewhere and a new one starts while the question is on screen.
        store.remove(serverID: other.id)
        store.confirmDisconnect(otherQuestion) { disconnect(other.id) }
        XCTAssertEqual(disconnects, 1, "the session has ended already")
        try await connect(other, in: store, using: context)
        store.confirmDisconnect(otherQuestion) { disconnect(other.id) }
        XCTAssertEqual(disconnects, 1)
        XCTAssertEqual(store.sessionServerIDs, [other.id], "the new session was never asked about")
    }

    func testDisconnectQuestionDoesNotReachAShellThatStartedLater() async throws {
        let driver = StubDriver()
        let store = makeStore(driver: driver)
        let context = ModelContext(try makeContainer())
        let server = try makeServer(in: context)
        try await connect(server, in: store, using: context)
        let viewModel = try XCTUnwrap(store.existingViewModel(for: server.id))
        let question = try XCTUnwrap(store.requestDisconnect(of: server.id) {})
        var disconnects = 0

        driver.sessions.first?.endOutput()
        let dropped = await eventually { !viewModel.isConnected }
        XCTAssertTrue(dropped)
        store.confirmDisconnect(question) { disconnects += 1 }
        XCTAssertEqual(disconnects, 0, "the shell in question has ended")

        viewModel.recoveryActions(using: context).reconnect()
        let reconnected = await eventually(timeout: 4) { viewModel.isConnected }
        XCTAssertTrue(reconnected)
        XCTAssertTrue(store.disconnectStopsCommands(for: server.id))
        store.confirmDisconnect(question) { disconnects += 1 }
        XCTAssertEqual(disconnects, 0, "the new shell was never asked about")
    }

    func testClosePaneCommandAndSessionListAskBeforeAShellEnds() async throws {
        for usesList in [true, false] {
            let store = makeStore()
            let context = ModelContext(try makeContainer())
            let server = try makeServer(in: context)
            try await connect(server, in: store, using: context)
            let viewModel = try XCTUnwrap(store.existingViewModel(for: server.id))
            let shown = ShownQuestion()
            if usesList {
                SessionListDisconnectButton(server: server, store: store, question: Bindable(shown).question).disconnect()
            } else {
                WorkspacePaneCommands.handlers(
                    for: viewModel,
                    in: store,
                    using: context,
                    ask: { shown.question = $0 },
                    close: { store.remove(serverID: server.id) }
                )[.closeTerminal]?()
            }
            XCTAssertEqual(store.sessionServerIDs, [server.id], "list: \(usesList)")
            XCTAssertTrue(viewModel.isConnected)
            store.confirmDisconnect(try XCTUnwrap(shown.question)) { store.remove(serverID: server.id) }
            XCTAssertTrue(store.sessionServerIDs.isEmpty)
        }
    }

    func testDisconnectAsksNothingWhenNoCommandWouldStop() async throws {
        let driver = StubDriver()
        let store = makeStore(driver: driver)
        let context = ModelContext(try makeContainer())
        let persistent = try makeServer(in: context, persistentTmux: true)
        let local = try makeServer(in: context, local: true)
        let ended = try makeServer(in: context)

        try await connect(local, in: store, using: context)
        let viewModel = try XCTUnwrap(store.viewModel(for: persistent))
        viewModel.connect(using: context)
        let attaching = await eventually { viewModel.connectionPhase == .attachingTmux }
        XCTAssertTrue(attaching)
        driver.sessions.last?.emit(TmuxAttachResult.created.marker + "\r\n")
        let attached = await eventually { viewModel.isConnected }
        XCTAssertTrue(attached)
        try await connect(ended, in: store, using: context)
        driver.sessions.last?.endOutput()
        let dropped = await eventually { store.existingViewModel(for: ended.id)?.isConnected == false }
        XCTAssertTrue(dropped)

        for server in [ended, persistent, local] {
            XCTAssertNil(store.requestDisconnect(of: server.id) { store.remove(serverID: server.id) })
            XCTAssertNil(store.existingViewModel(for: server.id), "the session ends at once")
        }
    }

    func testRestoredWorkspaceStartsWithTheTerminalInUse() throws {
        let context = ModelContext(try makeContainer())
        let servers = try (0..<3).map { _ in try makeServer(in: context, persistentTmux: true) }
        let ids = servers.map(\.id)
        let savedAt = Date(timeIntervalSince1970: 100)
        let defaults = MemoryDefaults()
        SessionResumeStore.save(
            ResumeTarget(serverIDs: ids, primaryServerID: ids[2], expectsPersistentTmux: true, lastUpdatedAt: savedAt),
            defaults: defaults.adapter
        )
        let store = makeStore(defaults: defaults)
        XCTAssertEqual(store.persistedResumeTarget(validServers: servers)?.serverIDs, [ids[2], ids[0], ids[1]])

        store.noteShownAlone(ids[1])
        let target = try XCTUnwrap(store.persistedResumeTarget(validServers: servers))
        XCTAssertEqual(target.serverIDs, [ids[1], ids[0], ids[2]])
        XCTAssertEqual(target.lastUpdatedAt, savedAt, "a newer date would displace the routes of other windows")
    }

    func testFirstWindowOpensOnlyTheSessionsThatNoOtherWindowComesBackWith() throws {
        let context = ModelContext(try makeContainer())
        let servers = try (0..<3).map { _ in try makeServer(in: context, persistentTmux: true) }
        let ids = servers.map(\.id)
        let defaults = MemoryDefaults()
        SessionResumeStore.save(
            ResumeTarget(serverIDs: ids, primaryServerID: ids[0], expectsPersistentTmux: true, lastUpdatedAt: Date()),
            defaults: defaults.adapter
        )
        // The previous launch had three windows; one of them has been closed since.
        let previous = makeStore(defaults: defaults)
        for name in ["library", "terminal", "closed"] {
            previous.registerScene(id: name, sessionIdentifier: "session-\(name)")
        }
        RootRoutePersistence.save(.server(ids[0]), scene: "terminal", defaults: defaults.adapter)
        RootRoutePersistence.save(.server(ids[1]), scene: "closed", defaults: defaults.adapter)

        let store = makeStore(defaults: defaults)
        let open: Set = ["session-library", "session-terminal"]
        let target = store.launchResumeTarget(for: "library", validServers: servers, openWindows: open)
        XCTAssertEqual(target?.serverIDs, [ids[1], ids[2]])
        XCTAssertNil(store.launchResumeTarget(for: "terminal", validServers: servers, openWindows: open))
        XCTAssertEqual(RootRoutePersistence.load(scene: "terminal", defaults: defaults.adapter).id, ids[0])
        XCTAssertEqual(RootRoutePersistence.load(scene: "closed", defaults: defaults.adapter).kind, .none)
        XCTAssertEqual(defaults.resumeTarget?.serverIDs, ids, "the sessions of other windows stay on record")
    }

    func testNewSceneAfterTheAppWasSwipedAwayGetsTheRouteOfTheOnlyWindow() {
        let defaults = MemoryDefaults()
        let store = makeStore(defaults: defaults)
        let serverID = UUID()
        RootRoutePersistence.save(.server(serverID), scene: "old", defaults: defaults.adapter)

        store.rememberWindow("old", openWindowCount: 2)
        RootRoutePersistence.adoptLastWindow(scene: "extra", defaults: defaults.adapter)
        XCTAssertEqual(RootRoutePersistence.load(scene: "extra", defaults: defaults.adapter).kind, .none)

        store.rememberWindow("old", openWindowCount: 1)
        RootRoutePersistence.adoptLastWindow(scene: "new", defaults: defaults.adapter)
        XCTAssertEqual(RootRoutePersistence.load(scene: "new", defaults: defaults.adapter).id, serverID)

        // The user went back to the library before leaving the app.
        RootRoutePersistence.clear(scene: "new", defaults: defaults.adapter)
        store.rememberWindow("new", openWindowCount: 1)
        RootRoutePersistence.adoptLastWindow(scene: "newer", defaults: defaults.adapter)
        XCTAssertEqual(RootRoutePersistence.load(scene: "newer", defaults: defaults.adapter).kind, .none)
    }

    // MARK: - Memory pressure

    func testMemoryWarningDuringTmuxAttachKeepsTheSessionSoDisconnectClosesIt() async throws {
        let driver = StubDriver()
        let store = makeStore(driver: driver)
        let context = ModelContext(try makeContainer())
        let server = try makeServer(in: context, persistentTmux: true)
        let viewModel = try XCTUnwrap(store.viewModel(for: server))
        viewModel.connect(using: context)
        let attaching = await eventually { viewModel.connectionPhase == .attachingTmux }
        XCTAssertTrue(attaching)
        XCTAssertFalse(viewModel.isConnected)

        store.handleMemoryWarning()
        XCTAssertEqual(store.sessionServerIDs, [server.id])

        store.remove(serverID: server.id)
        let closed = await eventually { driver.sessions.first?.isClosed == true }
        XCTAssertTrue(closed)
    }

    func testMemoryWarningEndsAStoppedSessionOnlyWhenNoWindowShowsIt() async throws {
        let context = ModelContext(try makeContainer())
        let server = try makeServer(in: context, persistentTmux: true)
        let defaults = MemoryDefaults()
        SessionResumeStore.save(
            ResumeTarget(
                serverIDs: [server.id],
                primaryServerID: server.id,
                expectsPersistentTmux: true,
                lastUpdatedAt: Date()
            ),
            defaults: defaults.adapter
        )
        let store = makeStore(defaults: defaults, driver: StubDriver(failure: StubFailure()))
        let viewModel = try XCTUnwrap(store.viewModel(for: server))
        viewModel.connect(using: context)
        let stopped = await eventually { viewModel.showReconnectPrompt }
        XCTAssertTrue(stopped)

        _ = store.claimSurface(for: server.id, scene: "A", using: context)
        store.handleMemoryWarning()
        XCTAssertEqual(store.sessionServerIDs, [server.id])

        store.releaseSurface(for: server.id, scene: "A")
        store.handleMemoryWarning()
        XCTAssertTrue(store.sessionServerIDs.isEmpty)
        XCTAssertEqual(viewModel.terminalController.surfaceState, .disposed)
        XCTAssertEqual(defaults.resumeTarget?.serverIDs, [server.id], "the tmux session on the server is still there")
    }

    // MARK: - Windows

    func testActiveWindowResumesTheSessionOfAClosedBackgroundWindow() async throws {
        let store = makeStore()
        let context = ModelContext(try makeContainer())
        let server = try makeServer(in: context, local: true)
        let viewModel = try XCTUnwrap(store.viewModel(for: server))
        store.registerScene(id: "A", sessionIdentifier: "session-A")
        store.noteSceneActive("A")
        store.noteSceneActive("B")
        _ = store.claimSurface(for: server.id, scene: "A", using: context)
        viewModel.connect(using: context)

        store.sceneDidEnterBackground("A")
        XCTAssertEqual(viewModel.connectionPhase, .suspended)
        store.sceneSessionDidDisconnect(sessionIdentifier: "session-A")

        XCTAssertEqual(store.claimSurface(for: server.id, scene: "B", using: context), .granted)
        let resumed = await eventually { viewModel.connectionPhase == .connected }
        XCTAssertTrue(resumed)
    }

    func testMoveHereResumesTheSessionOnlyInAnActiveWindow() async throws {
        let store = makeStore()
        let context = ModelContext(try makeContainer())
        let server = try makeServer(in: context, local: true)
        let other = try makeServer(in: context, local: true)
        let viewModel = try XCTUnwrap(store.viewModel(for: server))
        let otherViewModel = try XCTUnwrap(store.viewModel(for: other))
        store.noteSceneActive("A")
        store.noteSceneActive("B")
        _ = store.claimSurface(for: server.id, scene: "A", using: context)
        _ = store.claimSurface(for: other.id, scene: "B", using: context)
        viewModel.connect(using: context)
        otherViewModel.connect(using: context)

        store.sceneDidEnterBackground("A")
        XCTAssertEqual(viewModel.connectionPhase, .suspended)
        XCTAssertEqual(otherViewModel.connectionPhase, .connected)

        store.moveSurface(for: server.id, to: "never active", using: context)
        XCTAssertEqual(viewModel.connectionPhase, .suspended)

        store.moveSurface(for: server.id, to: "B", using: context)
        let resumed = await eventually { viewModel.connectionPhase == .connected }
        XCTAssertTrue(resumed)
    }

    func testSessionLostInTheBackgroundReconnectsOnceInTheWindowThatTakesIt() async throws {
        let driver = StubDriver()
        let store = makeStore(driver: driver)
        let context = ModelContext(try makeContainer())
        let server = try makeServer(in: context)
        let viewModel = try XCTUnwrap(store.viewModel(for: server))
        store.noteSceneActive("A")
        store.noteSceneActive("B")
        _ = store.claimSurface(for: server.id, scene: "A", using: context)
        viewModel.connect(using: context)
        let connected = await eventually { viewModel.connectionPhase == .connected }
        XCTAssertTrue(connected)

        store.sceneDidEnterBackground("A")
        driver.sessions.first?.endOutput()
        let lost = await eventually { !viewModel.isConnected }
        XCTAssertTrue(lost)

        store.moveSurface(for: server.id, to: "B", using: context)
        // The terminal screen connects as well when it appears in the new window.
        viewModel.connect(using: context)
        let reconnected = await eventually(timeout: 4) { viewModel.isConnected }
        XCTAssertTrue(reconnected)
        // Longer than the backoff of the reconnect that the move scheduled.
        try await Task.sleep(for: .milliseconds(1_500))
        XCTAssertEqual(driver.sessions.count, 2)
        viewModel.disconnect()
    }

    func testResumeWaitsUntilProtectedDataIsAvailable() async throws {
        let protectedData = ProtectedData()
        let store = makeStore(protectedData: protectedData)
        let context = ModelContext(try makeContainer())
        let server = try makeServer(in: context, local: true)
        let viewModel = try XCTUnwrap(store.viewModel(for: server))
        store.noteSceneActive("A")
        _ = store.claimSurface(for: server.id, scene: "A", using: context)
        viewModel.connect(using: context)

        store.sceneDidEnterBackground("A")
        protectedData.isAvailable = false
        store.sceneDidBecomeActive("A", using: context)
        XCTAssertEqual(viewModel.connectionPhase, .suspended)
        protectedData.isAvailable = true
        store.protectedDataDidBecomeAvailable()
        let resumed = await eventually { viewModel.connectionPhase == .connected }
        XCTAssertTrue(resumed)

        store.sceneDidEnterBackground("A")
        store.noteSceneActive("B")
        protectedData.isAvailable = false
        store.moveSurface(for: server.id, to: "B", using: context)
        XCTAssertEqual(viewModel.connectionPhase, .suspended)
        protectedData.isAvailable = true
        store.protectedDataDidBecomeAvailable()
        let moved = await eventually { viewModel.connectionPhase == .connected }
        XCTAssertTrue(moved)
    }

    /// An unchanged write once kept the launch layout loop running forever.
    func testRepeatedSceneRegistrationNotifiesNobody() {
        let store = makeStore()
        store.registerScene(id: "A", sessionIdentifier: "session-A")
        let notified = Flag()
        withObservationTracking {
            _ = store.hasOtherScene(than: "B")
        } onChange: {
            notified.isSet = true
        }

        store.registerScene(id: "A", sessionIdentifier: "session-A")
        XCTAssertFalse(notified.isSet)
        store.registerScene(id: "A", sessionIdentifier: "another session")
        XCTAssertTrue(notified.isSet)
    }

    // MARK: - Ended sessions

    func testLookingUpAnEndedSessionCreatesNoNewOne() throws {
        let store = makeStore()
        let context = ModelContext(try makeContainer())
        let server = try makeServer(in: context, persistentTmux: true)
        XCTAssertNil(store.existingViewModel(for: server.id))
        let viewModel = try XCTUnwrap(store.viewModel(for: server))
        XCTAssertTrue(store.existingViewModel(for: server.id) === viewModel)

        store.remove(serverID: server.id)
        XCTAssertNil(store.existingViewModel(for: server.id))
        XCTAssertTrue(store.sessionServerIDs.isEmpty)
    }

    func testLateConnectionOfAnEndedSessionIsNotRecorded() throws {
        let store = makeStore()
        let context = ModelContext(try makeContainer())
        let server = try makeServer(in: context, persistentTmux: true)
        _ = store.viewModel(for: server)
        store.remove(serverID: server.id)

        store.updateConnectionStatus(for: server.id, connected: true)
        XCTAssertFalse(store.isConnected(serverID: server.id))
    }

    func testNoWindowShowsASessionAgainAfterItWasDisconnected() async throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("The app-hosted test did not provide a window scene.")
        }
        let store = makeStore()
        let context = ModelContext(try makeContainer())
        let server = try makeServer(in: context, local: true)
        _ = store.claimSurface(for: server.id, scene: "A", using: context)
        let appearances = Counter()

        func gate(scene sceneID: String) -> some View {
            TerminalSurfaceGate(server: server, store: store, onBackToLibrary: {}) { _ in
                Color.clear.onAppear { appearances.value += 1 }
            }
            .environment(\.termexSceneID, sceneID)
            .environment(\.modelContext, context)
        }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: VStack {
            gate(scene: "A")
            gate(scene: "B")
        })
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let shown = await eventually { appearances.value == 1 }
        XCTAssertTrue(shown)
        XCTAssertEqual(store.sessionServerIDs, [server.id], "the window that shows the terminal creates its session")

        store.remove(serverID: server.id)
        let shownAgain = await eventually(timeout: 1) {
            store.ownerScene(of: server.id) != nil || appearances.value > 1 || !store.sessionServerIDs.isEmpty
        }
        XCTAssertFalse(shownAgain)
    }

    // MARK: - Helpers

    private func connect(_ server: ServerProfile, in store: SessionStore, using context: ModelContext) async throws {
        let viewModel = try XCTUnwrap(store.viewModel(for: server))
        viewModel.connect(using: context)
        let connected = await eventually { viewModel.isConnected }
        XCTAssertTrue(connected)
    }

    private func makeStore(
        defaults: MemoryDefaults = MemoryDefaults(),
        driver: StubDriver = StubDriver(),
        protectedData: ProtectedData = ProtectedData()
    ) -> SessionStore {
        SessionStore(
            defaults: defaults.adapter,
            isProtectedDataAvailable: { protectedData.isAvailable },
            makeViewModel: { server in
                TerminalSessionViewModel(
                    engine: TerminalSessionEngine(
                        server: server,
                        isDemoModeEnabled: { false },
                        transport: SSHTransportAdapter(
                            openShell: { _, _, _, _, _, _, _, _, _, _, _, _ in throw StubFailure() },
                            disconnect: { _ in },
                            startForward: { _, _, _, _, _, _, _, _ in throw StubFailure() },
                            stopForward: { _, _ in },
                            checkForward: { _, _ in false },
                            setNetworkPolicy: { _ in }
                        ),
                        transportRegistry: TerminalTransportRegistry(sshDriver: AnyTerminalTransportDriver(driver)),
                        secureStore: SecureStoreAdapter(
                            read: { _ in Data("synthetic".utf8) },
                            presenceStatus: { _ in .present },
                            save: { _, _ in },
                            delete: { _ in }
                        ),
                        localSessionFactory: { _ in StubSession() }
                    )
                )
            }
        )
    }

    private func makeServer(
        in context: ModelContext,
        persistentTmux: Bool = false,
        local: Bool = false
    ) throws -> ServerProfile {
        let server = ServerProfile(
            name: "Stub",
            hostname: "example.com",
            username: "deploy",
            passwordKeychainID: "stub-password"
        )
        server.usePersistentTmux = persistentTmux
        if local { server.connectionTransport = .local }
        context.insert(server)
        try context.save()
        return server
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            ServerProfile.self, KeyRecord.self, CertificateRecord.self,
            KnownHostRecord.self, Workplace.self, Snippet.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }
}

/// The passphrase cache follows the whole app, not the sessions, so these tests open none.
@MainActor
final class KeyUnlockCacheBackgroundTests: XCTestCase {
    func testBackgroundClearsTheCacheWithoutAnOpenSession() async {
        let original = AppSettings.shared.passphraseLifetime
        defer { AppSettings.shared.passphraseLifetime = original }
        AppSettings.shared.passphraseLifetime = .session
        let center = NotificationCenter()
        let cache = KeyUnlockCache(notificationCenter: center)
        cache.storePassphrase("synthetic", for: "key")

        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)

        let cleared = await eventually { cache.passphrasesByID.isEmpty && cache.unlockedIDs.isEmpty }
        XCTAssertTrue(cleared)
    }

    func testBackgroundDropsExpiredPassphrasesOfATimedLifetime() async {
        let original = AppSettings.shared.passphraseLifetime
        defer { AppSettings.shared.passphraseLifetime = original }
        AppSettings.shared.passphraseLifetime = .fiveMinutes
        let center = NotificationCenter()
        let cache = KeyUnlockCache(notificationCenter: center)
        cache.storePassphrase("synthetic", for: "expired", at: Date(timeIntervalSinceNow: -600))
        cache.storePassphrase("synthetic", for: "recent")

        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)

        let pruned = await eventually { Array(cache.passphrasesByID.keys) == ["recent"] }
        XCTAssertTrue(pruned)
    }
}

@MainActor
private func eventually(timeout: TimeInterval = 2, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

@MainActor
private final class ProtectedData {
    var isAvailable = true
}

@MainActor @Observable
private final class ShownQuestion {
    var question: DisconnectQuestion?
}

@MainActor
private final class Counter {
    var value = 0
}

private final class Flag: @unchecked Sendable {
    var isSet = false
}

private struct StubFailure: Error {}

private final class MemoryDefaults: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    var adapter: DefaultsAdapter {
        var adapter = DefaultsAdapter.live
        adapter.data = { [self] key in lock.withLock { values[key] } }
        adapter.setData = { [self] data, key in lock.withLock { values[key] = data } }
        adapter.string = { [self] key in lock.withLock { values[key].map { String(decoding: $0, as: UTF8.self) } } }
        adapter.setString = { [self] text, key in lock.withLock { values[key] = Data(text.utf8) } }
        adapter.remove = { [self] key in lock.withLock { _ = values.removeValue(forKey: key) } }
        return adapter
    }

    var resumeTarget: ResumeTarget? { SessionResumeStore.load(defaults: adapter) }
}

private final class StubDriver: TerminalTransportDriver, @unchecked Sendable {
    let kind: ConnectionTransport = .ssh
    private let failure: StubFailure?
    private let lock = NSLock()
    private var opened: [StubSession] = []

    init(failure: StubFailure? = nil) {
        self.failure = failure
    }

    var sessions: [StubSession] { lock.withLock { opened } }

    func open(
        context: TerminalTransportContext,
        progress: (@Sendable (SSHConnectionProgress) -> Void)?
    ) async throws -> TerminalTransportSession {
        if let failure { throw failure }
        let session = StubSession()
        lock.withLock { opened.append(session) }
        return session
    }
}

private final class StubSession: TerminalTransportSession, @unchecked Sendable {
    let output: AsyncStream<[UInt8]>
    var bannerMessage: String? { nil }
    private let continuation: AsyncStream<[UInt8]>.Continuation
    private let lock = NSLock()
    private var sent = Data()
    private var closed = false

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: [UInt8].self)
        output = stream
        self.continuation = continuation
    }

    var sentText: String { lock.withLock { String(decoding: sent, as: UTF8.self) } }
    var isClosed: Bool { lock.withLock { closed } }

    func emit(_ text: String) { continuation.yield(Array(text.utf8)) }
    /// The server ends the shell; the client has not closed anything.
    func endOutput() { continuation.finish() }

    func send(_ data: Data) async throws { lock.withLock { sent.append(data) } }
    func resize(columns: Int, rows: Int, pixelWidth: Int, pixelHeight: Int) {}

    func close() async {
        continuation.finish()
        lock.withLock { closed = true }
    }
}
