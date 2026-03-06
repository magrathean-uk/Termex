import Combine
import Foundation
import SwiftData
import SwiftUI

/// Manages long-lived terminal sessions so they survive navigation stack pushes/pops.
@MainActor
final class SessionStore: ObservableObject {
    static let shared = SessionStore()
    private static let retainedSessionsKey = "retainedSessionServerIDs"

    /// Server IDs that currently have an active, connected session.
    @Published private(set) var connectedServerIDs: Set<UUID> = []
    @Published private(set) var retainedServerIDs: Set<UUID> = []

    private var viewModels: [UUID: TerminalSessionViewModel] = [:]
    private var cancellables: [UUID: AnyCancellable] = [:]

    private init() {
        retainedServerIDs = Self.loadRetainedServerIDs()
    }

    /// Returns the existing ViewModel for the server, or creates a new one.
    func viewModel(for server: ServerProfile) -> TerminalSessionViewModel {
        if let existing = viewModels[server.id] {
            return existing
        }
        let vm = TerminalSessionViewModel(server: server)
        viewModels[server.id] = vm
        retainedServerIDs.insert(server.id)
        persistRetainedServerIDs()
        // Observe connection status changes
        cancellables[server.id] = vm.$isConnected
            .sink { [weak self] connected in
                guard let self else { return }
                if connected {
                    self.connectedServerIDs.insert(server.id)
                } else {
                    self.connectedServerIDs.remove(server.id)
                }
            }
        return vm
    }

    /// Disconnects and removes the session for the given server.
    func remove(serverID: UUID) {
        viewModels[serverID]?.disconnect()
        viewModels.removeValue(forKey: serverID)
        cancellables.removeValue(forKey: serverID)
        connectedServerIDs.remove(serverID)
        retainedServerIDs.remove(serverID)
        persistRetainedServerIDs()
    }

    func isConnected(serverID: UUID) -> Bool {
        connectedServerIDs.contains(serverID)
    }

    func hasRetainedSession(serverID: UUID) -> Bool {
        retainedServerIDs.contains(serverID)
    }

    func restorePersistedSessions(from servers: [ServerProfile], using modelContext: ModelContext) {
        guard !retainedServerIDs.isEmpty else { return }
        let lookup = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0) })
        var restoredIDs: Set<UUID> = []
        for id in retainedServerIDs {
            guard let server = lookup[id] else { continue }
            let viewModel = viewModel(for: server)
            restoredIDs.insert(id)
            viewModel.markForRestoration()
            viewModel.connect(using: modelContext)
        }
        if restoredIDs != retainedServerIDs {
            retainedServerIDs = restoredIDs
            persistRetainedServerIDs()
        }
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

    private func persistRetainedServerIDs() {
        let raw = retainedServerIDs.map(\.uuidString).sorted().joined(separator: ",")
        UserDefaults.standard.set(raw, forKey: Self.retainedSessionsKey)
    }

    private static func loadRetainedServerIDs() -> Set<UUID> {
        let raw = UserDefaults.standard.string(forKey: retainedSessionsKey) ?? ""
        let ids = raw
            .split(separator: ",")
            .compactMap { UUID(uuidString: String($0)) }
        return Set(ids)
    }
}
