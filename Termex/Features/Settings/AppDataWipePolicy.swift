import Foundation
import Observation
import os
import SSHCore
import SwiftData

struct AppDataWipeResult: Equatable {
    var deletedServers: Int
    var deletedKeys: Int
    var deletedCertificates: Int
    var deletedKnownHosts: Int
    var deletedWorkplaces: Int
    var deletedSnippets: Int
    var deletedTransfers: Int
    var deletedSessionLogs: Int
    var deletedSecureIDCount: Int
    var removedAllSecrets: Bool
    var removedAllFiles: Bool

    var deletedRecordCount: Int {
        deletedServers
            + deletedKeys
            + deletedCertificates
            + deletedKnownHosts
            + deletedWorkplaces
            + deletedSnippets
            + deletedTransfers
            + deletedSessionLogs
    }

    var message: String {
        var message = "Deleted \(deletedRecordCount) records and cleared \(deletedSecureIDCount) secure references."
        if !removedAllSecrets {
            message += " Some saved passwords or keys could not be removed from this device. Termex tries again when you next open it. Wipe again if you want to be sure."
        }
        if !removedAllFiles {
            message += " Some files, such as temporary files or the imported SSH config, could not be removed. Restart Termex, then wipe again to remove them."
        }
        return message
    }
}

/// Carries the result of a wipe to the root view, because the wipe replaces the screen that
/// started it with the first onboarding screen.
@MainActor @Observable
final class AppDataWipeNotice {
    static let shared = AppDataWipeNotice()
    var message: String?
}

enum AppDataWipeError: LocalizedError {
    case transferStillStopping

    var errorDescription: String? {
        switch self {
        case .transferStillStopping:
            return "A file transfer is still stopping. Your transfers were cancelled, but nothing was deleted. Wait a moment, then try again."
        }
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
    var stopTransfers: @MainActor () async throws -> Void
    /// Returns false when something could not be removed.
    var removeLocalFiles: () -> Bool
    var save: (ModelContext) throws -> Void = { try $0.save() }
    /// The secrets still in the Keychain after the wipe, or nil when it cannot be asked.
    var remainingSecureIDs: () -> Set<String>? = { [] }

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
            setDemoModeEnabled: { appModeManager.isDemoMode = $0 },
            stopTransfers: { try await Self.stopTransfers(in: .shared) },
            removeLocalFiles: {
                let removedFiles = Self.removeLocalFiles()
                do {
                    try DiagnosticsArchiveBuilder.clearStoredDiagnostics()
                    return removedFiles
                } catch {
                    Log.general.error("Failed to clear diagnostics: \(error.localizedDescription, privacy: .private)")
                    return false
                }
            },
            remainingSecureIDs: { (try? LocalSecureStore.storedItems()).map { Set($0.map(\.id)) } }
        )
    }

    /// Cancels every transfer, waits for its worker to end and drops the records
    /// and logins the engines hold, so nothing writes a file or reads a deleted
    /// record after the wipe.
    static func stopTransfers(in registry: TransferEngineRegistry, timeout: Duration = .seconds(10)) async throws {
        let engines = registry.engineList
        for engine in engines {
            // Cancel All leaves paused transfers alone.
            for record in engine.active {
                engine.cancel(recordID: record.id)
            }
            engine.cancelAll()
            // With nothing queued, the new worker only waits for the stopped one.
            engine.startQueuedTransfers()
        }
        let deadline = ContinuousClock.now + timeout
        while engines.contains(where: { $0.isWorkerRunning }) {
            guard ContinuousClock.now < deadline else { throw AppDataWipeError.transferStillStopping }
            try await Task.sleep(for: .milliseconds(50))
        }
        // Every worker has ended, so this only drops the records and the logins.
        await registry.stopAndRemoveAllEngines()
    }

    /// Removes what Termex keeps on disk outside its stores. Finished downloads
    /// are the user's own files and stay. `downloads` starts with the present
    /// folder, as in `TransferEngine.defaultDownloadRoots`.
    static func removeLocalFiles(
        applicationSupport: URL = .applicationSupportDirectory,
        caches: URL = .cachesDirectory,
        temporary: URL = .temporaryDirectory,
        downloads: [URL] = TransferEngine.defaultDownloadRoots
    ) -> Bool {
        let fileManager = FileManager.default
        var items = [
            applicationSupport.appendingPathComponent("UploadStaging"),
            applicationSupport.appendingPathComponent("DownloadStaging"),
            applicationSupport.appendingPathComponent(RemoteEditorDraftStore.folderName),
            applicationSupport.appendingPathComponent("TermexServerArchives"),
            applicationSupport.appendingPathComponent("TermexDemoServer"),
            // Gone already, unless the config could not be removed.
            applicationSupport.appendingPathComponent(ConfigStore.importedDirectoryName),
            caches.appendingPathComponent("RemoteFileCache"),
            caches.appendingPathComponent("TermexServerArchives"),
            caches.appendingPathComponent("TermexExports"),
            temporary.appendingPathComponent("TermexExports"),
        ] + EarlierStoreTakeover.leftovers(in: applicationSupport)
        // Nothing is staged in the present downloads folder, so all of it is the user's.
        // Earlier versions kept partial files, named with an identifier, in the others.
        for folder in downloads.dropFirst() {
            let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
            items += names.filter { TransferEngine.temporaryID(in: $0) != nil }.map { folder.appendingPathComponent($0) }
        }
        var removedAll = true
        for item in items where fileManager.fileExists(atPath: item.path) {
            do {
                try fileManager.removeItem(at: item)
            } catch {
                removedAll = false
                Log.general.error("Failed to remove local files: \(error.localizedDescription, privacy: .private)")
            }
        }
        return removedAll
    }

    func wipeAllAppData(in modelContext: ModelContext) async throws -> AppDataWipeResult {
        // Before demo mode ends: a demo transfer must never go on to a real connection.
        try await stopTransfers()

        setDemoModeEnabled(false)
        clearKeyUnlockCache()
        clearSessionStore()

        let servers = try modelContext.fetch(FetchDescriptor<ServerProfile>())
        let keys = try modelContext.fetch(FetchDescriptor<KeyRecord>())
        let certificates = try modelContext.fetch(FetchDescriptor<CertificateRecord>())
        let knownHosts = try modelContext.fetch(FetchDescriptor<KnownHostRecord>())
        let workplaces = try modelContext.fetch(FetchDescriptor<Workplace>())
        let snippets = try modelContext.fetch(FetchDescriptor<Snippet>())
        let transfers = try modelContext.fetch(FetchDescriptor<TransferRecord>())
        let sessionLogs = try modelContext.fetch(FetchDescriptor<SessionLogEntry>())

        let secureIDs = SecretInventory.catalog(servers: servers, keys: keys).ownedSecretIDs

        for item in servers { modelContext.delete(item) }
        for item in keys { modelContext.delete(item) }
        for item in certificates { modelContext.delete(item) }
        for item in knownHosts { modelContext.delete(item) }
        for item in workplaces { modelContext.delete(item) }
        for item in snippets { modelContext.delete(item) }
        for item in transfers { modelContext.delete(item) }
        for item in sessionLogs { modelContext.delete(item) }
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
        let remaining = remainingSecureIDs()
        let keptSecureIDs = remaining ?? secureIDs

        clearConfigBookmark()
        let removedAllFiles = removeLocalFiles()

        if let bundleID = bundleIdentifier() {
            defaults.removePersistentDomain(bundleID)
            defaults.synchronize()
        }

        resetSettings()
        defaults.setBool(false, "hasCompletedOnboarding")
        defaults.setBool(false, AppModeManager.demoModeDefaultsKey)
        defaults.setBool(false, AppModeManager.legacyDemoModeDefaultsKey)
        setAppLockEnabled(false)
        // Written after the settings were cleared. Only secrets of records: the user may store
        // another secret, such as the Tailnet token, again under the same name before the retry.
        let retry = keptSecureIDs.filter { secureIDs.contains($0) || UUID(uuidString: $0) != nil }
        if !retry.isEmpty {
            defaults.setStringArray(Array(retry), AppDataMaintenance.pendingDeletedSecretsKey)
        }
        return AppDataWipeResult(
            deletedServers: servers.count,
            deletedKeys: keys.count,
            deletedCertificates: certificates.count,
            deletedKnownHosts: knownHosts.count,
            deletedWorkplaces: workplaces.count,
            deletedSnippets: snippets.count,
            deletedTransfers: transfers.count,
            deletedSessionLogs: sessionLogs.count,
            deletedSecureIDCount: secureIDs.subtracting(keptSecureIDs).count,
            removedAllSecrets: remaining?.isEmpty == true,
            removedAllFiles: removedAllFiles
        )
    }
}
