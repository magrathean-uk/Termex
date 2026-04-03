import Foundation
import SwiftData
import SwiftUI
import os

/// Manages long-lived terminal sessions so they survive navigation stack pushes/pops.
/// Sessions are held in memory only — they are NOT persisted across app launches.
@MainActor @Observable
final class SessionStore {
    static let shared = SessionStore()

    static let maxSessions = 10

    /// Server IDs that currently have an active, connected session.
    private(set) var connectedServerIDs: Set<UUID> = []

    private var viewModels: [UUID: TerminalSessionViewModel] = [:]
    private let logger = Logger(subsystem: "com.magrathean.Termex", category: "SessionStore")

    private init() {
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
    }

    var sessionCount: Int { viewModels.count }

    /// Called by TerminalSessionViewModel when its connection state changes.
    func updateConnectionStatus(for serverID: UUID, connected: Bool) {
        if connected {
            connectedServerIDs.insert(serverID)
        } else {
            connectedServerIDs.remove(serverID)
        }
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
        return vm
    }

    /// Disconnects and removes the session for the given server.
    func remove(serverID: UUID) {
        viewModels[serverID]?.disconnect()
        viewModels.removeValue(forKey: serverID)
        connectedServerIDs.remove(serverID)
    }

    /// Disconnects and removes all sessions in the store.
    func removeAll() {
        for viewModel in viewModels.values {
            viewModel.disconnect()
        }
        viewModels.removeAll()
        connectedServerIDs.removeAll()
    }

    func isConnected(serverID: UUID) -> Bool {
        connectedServerIDs.contains(serverID)
    }

    func applicationDidEnterBackground() {
        for viewModel in viewModels.values {
            viewModel.applicationDidEnterBackground()
        }
    }

    func applicationDidBecomeActive(using modelContext: ModelContext) {
        for viewModel in viewModels.values {
            viewModel.applicationDidBecomeActive(using: modelContext)
        }
    }

    /// On memory pressure, disconnect the least recently used idle sessions.
    private func handleMemoryWarning() {
        let disconnectedIDs = viewModels.filter { !$0.value.isConnected }.map(\.key)
        for id in disconnectedIDs {
            logger.info("Evicting disconnected session \(id) due to memory pressure")
            viewModels.removeValue(forKey: id)
        }
    }
}
