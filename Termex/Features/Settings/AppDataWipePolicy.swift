import Foundation
import SwiftData

struct AppDataWipeResult: Equatable {
    var deletedServers: Int
    var deletedKeys: Int
    var deletedCertificates: Int
    var deletedKnownHosts: Int
    var deletedWorkplaces: Int
    var deletedSnippets: Int
    var deletedSecureIDCount: Int

    var deletedRecordCount: Int {
        deletedServers
            + deletedKeys
            + deletedCertificates
            + deletedKnownHosts
            + deletedWorkplaces
            + deletedSnippets
    }

    var message: String {
        "Deleted \(deletedRecordCount) records and cleared \(deletedSecureIDCount) secure references."
    }
}

@MainActor
struct AppDataWipePolicy {
    var secureStore: SecureStoreAdapter
    var deleteAllSecureItems: () -> Void
    var defaults: DefaultsAdapter
    var bundleIdentifier: () -> String?
    var clearConfigBookmark: () -> Void
    var clearKeyUnlockCache: () -> Void
    var clearSessionStore: () -> Void
    var resetSettings: () -> Void
    var setAppLockEnabled: (Bool) -> Void
    var setDemoModeEnabled: (Bool) -> Void
    var save: (ModelContext) throws -> Void = { try $0.save() }

    static func live(appModeManager: AppModeManager) -> Self {
        Self(
            secureStore: .live,
            deleteAllSecureItems: { LocalSecureStore.deleteAll() },
            defaults: .live,
            bundleIdentifier: { Bundle.main.bundleIdentifier },
            clearConfigBookmark: { ConfigStore.clearBookmark() },
            clearKeyUnlockCache: { KeyUnlockCache.shared.clearAll() },
            clearSessionStore: { SessionStore.shared.removeAll() },
            resetSettings: { AppSettings.shared.resetToDefaults() },
            setAppLockEnabled: { AppLockCoordinator.shared.isEnabled = $0 },
            setDemoModeEnabled: { appModeManager.isDemoMode = $0 }
        )
    }

    func wipeAllAppData(in modelContext: ModelContext) async throws -> AppDataWipeResult {
        setDemoModeEnabled(false)
        clearKeyUnlockCache()
        clearSessionStore()

        let servers = try modelContext.fetch(FetchDescriptor<ServerProfile>())
        let keys = try modelContext.fetch(FetchDescriptor<KeyRecord>())
        let certificates = try modelContext.fetch(FetchDescriptor<CertificateRecord>())
        let knownHosts = try modelContext.fetch(FetchDescriptor<KnownHostRecord>())
        let workplaces = try modelContext.fetch(FetchDescriptor<Workplace>())
        let snippets = try modelContext.fetch(FetchDescriptor<Snippet>())

        let secureIDs = SecretInventory.catalog(servers: servers, keys: keys).ownedSecretIDs

        for item in servers { modelContext.delete(item) }
        for item in keys { modelContext.delete(item) }
        for item in certificates { modelContext.delete(item) }
        for item in knownHosts { modelContext.delete(item) }
        for item in workplaces { modelContext.delete(item) }
        for item in snippets { modelContext.delete(item) }
        // Secrets go only after the records that own them are gone: a failed
        // save must not leave records pointing at deleted secrets.
        do {
            try save(modelContext)
        } catch {
            modelContext.rollback()
            throw error
        }

        for id in secureIDs {
            secureStore.delete(id)
        }
        deleteAllSecureItems()

        clearConfigBookmark()

        if let bundleID = bundleIdentifier() {
            defaults.removePersistentDomain(bundleID)
            defaults.synchronize()
        }

        resetSettings()
        defaults.setBool(false, "hasCompletedOnboarding")
        defaults.setBool(false, AppModeManager.demoModeDefaultsKey)
        defaults.setBool(false, AppModeManager.legacyDemoModeDefaultsKey)
        setAppLockEnabled(false)
        return AppDataWipeResult(
            deletedServers: servers.count,
            deletedKeys: keys.count,
            deletedCertificates: certificates.count,
            deletedKnownHosts: knownHosts.count,
            deletedWorkplaces: workplaces.count,
            deletedSnippets: snippets.count,
            deletedSecureIDCount: secureIDs.count
        )
    }
}
