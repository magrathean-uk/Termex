import Foundation
import SwiftData

enum SyncMode: String, CaseIterable, Identifiable {
    case localOnly
    case appleCloud

    static let defaultsKey = "syncMode"
    static var defaultMode: SyncMode {
        .localOnly
    }

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .localOnly:
            return "Local Only"
        case .appleCloud:
            return "Apple-only Sync"
        }
    }

    var detail: String {
        switch self {
        case .localOnly:
            return "Keep server metadata on this device and disable iCloud sync."
        case .appleCloud:
            return "Sync servers, certificates, public key details, workplaces, snippets, startup commands and environment variables through iCloud. Passwords, private keys, and passphrases stay on this device. Do not keep secrets in snippets, startup commands or environment variables."
        }
    }

    var cloudKitDatabase: ModelConfiguration.CloudKitDatabase {
        switch self {
        case .localOnly:
            return .none
        case .appleCloud:
            return .automatic
        }
    }

    /// The mode to open the store with.
    static var current: SyncMode { current(in: .standard) }

    static func current(in defaults: UserDefaults) -> SyncMode {
        // The samples of Demo Mode must not reach the user's other devices. The saved choice stays.
        guard !AppModeManager.isDemoModeEnabled(in: defaults) else { return .localOnly }

        if let rawValue = defaults.string(forKey: defaultsKey),
           let mode = SyncMode(rawValue: rawValue) {
            return mode
        }

        let mode = defaultMode
        defaults.set(mode.rawValue, forKey: defaultsKey)
        return mode
    }
}
