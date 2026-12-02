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

    nonisolated static func isDemoModeEnabled(in defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: demoModeDefaultsKey) != nil {
            return defaults.bool(forKey: demoModeDefaultsKey)
        }
        return defaults.bool(forKey: legacyDemoModeDefaultsKey)
    }
}
