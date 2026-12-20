import Foundation
import SSHCore
import SwiftData
import SwiftUI
import TerminalKit
import os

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
    private let logger = Logger(subsystem: "com.magrathean.Termex", category: "SessionStore")

    private init() {
        resumableServerIDs = SessionResumeStore.load()?.serverIDs ?? []
        UserDefaults.standard.removeObject(forKey: "retainedSessionServerIDs")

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
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.applicationWillTerminate()
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let pending = self.deferredResumes
                self.deferredResumes = [:]
                for resume in pending.values { resume() }
            }
        }
    }

    var sessionCount: Int { viewModels.count }

    /// Called by TerminalSessionViewModel when its connection state changes.
    func updateConnectionStatus(for serverID: UUID, connected: Bool) {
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

    /// Returns the existing ViewModel for the server, or creates a new one.
    /// Returns nil if the session limit has been reached.
    func viewModel(for server: ServerProfile) -> TerminalSessionViewModel? {
        if let existing = viewModels[server.id] {
            return existing
        }
        guard admission(for: server.id) != .atCapacity else {
            logger.warning("Session limit reached (\(Self.maxSessions)). Refusing new session for \(server.id).")
            return nil
        }
        let vm = TerminalSessionViewModel(server: server)
        viewModels[server.id] = vm
        if !serverOrder.contains(server.id) {
            serverOrder.append(server.id)
        }
        return vm
    }

    /// Disconnects and removes the session for the given server.
    func remove(serverID: UUID) {
        viewModels[serverID]?.disconnect()
        viewModels[serverID]?.terminalController.dispose()
        viewModels.removeValue(forKey: serverID)
        surfaceOwnership.forget(serverID)
        connectedServerIDs.remove(serverID)
        serverOrder.removeAll { $0 == serverID }
        resumableServerIDs.removeAll { $0 == serverID }
        // The saved root route (named workplace, workspace) is layout state and is
        // left alone: closing one pane must not forget where the user was.
        persistResumableSessionIDs()
    }

    /// Disconnects and removes all sessions in the store.
    func removeAll() {
        for viewModel in viewModels.values {
            viewModel.disconnect()
            viewModel.terminalController.dispose()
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
    func claimSurface(for serverID: UUID, scene sceneID: String) -> TerminalSurfaceOwnership.Claim {
        surfaceOwnership.claim(serverID, for: sceneID)
    }

    /// Explicit "Move Here".
    func moveSurface(for serverID: UUID, to sceneID: String) {
        surfaceOwnership.move(serverID, to: sceneID)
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
        guard protectedDataAvailable else {
            // Keychain reads fail while the device is locked; resuming now
            // would surface a bogus auth failure instead of reattaching tmux.
            deferredResumes["scene:\(sceneID)"] = { [weak self] in
                self?.sceneDidBecomeActive(sceneID, using: modelContext)
            }
            logger.notice("Deferring session resume until protected data is available")
            return
        }
        for id in surfaceOwnership.serversToResume(forActive: sceneID, allServers: Set(viewModels.keys)) {
            viewModels[id]?.applicationDidBecomeActive(using: modelContext)
        }
    }

    func networkDidRestore(using modelContext: ModelContext) {
        guard protectedDataAvailable else {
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

    private var protectedDataAvailable: Bool {
        UIApplication.shared.isProtectedDataAvailable
    }

    func networkPathDidChange() {
        for viewModel in viewModels.values {
            viewModel.networkPathDidChange()
        }
    }

    func applicationWillTerminate() {
        for viewModel in viewModels.values {
            viewModel.disconnect()
        }

        Task {
            await TermexLiveActivityController.shared.end()
        }
        Task.detached(priority: .utility) {
            try? await SSHClient.shared.shutdown()
        }
    }

    func persistedResumeTarget(validServers: [ServerProfile]) -> ResumeTarget? {
        guard let target = SessionResumeStore.load() else { return nil }
        let validIDs = Set(validServers.filter(\.usePersistentTmux).map(\.id))

        guard let normalized = target.retainingOnlyServers(in: validIDs) else {
            resumableServerIDs = []
            SessionResumeStore.clear()
            return nil
        }

        if normalized != target {
            SessionResumeStore.save(normalized)
        }
        resumableServerIDs = normalized.serverIDs
        return normalized
    }

    /// On memory pressure, disconnect the least recently used idle sessions.
    private func handleMemoryWarning() {
        let disconnectedIDs = viewModels.filter { !$0.value.isConnected }.map(\.key)
        for id in disconnectedIDs {
            logger.info("Evicting disconnected session \(id) due to memory pressure")
            viewModels.removeValue(forKey: id)
        }
    }

    private func persistResumableSessionIDs() {
        guard !resumableServerIDs.isEmpty else {
            SessionResumeStore.clear()
            return
        }

        let primaryServerID = resumableServerIDs.last
        if let existingTarget = SessionResumeStore.load(),
           existingTarget.serverIDs == resumableServerIDs,
           existingTarget.primaryServerID == primaryServerID,
           existingTarget.expectsPersistentTmux {
            return
        }

        SessionResumeStore.save(
            ResumeTarget(
                serverIDs: resumableServerIDs,
                primaryServerID: primaryServerID,
                expectsPersistentTmux: true,
                lastUpdatedAt: Date()
            )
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
