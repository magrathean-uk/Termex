import Foundation
import SSHCore
import SwiftData
import SwiftUI
import TerminalKit
import os

/// A disconnect that waits for the user's answer. It names the running shell, not only its server: the shell can
/// end, and another one can start, while the question is on screen.
struct DisconnectQuestion: Equatable {
    let serverID: UUID
    let serverName: String
    /// The store's end count of the server when the question was asked. It rises when the session is removed.
    let endCount: Int
    /// Rises when the same session connects again.
    let connectionGeneration: UInt64
}

/// Manages long-lived terminal sessions so they survive navigation stack pushes/pops.
/// Session objects stay in memory only, but persistent tmux resume targets are remembered across launches.
@MainActor @Observable
final class SessionStore {
    static let shared = SessionStore()

    static let maxSessions = 10

    /// Server IDs that currently have an active, connected session.
    private(set) var connectedServerIDs: Set<UUID> = []

    private var viewModels: [UUID: TerminalSessionViewModel] = [:]
    /// Which window presents each terminal surface. Observed so a window that
    /// loses its surface to "Move Here" updates at once.
    private(set) var surfaceOwnership = TerminalSurfaceOwnership()
    /// Scene id to UISceneSession identifier, so a closed window frees its claims
    /// and another window can ask the system to bring it forward.
    private var sceneSessionIDs: [String: String] = [:]
    private var serverOrder: [UUID] = []
    private var resumableServerIDs: [UUID]
    /// Resumes waiting for protected data, keyed so one window's request never replaces another's.
    private var deferredResumes: [String: () -> Void] = [:]
    /// How often each server's session was ended. A window that still holds the
    /// ended model compares it, so it neither claims the surface again nor reconnects.
    private var sessionEndCounts: [UUID: Int] = [:]
    /// The terminal last shown on its own. It leads a restored workspace.
    @ObservationIgnored private var lastShownServerID: UUID?
    /// The first window of this launch. It alone opens sessions that no saved route covers.
    @ObservationIgnored private var launchSceneID: String?
    private let defaults: DefaultsAdapter
    private let isProtectedDataAvailable: @MainActor () -> Bool
    private let makeViewModel: @MainActor (ServerProfile) -> TerminalSessionViewModel
    /// Goes to every open SSH connection of the app, whichever session it belongs to.
    private let probeConnections: @Sendable () async -> Void
    @ObservationIgnored private var handledPathChangeID: UUID?
    private let logger = Logger(subsystem: "com.magrathean.Termex", category: "SessionStore")

    init(
        defaults: DefaultsAdapter = .live,
        isProtectedDataAvailable: @escaping @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable },
        makeViewModel: @escaping @MainActor (ServerProfile) -> TerminalSessionViewModel = { TerminalSessionViewModel(server: $0) },
        probeConnections: @escaping @Sendable () async -> Void = SSHTransportAdapter.live.probeConnections
    ) {
        self.defaults = defaults
        self.isProtectedDataAvailable = isProtectedDataAvailable
        self.makeViewModel = makeViewModel
        self.probeConnections = probeConnections
        resumableServerIDs = SessionResumeStore.load(defaults: defaults)?.serverIDs ?? []
        defaults.remove("retainedSessionServerIDs")

        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleMemoryWarning()
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIScene.didDisconnectNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let scene = note.object as? UIScene else { return }
            let sessionID = scene.session.persistentIdentifier
            Task { @MainActor in
                self?.sceneSessionDidDisconnect(sessionIdentifier: sessionID)
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { _ in
            // Runs inside the notification: iOS ends the process right after it, so a new task on the main
            // actor would never start. The sockets close with the process; only the Live Activity stays.
            TermexLiveActivityController.endAllBeforeExit()
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.protectedDataDidBecomeAvailable()
            }
        }
    }

    /// Called by TerminalSessionViewModel when its connection state changes.
    func updateConnectionStatus(for serverID: UUID, connected: Bool) {
        // The model of an ended session must not bring its server back.
        if connected, viewModels[serverID] == nil { return }
        if connected {
            connectedServerIDs.insert(serverID)
            LastConnectedStore.shared.record(serverID: serverID)
        } else {
            connectedServerIDs.remove(serverID)
        }
        syncResumableSession(for: serverID)
        persistResumableSessionIDs()
    }

    /// Servers that currently have a session, in the order they were opened.
    var sessionServerIDs: [UUID] {
        serverOrder.filter { viewModels[$0] != nil }
    }

    /// Whether a connectable session may exist for this server. Check this before
    /// building anything that can connect.
    func admission(for serverID: UUID, limit: Int = SessionStore.maxSessions) -> SessionAdmission {
        SessionAdmission.evaluate(existingServerIDs: Set(viewModels.keys), serverID: serverID, limit: limit)
    }

    /// The session of this server, if there is one. Never creates one, so a view may call it while it draws.
    func existingViewModel(for serverID: UUID) -> TerminalSessionViewModel? {
        viewModels[serverID]
    }

    /// Returns the existing ViewModel for the server, or creates a new one.
    /// Returns nil if the session limit has been reached.
    /// Not for a view that draws: SwiftUI redraws at any time, also after the session was ended.
    func viewModel(for server: ServerProfile) -> TerminalSessionViewModel? {
        if let existing = viewModels[server.id] {
            return existing
        }
        guard admission(for: server.id) != .atCapacity else {
            logger.warning("Session limit reached (\(Self.maxSessions)). Refusing new session for \(server.id).")
            return nil
        }
        let vm = makeViewModel(server)
        viewModels[server.id] = vm
        if !serverOrder.contains(server.id) {
            serverOrder.append(server.id)
        }
        return vm
    }

    /// Whether disconnecting would end or forget anything for this server.
    func hasSession(for serverID: UUID) -> Bool {
        viewModels[serverID] != nil || resumableServerIDs.contains(serverID)
    }

    /// A tmux session from earlier that runs on the server and has no session in the app now.
    func isWaitingToResume(_ serverID: UUID) -> Bool {
        viewModels[serverID] == nil && resumableServerIDs.contains(serverID)
    }

    func disconnectStopsCommands(for serverID: UUID) -> Bool {
        viewModels[serverID]?.disconnectStopsCommands ?? false
    }

    /// Runs `disconnect` at once when no command would stop. Otherwise returns the question to ask first.
    func requestDisconnect(of serverID: UUID, disconnect: () -> Void) -> DisconnectQuestion? {
        guard let viewModel = viewModels[serverID], viewModel.disconnectStopsCommands else {
            disconnect()
            return nil
        }
        return DisconnectQuestion(
            serverID: serverID,
            serverName: viewModel.server.displayName,
            endCount: sessionEndCount(for: serverID),
            connectionGeneration: viewModel.connectionGeneration
        )
    }

    /// Runs `disconnect` after a yes, unless the shell in question has ended or was replaced by another one.
    func confirmDisconnect(_ question: DisconnectQuestion, disconnect: () -> Void) {
        guard let viewModel = viewModels[question.serverID], viewModel.disconnectStopsCommands,
              sessionEndCount(for: question.serverID) == question.endCount,
              viewModel.connectionGeneration == question.connectionGeneration else { return }
        disconnect()
    }

    /// Disconnects and removes the session for the given server.
    func remove(serverID: UUID) {
        endSession(serverID)
        resumableServerIDs.removeAll { $0 == serverID }
        // The saved root route (named workplace, workspace) is layout state and is
        // left alone: closing one pane must not forget where the user was.
        persistResumableSessionIDs()
    }

    private func endSession(_ serverID: UUID) {
        viewModels[serverID]?.disconnect()
        viewModels[serverID]?.terminalController.dispose()
        viewModels.removeValue(forKey: serverID)
        surfaceOwnership.forget(serverID)
        connectedServerIDs.remove(serverID)
        serverOrder.removeAll { $0 == serverID }
        sessionEndCounts[serverID, default: 0] += 1
    }

    func sessionEndCount(for serverID: UUID) -> Int {
        sessionEndCounts[serverID, default: 0]
    }

    /// Disconnects and removes all sessions in the store.
    func removeAll() {
        for (serverID, viewModel) in viewModels {
            viewModel.disconnect()
            viewModel.terminalController.dispose()
            sessionEndCounts[serverID, default: 0] += 1
        }
        viewModels.removeAll()
        surfaceOwnership.forgetAll()
        connectedServerIDs.removeAll()
        serverOrder.removeAll()
        resumableServerIDs.removeAll()
        RootRoutePersistence.clear()
        RootRoutePersistence.clearEveryScene()
        persistResumableSessionIDs()
    }

    func isConnected(serverID: UUID) -> Bool {
        connectedServerIDs.contains(serverID)
    }

    /// Real connection phase of the in-memory session, or nil when the server has no session.
    func connectionPhase(serverID: UUID) -> ConnectionPhase? {
        viewModels[serverID]?.connectionPhase
    }

    // MARK: - Scene ownership

    /// Records the system session behind a scene so it can be brought forward later.
    func registerScene(id sceneID: String, sessionIdentifier: String) {
        // An unchanged write still notifies observers, and RootView re-reports from
        // updateUIView, so writing the same value spins the layout loop forever.
        guard sceneSessionIDs[sceneID] != sessionIdentifier else { return }
        sceneSessionIDs[sceneID] = sessionIdentifier
        RootRoutePersistence.noteWindow(sessionIdentifier, scene: sceneID, defaults: defaults)
    }

    /// Keeps what the next launch needs to know about this window. Called when it leaves the foreground, which
    /// also happens before the user can swipe the app away.
    func rememberWindow(_ sceneID: String, openWindowCount: Int? = nil) {
        if let sessionIdentifier = sceneSessionIDs[sceneID] {
            RootRoutePersistence.noteWindow(sessionIdentifier, scene: sceneID, defaults: defaults)
        }
        RootRoutePersistence.rememberLastWindow(
            scene: sceneID,
            isOnlyWindow: (openWindowCount ?? UIApplication.shared.openSessions.count) <= 1,
            defaults: defaults
        )
    }

    /// Whether this is the first window of the launch. The first caller becomes it.
    func isLaunchWindow(_ sceneID: String) -> Bool {
        if launchSceneID == nil { launchSceneID = sceneID }
        return launchSceneID == sceneID
    }

    /// A freshly created window has nothing of its own to restore when another window exists.
    func hasOtherScene(than sceneID: String) -> Bool {
        sceneSessionIDs.keys.contains { $0 != sceneID }
    }

    func noteSceneActive(_ sceneID: String) {
        surfaceOwnership.sceneBecameActive(sceneID)
    }

    func sceneSessionDidDisconnect(sessionIdentifier: String) {
        let closed = sceneSessionIDs.filter { $0.value == sessionIdentifier }.map(\.key)
        for sceneID in closed {
            sceneSessionIDs.removeValue(forKey: sceneID)
            surfaceOwnership.releaseAll(from: sceneID)
        }
    }

    /// The window's request to present a server's terminal. Never takes it from another window.
    func claimSurface(
        for serverID: UUID,
        scene sceneID: String,
        using modelContext: ModelContext
    ) -> TerminalSurfaceOwnership.Claim {
        let claim = surfaceOwnership.claim(serverID, for: sceneID)
        if claim == .granted {
            resumeSession(for: serverID, presentedBy: sceneID, using: modelContext)
        }
        return claim
    }

    /// Explicit "Move Here".
    func moveSurface(for serverID: UUID, to sceneID: String, using modelContext: ModelContext) {
        surfaceOwnership.move(serverID, to: sceneID)
        resumeSession(for: serverID, presentedBy: sceneID, using: modelContext)
    }

    /// The session may have been suspended with the window that showed it before.
    /// This window is active already, so no activation follows that would resume it.
    private func resumeSession(for serverID: UUID, presentedBy sceneID: String, using modelContext: ModelContext) {
        guard surfaceOwnership.activeScenes.contains(sceneID),
              surfaceOwnership.owner(of: serverID) == sceneID else { return }
        guard isProtectedDataAvailable() else {
            deferredResumes["surface:\(serverID)"] = { [weak self] in
                self?.resumeSession(for: serverID, presentedBy: sceneID, using: modelContext)
            }
            logger.notice("Deferring session resume until protected data is available")
            return
        }
        viewModels[serverID]?.applicationDidBecomeActive(using: modelContext)
    }

    /// Remembers the terminal the user has open on its own, not as one pane of several.
    func noteShownAlone(_ serverID: UUID) {
        lastShownServerID = serverID
        guard resumableServerIDs.contains(serverID) else { return }
        persistResumableSessionIDs()
    }

    /// Called when a window stops showing a terminal. The session keeps running.
    func releaseSurface(for serverID: UUID, scene sceneID: String) {
        surfaceOwnership.release(serverID, from: sceneID)
    }

    func ownerScene(of serverID: UUID) -> String? {
        surfaceOwnership.owner(of: serverID)
    }

    /// The system session of the window that presents this server, if known.
    func sceneSessionIdentifier(presenting serverID: UUID) -> String? {
        surfaceOwnership.owner(of: serverID).flatMap { sceneSessionIDs[$0] }
    }

    // MARK: - Scene lifecycle

    /// Only what this window presents is suspended; other windows keep working.
    func sceneDidEnterBackground(_ sceneID: String) {
        let affected = surfaceOwnership.sceneEnteredBackground(sceneID, allServers: Set(viewModels.keys))
        for id in affected {
            viewModels[id]?.applicationDidEnterBackground()
        }
    }

    func sceneDidBecomeActive(_ sceneID: String, using modelContext: ModelContext) {
        surfaceOwnership.sceneBecameActive(sceneID)
        resumeSessions(inActiveScene: sceneID, using: modelContext)
    }

    /// A deferred call can come after the window has closed or gone back to the background. It must not make that
    /// window active again, or its sessions would run unseen and stay awake when the last window leaves.
    private func resumeSessions(inActiveScene sceneID: String, using modelContext: ModelContext) {
        guard surfaceOwnership.activeScenes.contains(sceneID) else { return }
        guard isProtectedDataAvailable() else {
            // Keychain reads fail while the device is locked; resuming now
            // would surface a bogus auth failure instead of reattaching tmux.
            deferredResumes["scene:\(sceneID)"] = { [weak self] in
                self?.resumeSessions(inActiveScene: sceneID, using: modelContext)
            }
            logger.notice("Deferring session resume until protected data is available")
            return
        }
        for id in surfaceOwnership.serversToResume(forActive: sceneID, allServers: Set(viewModels.keys)) {
            viewModels[id]?.applicationDidBecomeActive(using: modelContext)
        }
    }

    func networkDidRestore(using modelContext: ModelContext) {
        guard isProtectedDataAvailable() else {
            deferredResumes["network"] = { [weak self] in
                self?.networkDidRestore(using: modelContext)
            }
            logger.notice("Deferring network-restore resume until protected data is available")
            return
        }
        for viewModel in viewModels.values {
            viewModel.networkDidRestore(using: modelContext)
        }
    }

    func protectedDataDidBecomeAvailable() {
        let pending = deferredResumes
        deferredResumes = [:]
        for resume in pending.values { resume() }
    }

    /// `id` names the change: every active window reports the same one, and it counts once.
    func networkPathDidChange(id: UUID = NetworkMonitor.shared.connectedPathChangeID) {
        guard id != handledPathChangeID else { return }
        handledPathChangeID = id
        // Every session hears of it, so no short cut at the first one that needs the probe.
        let sessionsToProbe = viewModels.values.filter { $0.networkPathDidChange() }
        guard !sessionsToProbe.isEmpty else { return }
        // A BSD socket can't migrate interfaces. Probe immediately: a dead
        // path closes the channel within seconds, and the existing
        // disconnect → auto-resume → tmux-reattach machinery takes over.
        Task { [probeConnections] in await probeConnections() }
    }

    /// The saved sessions that this window may open by itself: only in the first window of a launch, and only
    /// those that are not open already and that no other window comes back with.
    func launchResumeTarget(
        for sceneID: String,
        validServers: [ServerProfile],
        openWindows: Set<String>? = nil
    ) -> ResumeTarget? {
        guard isLaunchWindow(sceneID) else { return nil }
        RootRoutePersistence.forgetClosedWindows(
            openWindows: openWindows ?? Set(UIApplication.shared.openSessions.map { $0.persistentIdentifier }),
            keeping: sceneID,
            defaults: defaults
        )
        return RootRouteRestoreCoordinator.uncovered(
            persistedResumeTarget(validServers: validServers),
            by: RootRoutePersistence.routes(ofWindowsOtherThan: sceneID, defaults: defaults),
            openServerIDs: Set(viewModels.keys)
        )
    }

    func persistedResumeTarget(validServers: [ServerProfile]) -> ResumeTarget? {
        guard let target = SessionResumeStore.load(defaults: defaults) else { return nil }
        let validIDs = Set(validServers.filter(\.usePersistentTmux).map(\.id))

        guard let normalized = target.retainingOnlyServers(in: validIDs) else {
            resumableServerIDs = []
            SessionResumeStore.clear(defaults: defaults)
            return nil
        }

        if normalized != target {
            SessionResumeStore.save(normalized, defaults: defaults)
        }
        resumableServerIDs = normalized.serverIDs
        // Only the order for the caller changes; the record keeps the opening order.
        var restored = normalized
        restored.serverIDs = RootRouteRestoreCoordinator.workspaceServerIDs(for: normalized)
        return restored
    }

    /// On memory pressure, end the sessions that stopped by themselves and that no
    /// window shows. The saved resume target stays, so a tmux session is not forgotten.
    func handleMemoryWarning() {
        for (id, viewModel) in viewModels where surfaceOwnership.owner(of: id) == nil && hasStopped(viewModel) {
            logger.info("Evicting stopped session \(id) due to memory pressure")
            endSession(id)
        }
    }

    /// Only a session that offers Reconnect has nothing left to do. One that is starting,
    /// suspended, about to reconnect or waiting for an answer from the user does not count.
    private func hasStopped(_ viewModel: TerminalSessionViewModel) -> Bool {
        guard !viewModel.isConnected,
              viewModel.showReconnectPrompt,
              viewModel.passphrasePrompt == nil,
              viewModel.pendingTmuxFailure == nil else { return false }
        return viewModel.lifecycleState == .idle || viewModel.lifecycleState == .failed
    }

    private func persistResumableSessionIDs() {
        guard !resumableServerIDs.isEmpty else {
            SessionResumeStore.clear(defaults: defaults)
            return
        }

        let existingTarget = SessionResumeStore.load(defaults: defaults)
        let primaryServerID = [lastShownServerID, existingTarget?.primaryServerID]
            .compactMap { $0 }
            .first { resumableServerIDs.contains($0) } ?? resumableServerIDs.last
        var lastUpdatedAt = Date()
        if let existingTarget,
           existingTarget.serverIDs == resumableServerIDs,
           existingTarget.expectsPersistentTmux {
            if existingTarget.primaryServerID == primaryServerID { return }
            // A newer date would let the target displace routes that other windows saved.
            lastUpdatedAt = existingTarget.lastUpdatedAt
        }

        SessionResumeStore.save(
            ResumeTarget(
                serverIDs: resumableServerIDs,
                primaryServerID: primaryServerID,
                expectsPersistentTmux: true,
                lastUpdatedAt: lastUpdatedAt
            ),
            defaults: defaults
        )
    }

    private func syncResumableSession(for serverID: UUID) {
        guard let viewModel = viewModels[serverID] else { return }

        if viewModel.canResumePersistentTmux {
            insertResumableServerID(serverID)
            return
        }

        if !viewModel.server.usePersistentTmux {
            resumableServerIDs.removeAll { $0 == serverID }
        }
    }

    private func insertResumableServerID(_ serverID: UUID) {
        guard !resumableServerIDs.contains(serverID) else { return }
        guard let serverIndex = serverOrder.firstIndex(of: serverID) else {
            resumableServerIDs.append(serverID)
            return
        }

        let insertionIndex = resumableServerIDs.firstIndex { existingID in
            guard let existingIndex = serverOrder.firstIndex(of: existingID) else { return false }
            return existingIndex > serverIndex
        } ?? resumableServerIDs.endIndex
        resumableServerIDs.insert(serverID, at: insertionIndex)
    }
}
