import Foundation
import Observation

/// Stores demo mode and applies its network isolation policy.
@MainActor
@Observable
final class AppModeManager {
    static let shared = AppModeManager()
    nonisolated static let demoModeDefaultsKey = "com.magrathean.TermexApp.demoMode"
    nonisolated static let legacyDemoModeDefaultsKey = "com.magrathean.Termex.demoMode"

    var isDemoMode = false {
        didSet {
            UserDefaults.standard.set(isDemoMode, forKey: Self.demoModeDefaultsKey)
            syncSSHConnectionPolicy()
        }
    }

    init() {
        isDemoMode = Self.isDemoModeEnabled()
        syncSSHConnectionPolicy()
    }

    private func syncSSHConnectionPolicy() {
        let allowsConnections = !isDemoMode
        Task { await SSHTransportAdapter.live.setNetworkPolicy(allowsConnections) }
    }

    /// Why Demo Mode cannot start now, or nil. It switches every live connection off, so nothing
    /// that is running may end without the user's doing.
    nonisolated static func demoModeBlocker(hasSessions: Bool, hasTransfers: Bool, isSyncing: Bool) -> String? {
        if hasSessions {
            return "Demo Mode switches live connections off. Disconnect your sessions first."
        }
        if hasTransfers {
            return "Demo Mode switches live connections off. Wait for your transfers to finish, or cancel them first."
        }
        if isSyncing {
            return "Turn off Sync with iCloud and restart Termex first, so that the samples do not reach your other devices."
        }
        return nil
    }

    nonisolated static func isDemoModeEnabled(in defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: demoModeDefaultsKey) != nil {
            return defaults.bool(forKey: demoModeDefaultsKey)
        }
        return defaults.bool(forKey: legacyDemoModeDefaultsKey)
    }
}
