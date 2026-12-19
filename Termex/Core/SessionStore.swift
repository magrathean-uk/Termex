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
    private var serverOrder: [UUID] = []
    private var resumableServerIDs: [UUID]
    private var deferredResume: (() -> Void)?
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
                guard let self, let resume = self.deferredResume else { return }
                self.deferredResume = nil
                resume()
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

    /// Returns the existing ViewModel for the server, or creates a new one.
    /// Returns nil if the session limit has been reached.
    func viewModel(for server: ServerProfile) -> TerminalSessionViewModel? {
        if let existing = viewModels[server.id] {
            return existing
        }
        guard viewModels.count < Self.maxSessions else {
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
        connectedServerIDs.removeAll()
        serverOrder.removeAll()
        resumableServerIDs.removeAll()
        RootRoutePersistence.clear()
        persistResumableSessionIDs()
    }

    func isConnected(serverID: UUID) -> Bool {
        connectedServerIDs.contains(serverID)
    }

    /// Real connection phase of the in-memory session, or nil when the server has no session.
    func connectionPhase(serverID: UUID) -> ConnectionPhase? {
        viewModels[serverID]?.connectionPhase
    }

    func applicationDidEnterBackground() {
        for viewModel in viewModels.values {
            viewModel.applicationDidEnterBackground()
        }
    }

    func applicationDidBecomeActive(using modelContext: ModelContext) {
        guard protectedDataAvailable else {
            // Keychain reads fail while the device is locked; resuming now
            // would surface a bogus auth failure instead of reattaching tmux.
            deferredResume = { [weak self] in
                self?.applicationDidBecomeActive(using: modelContext)
            }
            logger.notice("Deferring session resume until protected data is available")
            return
        }
        for viewModel in viewModels.values {
            viewModel.applicationDidBecomeActive(using: modelContext)
        }
    }

    func networkDidRestore(using modelContext: ModelContext) {
        guard protectedDataAvailable else {
            deferredResume = { [weak self] in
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
