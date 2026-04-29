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
    var refreshSubscriptionStatus: () async -> Void

    static func live(subscriptionManager: SubscriptionManager) -> Self {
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
            setDemoModeEnabled: { subscriptionManager.isDemoMode = $0 },
            refreshSubscriptionStatus: { await subscriptionManager.updateSubscriptionStatus() }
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

        for id in secureIDs {
            secureStore.delete(id)
        }
        deleteAllSecureItems()

        for item in servers { modelContext.delete(item) }
        for item in keys { modelContext.delete(item) }
        for item in certificates { modelContext.delete(item) }
        for item in knownHosts { modelContext.delete(item) }
        for item in workplaces { modelContext.delete(item) }
        for item in snippets { modelContext.delete(item) }
        try modelContext.save()

        clearConfigBookmark()

        if let bundleID = bundleIdentifier() {
            defaults.removePersistentDomain(bundleID)
            defaults.synchronize()
        }

        resetSettings()
        defaults.setBool(false, "hasCompletedOnboarding")
        defaults.setBool(false, SubscriptionManager.demoModeDefaultsKey)
        defaults.setBool(false, SubscriptionManager.legacyDemoModeDefaultsKey)
        setAppLockEnabled(false)
        await refreshSubscriptionStatus()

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
