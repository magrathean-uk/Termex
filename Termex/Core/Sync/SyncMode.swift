import Foundation
import SwiftData

enum SyncMode: String, CaseIterable, Identifiable {
    case localOnly
    case appleCloud

    static let defaultsKey = "syncMode"
    static var defaultMode: SyncMode {
        UserDefaults.standard.object(forKey: "hasCompletedOnboarding") == nil ? .localOnly : .appleCloud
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
            return "Sync server metadata through iCloud. Passwords, private keys, and passphrases stay on this device."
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

    static var current: SyncMode {
        let defaults = UserDefaults.standard
        if let rawValue = defaults.string(forKey: defaultsKey),
           let mode = SyncMode(rawValue: rawValue) {
            return mode
        }

        let mode = defaultMode
        defaults.set(mode.rawValue, forKey: defaultsKey)
        return mode
    }
}
