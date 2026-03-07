import Combine
import Foundation
import SwiftData
import SwiftUI

/// Manages long-lived terminal sessions so they survive navigation stack pushes/pops.
/// Sessions are held in memory only — they are NOT persisted across app launches.
@MainActor
final class SessionStore: ObservableObject {
    static let shared = SessionStore()

    /// Server IDs that currently have an active, connected session.
    @Published private(set) var connectedServerIDs: Set<UUID> = []

    private var viewModels: [UUID: TerminalSessionViewModel] = [:]
    private var cancellables: [UUID: AnyCancellable] = [:]

    private init() {
        // Clear any leftover restoration data from older app versions
        UserDefaults.standard.removeObject(forKey: "retainedSessionServerIDs")
    }

    /// Returns the existing ViewModel for the server, or creates a new one.
    func viewModel(for server: ServerProfile) -> TerminalSessionViewModel {
        if let existing = viewModels[server.id] {
            return existing
        }
        let vm = TerminalSessionViewModel(server: server)
        viewModels[server.id] = vm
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
}
