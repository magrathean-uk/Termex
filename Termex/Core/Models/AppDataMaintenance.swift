import Foundation
import SwiftData
import os

private let maintenanceLog = Logger(subsystem: "com.magrathean.Termex", category: "AppDataMaintenance")

struct AppDataMaintenanceResult {
    var removedKeyReferences = 0
    var removedCertificateReferences = 0
    var removedWorkplaceServerReferences = 0
    var removedKeyCertificateReferences = 0
    var linkedKeyCertificates = 0
    var failedStaleRunningTransfers = 0
    /// References that look dangling but were kept because iCloud sync may still be
    /// delivering their targets (#40). Not a mutation.
    var deferredDanglingReferences = 0
    var missingLocalSecrets: [MissingLocalSecretReference] = []

    var didMutate: Bool {
        removedKeyReferences > 0
            || removedCertificateReferences > 0
            || removedWorkplaceServerReferences > 0
            || removedKeyCertificateReferences > 0
            || linkedKeyCertificates > 0
            || failedStaleRunningTransfers > 0
    }

    var hasMissingLocalSecrets: Bool {
        !missingLocalSecrets.isEmpty
    }

    var summary: String {
        [
            removedKeyReferences > 0 ? "key refs=\(removedKeyReferences)" : nil,
            removedCertificateReferences > 0 ? "cert refs=\(removedCertificateReferences)" : nil,
            removedWorkplaceServerReferences > 0 ? "workplace refs=\(removedWorkplaceServerReferences)" : nil,
            removedKeyCertificateReferences > 0 ? "key->cert refs=\(removedKeyCertificateReferences)" : nil,
            linkedKeyCertificates > 0 ? "key->cert links=\(linkedKeyCertificates)" : nil,
            failedStaleRunningTransfers > 0 ? "stale transfers=\(failedStaleRunningTransfers)" : nil,
            hasMissingLocalSecrets ? "missing secrets=\(missingLocalSecrets.count)" : nil,
        ]
        .compactMap { $0 }
        .joined(separator: ", ")
    }

    var missingLocalSecretsSummary: String {
        [
            missingLocalSecretsCount(for: .serverPassword) > 0
                ? "server passwords=\(missingLocalSecretsCount(for: .serverPassword))" : nil,
            missingLocalSecretsCount(for: .privateKey) > 0
                ? "private keys=\(missingLocalSecretsCount(for: .privateKey))" : nil,
            missingLocalSecretsCount(for: .keyPassphrase) > 0
                ? "key passphrases=\(missingLocalSecretsCount(for: .keyPassphrase))" : nil,
        ]
        .compactMap { $0 }
        .joined(separator: ", ")
    }

    func missingLocalSecretsCount(for kind: MissingLocalSecretReference.Kind) -> Int {
        missingLocalSecrets.reduce(into: 0) { count, issue in
            if issue.kind == kind {
                count += 1
            }
        }
    }

    func missingLocalSecretsMessage(maxNames: Int = 3) -> String {
        guard hasMissingLocalSecrets else { return "" }

        var names: [String] = []
        for issue in missingLocalSecrets {
            guard !names.contains(issue.recordName) else { continue }
            names.append(issue.recordName)
            if names.count == maxNames {
                break
            }
        }
        var message = "Termex found \(missingLocalSecrets.count) synced credential reference"
        message += missingLocalSecrets.count == 1 ? "" : "s"
        message += " without a matching local secret. Server records were kept, but you will need to re-enter passwords or passphrases, or re-import keys on this device before connecting."

        if !names.isEmpty {
            message += " Affected: \(names.joined(separator: ", "))."
            if missingLocalSecrets.count > maxNames {
                message += " +\(missingLocalSecrets.count - maxNames) more."
            }
        }

        message += " For a key, open Keys and choose it. For a password, edit the server."
        message += " This can happen when server metadata syncs through iCloud while secrets stay device-local."
        return message
    }
}

struct MissingLocalSecretReference: Hashable, Identifiable {
    enum Kind: String, Hashable {
        case serverPassword
        case privateKey
        case keyPassphrase
    }

    let kind: Kind
    let recordID: UUID
    let recordName: String

    var id: String {
        "\(kind.rawValue):\(recordID.uuidString)"
    }
}

/// Decides when the startup repair may remove a reference whose target record is
/// missing from the local store (#40).
///
/// With iCloud sync off the local store is the whole truth, so a missing target is
/// dangling and is removed at once. With sync on, a referring record can arrive
/// before its target during the initial or an in-progress CloudKit import. The same
/// holds after sync was switched off before an import had finished, which the ledger
/// remembers. A dangling reference is then removed only when all of these hold:
/// - `importState` is settled: an import succeeded in this launch and none is running;
/// - the reference was already dangling in an earlier launch (the `ledger`);
/// - that first sighting is at least `minimumAge` old.
/// Until then it is kept and recorded in `ledger`; a reference whose target arrives
/// drops out of the ledger.
struct DanglingReferencePolicy {
    static let defaultMinimumAge: TimeInterval = 24 * 60 * 60
    /// Identifies this process, so a relaunch is a new launch but scene
    /// re-activations within one process are not.
    static let processLaunchID = UUID()

    var syncEnabled: Bool
    var ledger: DanglingReferenceLedger
    var launchID: UUID = DanglingReferencePolicy.processLaunchID
    var now: Date = .now
    var minimumAge: TimeInterval = DanglingReferencePolicy.defaultMinimumAge
    /// CloudKit import activity; the default (nothing seen) removes nothing with sync on.
    var importState: CloudKitImportState = .unknown
    /// False when sync is chosen but this launch opened the store without it: no import can end.
    var storeSyncs = true

    /// Records may be missing here that exist in iCloud, so nothing may be judged unused.
    var storeMayBeIncomplete: Bool {
        (syncEnabled || ledger.hasUnfinishedImport) && !importState.isSettled
    }

    /// Sync counts as on when this process's store was opened with CloudKit or the
    /// persisted setting asks for it (a mid-session toggle applies on relaunch).
    @MainActor
    static var live: DanglingReferencePolicy {
        let syncEnabled = SyncMode.current == .appleCloud
            || TermexModelContainerFactory.launchSyncMode == .appleCloud
        return DanglingReferencePolicy(
            syncEnabled: syncEnabled,
            ledger: .standard,
            importState: CloudKitImportMonitor.shared.state,
            storeSyncs: TermexModelContainerFactory.launchSyncMode == .appleCloud
        )
    }
}

/// Persisted first sightings of dangling references, keyed by a reference string.
struct DanglingReferenceLedger {
    struct Sighting: Codable, Equatable {
        var firstSeen: Date
        var launchID: UUID
    }

    static let defaultsKey = "appDataMaintenance.pendingDanglingReferences"
    static let unfinishedImportKey = "appDataMaintenance.unfinishedCloudImport"
    static var standard: DanglingReferenceLedger { DanglingReferenceLedger(defaults: .standard) }

    let defaults: UserDefaults

    /// Set while iCloud sync is on and no import has settled. It stays set when sync is
    /// switched off, because the store then holds only a part of the records.
    var hasUnfinishedImport: Bool {
        get { defaults.bool(forKey: Self.unfinishedImportKey) }
        nonmutating set {
            if newValue {
                defaults.set(true, forKey: Self.unfinishedImportKey)
            } else {
                defaults.removeObject(forKey: Self.unfinishedImportKey)
            }
        }
    }

    /// An unreadable ledger reads as empty: removal is only delayed, never forced.
    func load() -> [String: Sighting] {
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Sighting].self, from: data)) ?? [:]
    }

    func store(_ sightings: [String: Sighting]) {
        if sightings.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else if let data = try? JSONEncoder().encode(sightings) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

/// One repair run's view of the policy: answers whether each dangling reference may
/// go now and collects the ones kept for the ledger.
private struct DanglingReferenceGate {
    let policy: DanglingReferencePolicy
    private let waits: Bool
    let previous: [String: DanglingReferenceLedger.Sighting]
    private(set) var kept: [String: DanglingReferenceLedger.Sighting] = [:]
    /// Distinct references kept; duplicate record copies share one entry.
    var deferred: Int { kept.count }

    init(policy: DanglingReferencePolicy) {
        self.policy = policy
        if policy.syncEnabled, policy.storeSyncs {
            policy.ledger.hasUnfinishedImport = !policy.importState.isSettled
        }
        waits = policy.syncEnabled || policy.ledger.hasUnfinishedImport
        previous = waits ? policy.ledger.load() : [:]
    }

    mutating func mayRemove(_ reference: String) -> Bool {
        guard waits else { return true }
        let sighting = previous[reference]
            ?? DanglingReferenceLedger.Sighting(firstSeen: policy.now, launchID: policy.launchID)
        if policy.importState.isSettled,
           sighting.launchID != policy.launchID,
           policy.now.timeIntervalSince(sighting.firstSeen) >= policy.minimumAge {
            return true
        }
        kept[reference] = sighting
        return false
    }

    /// Keeps only references still dangling; a store known to be complete clears the ledger.
    func persist() {
        policy.ledger.store(waits ? kept : [:])
    }
}

enum ServerGraphValidator {
    static func createsCycle(serverID: UUID?, selectedJumpHostID: UUID?, in servers: [ServerProfile]) -> Bool {
        guard let selectedJumpHostID else { return false }
        // Synced stores can hold several records with one id, each with its own jump host,
        // so follow every copy: a cycle through any of them counts. The answer does not
        // depend on fetch order.
        var jumpHostIDs: [UUID: Set<UUID>] = [:]
        for server in servers {
            jumpHostIDs[server.id, default: []].formUnion(server.jumpHostID.map { [$0] } ?? [])
        }
        if let serverID {
            jumpHostIDs[serverID] = [selectedJumpHostID]
        }
        var onPath: Set<UUID> = []
        var finished: Set<UUID> = []

        func reachesCycle(from id: UUID) -> Bool {
            if onPath.contains(id) { return true }
            if finished.contains(id) { return false }
            onPath.insert(id)
            defer {
                onPath.remove(id)
                finished.insert(id)
            }
            return jumpHostIDs[id, default: []].contains { reachesCycle(from: $0) }
        }

        return reachesCycle(from: serverID ?? selectedJumpHostID)
    }

    static func validationMessage(serverID: UUID?, selectedJumpHostID: UUID?, in servers: [ServerProfile]) -> String? {
        if let selectedJumpHostID, !servers.contains(where: { $0.id == selectedJumpHostID }) {
            return missingJumpHostMessage
        }
        guard createsCycle(serverID: serverID, selectedJumpHostID: selectedJumpHostID, in: servers) else {
            return nil
        }

        if serverID == nil {
            return "This jump-host chain already contains a cycle. Pick another server or clear the existing cycle first."
        }
        return "This jump-host selection would create a cycle. Choose another server."
    }

    static let missingJumpHostMessage =
        "The saved jump host no longer exists. Choose another one or a direct connection."

    /// Names of the servers that connect through `server` and lose their route when it is
    /// deleted. Empty while another record with the same id remains.
    static func dependentNames(of server: ServerProfile, in servers: [ServerProfile]) -> [String] {
        let others = servers.filter { $0.persistentModelID != server.persistentModelID }
        guard !others.contains(where: { $0.id == server.id }) else { return [] }
        return others.filter { $0.jumpHostID == server.id }.map(\.displayName)
    }

    /// The sentence the deletion dialog adds for those servers, or nil when there are none.
    static func deletionWarning(for server: ServerProfile, in servers: [ServerProfile]) -> String? {
        let names = dependentNames(of: server, in: servers)
        guard !names.isEmpty else { return nil }
        let listed = names.prefix(5).joined(separator: ", ") + (names.count > 5 ? " and \(names.count - 5) more" : "")
        return names.count == 1
            ? "\(listed) connects through this server and will not connect until you choose another route for it."
            : "\(listed) connect through this server and will not connect until you choose another route for them."
    }
}

@MainActor
@discardableResult
func migrateStaleRunningTransfers(in context: ModelContext, excluding liveIDs: Set<UUID> = []) throws -> Int {
    let records = try context.fetch(FetchDescriptor<TransferRecord>())
        .filter { $0.state == .running && !liveIDs.contains($0.id) }
    for record in records {
        record.state = .failed
        record.failureReason = "appTerminated"
        record.finishedAt = .now
    }
    if records.isEmpty == false {
        try context.save()
    }
    return records.count
}

@MainActor
enum AppDataMaintenance {
    /// Secrets of deleted servers and keys that still have to leave the Keychain. The stored
    /// name dates from when only servers used it.
    static let pendingDeletedSecretsKey = "com.magrathean.Termex.pendingDeletedServerSecrets"

    /// Uses a dedicated context so a failed save cannot roll back edits in the UI context.
    @discardableResult
    static func deleteServer(
        _ modelID: PersistentIdentifier,
        in context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        defaults: UserDefaults = .standard,
        beforeFetch: () throws -> Void = {},
        commit: (ModelContext) throws -> Void = { try $0.save() },
        protectedUploadPaths: () -> [String] = { TransferEngineRegistry.shared.protectedUploadPaths },
        uploadStagingRoot: URL = TransferEngine.defaultUploadStagingRoot,
        draftStore: RemoteEditorDraftStore = .live
    ) throws -> Bool {
        context.autosaveEnabled = false
        do {
            try beforeFetch()
            let servers = try context.fetch(FetchDescriptor<ServerProfile>())
            guard let server = servers.first(where: { $0.persistentModelID == modelID }) else {
                throw ServerDeletionError.serverNotFound
            }
            let workplaces = try context.fetch(FetchDescriptor<Workplace>())
            // Fetch before modifying anything so every failure leaves the store intact.
            let transfers = try context.fetch(FetchDescriptor<TransferRecord>())
            _ = try context.fetch(FetchDescriptor<KeyRecord>())
            let serverID = server.id
            let liveUploads = protectedUploadPaths()
            let remaining = servers.filter { $0.persistentModelID != modelID }
            let hasOtherCopy = remaining.contains { $0.id == serverID }
            if !hasOtherCopy {
                // A server that connects through this one keeps the reference. Clearing it would
                // silently turn the route into a direct connection, on every synced device.
                for workplace in workplaces { _ = workplace.removeServerID(serverID) }
                for transfer in transfers where transfer.serverID == serverID.uuidString {
                    context.delete(transfer)
                }
            }
            if let secretID = server.passwordKeychainID {
                var pending = pendingDeletedSecrets(in: defaults)
                pending.insert(secretID)
                defaults.set(Array(pending), forKey: pendingDeletedSecretsKey)
            }
            context.delete(server)
            try commit(context)
            if !hasOtherCopy {
                try? reclaimUploadStaging(in: context, serverID: serverID, liveUploads: liveUploads, root: uploadStagingRoot)
                draftStore.removeAll(serverID: serverID)
            }
            // The pending item was recorded before the save, so it also survives a crash
            // between model commit and the Keychain operation.
            try? retryDeletedServerSecretCleanup(in: context, secureStore: secureStore, defaults: defaults)
            return !hasOtherCopy
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Deletes the pending secrets that no record uses, or only those in `ids`. A secret that
    /// cannot be deleted now stays pending.
    static func retryDeletedServerSecretCleanup(
        in context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        defaults: UserDefaults = .standard,
        only ids: Set<String>? = nil
    ) throws {
        let pending = pendingDeletedSecrets(in: defaults)
        let due = ids.map { pending.intersection($0) } ?? pending
        guard !due.isEmpty else { return }
        let referenced = try referencedSecretIDs(in: context)
        var retry = pending.subtracting(due)
        for id in due where !referenced.contains(id) {
            secureStore.delete(id)
            if secureStore.presenceStatus(id) != .missing { retry.insert(id) }
        }
        defaults.set(Array(retry), forKey: pendingDeletedSecretsKey)
    }

    /// Saves a change that ends the use of `ids`, then deletes those that no record uses any more.
    /// They are noted before the save, so a crash or a Keychain failure in between leaves a
    /// secret to retry and not one that nobody knows about.
    static func commitRemovingSecrets(
        _ ids: Set<String>,
        in context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        defaults: UserDefaults = .standard,
        commit: () throws -> Void
    ) throws {
        let before = pendingDeletedSecrets(in: defaults)
        if !ids.isEmpty { defaults.set(Array(before.union(ids)), forKey: pendingDeletedSecretsKey) }
        do {
            try commit()
        } catch {
            if !ids.isEmpty { defaults.set(Array(before), forKey: pendingDeletedSecretsKey) }
            throw error
        }
        try? retryDeletedServerSecretCleanup(in: context, secureStore: secureStore, defaults: defaults, only: ids)
    }

    /// Every secret that a stored record names, including keys that a server lists although
    /// their own record is not here.
    static func referencedSecretIDs(in context: ModelContext) throws -> Set<String> {
        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        var referenced = SecretInventory.catalog(servers: servers, keys: keys).ownedSecretIDs
        for server in servers { referenced.formUnion(server.preferredKeyIDs) }
        return referenced
    }

    private static func pendingDeletedSecrets(in defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: pendingDeletedSecretsKey) ?? [])
    }

    enum ServerDeletionError: LocalizedError {
        case serverNotFound
        var errorDescription: String? { "The server could not be found. Refresh the list and try again." }
    }

    @discardableResult
    static func deleteTransferRecords(for serverID: UUID, in context: ModelContext, protectedUploadPaths: () -> [String] = { TransferEngineRegistry.shared.protectedUploadPaths }) throws -> Int {
        let id = serverID.uuidString
        let records = try context.fetch(FetchDescriptor<TransferRecord>(
            predicate: #Predicate { $0.serverID == id }
        ))
        let liveUploads = protectedUploadPaths()
        for record in records {
            context.delete(record)
        }
        if !records.isEmpty {
            try context.save()
            try? reclaimUploadStaging(in: context, serverID: serverID, liveUploads: liveUploads)
        }
        return records.count
    }

    /// Reclaim only UUID-named directories created by upload staging. Every
    /// persisted path remains protected, including failed and retryable uploads.
    private static func reclaimUploadStaging(
        in context: ModelContext,
        serverID: UUID? = nil,
        liveUploads: [String],
        root: URL = TransferEngine.defaultUploadStagingRoot
    ) throws {
        let fileManager = FileManager.default
        guard isRealDirectory(root, fileManager: fileManager) else { return }
        // Preserve both committed rows and any pending inserts in the caller's
        // context. A pending deletion is not permission to remove its file.
        let persistedContext = ModelContext(context.container)
        let records = try context.fetch(FetchDescriptor<TransferRecord>())
            + persistedContext.fetch(FetchDescriptor<TransferRecord>())
        let paths = (records.flatMap { [$0.localPath, $0.temporaryPath].compactMap { $0 } } + liveUploads)
            .filter { $0.hasPrefix("/") }
            // A saved path can still name the app container of an earlier installation.
            .map { URL(fileURLWithPath: AppContainerPath.current($0)).standardizedFileURL.path }
        let servers = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        for server in servers {
            guard let id = UUID(uuidString: server.lastPathComponent),
                  serverID == nil || serverID == id,
                  isRealDirectory(server, fileManager: fileManager) else { continue }
            do {
                let stagingDirectories = try fileManager.contentsOfDirectory(at: server, includingPropertiesForKeys: nil)
                for directory in stagingDirectories {
                    guard UUID(uuidString: directory.lastPathComponent) != nil,
                          isRealDirectory(directory, fileManager: fileManager) else { continue }
                    let directoryPath = directory.standardizedFileURL.path
                    guard !paths.contains(where: { $0 == directoryPath || $0.hasPrefix(directoryPath + "/") }) else { continue }
                    do {
                        // Removing a non-empty directory can partially delete its
                        // contents before failing to unlink it from its parent.
                        guard fileManager.isWritableFile(atPath: server.path) else { continue }
                        try fileManager.removeItem(at: directory)
                    } catch {
                        maintenanceLog.error("Could not reclaim an upload staging directory: \(error.localizedDescription, privacy: .private)")
                    }
                }
                if try fileManager.contentsOfDirectory(atPath: server.path).isEmpty {
                    try fileManager.removeItem(at: server)
                }
            } catch {
                maintenanceLog.error("Could not inspect upload staging: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    private static func isRealDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
    }

    static func repairDanglingReferences(
        in context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        policy: DanglingReferencePolicy = .live,
        protectedUploadPaths: () -> [String] = { TransferEngineRegistry.shared.protectedUploadPaths },
        liveTransferIDs: () -> Set<UUID> = { Set(TransferEngineRegistry.shared.runningTransfers.map(\.id)) },
        uploadStagingRoot: URL = TransferEngine.defaultUploadStagingRoot,
        draftStore: RemoteEditorDraftStore = .live
    ) throws -> AppDataMaintenanceResult {
        var result = AppDataMaintenanceResult()
        var gate = DanglingReferenceGate(policy: policy)
        secureStore.migrateLegacyFiles()
        // A record that an engine runs right now is not left over from an earlier launch.
        result.failedStaleRunningTransfers = try migrateStaleRunningTransfers(in: context, excluding: liveTransferIDs())

        // Transfer records are local to this device, independent of CloudKit imports.
        try? reclaimUploadStaging(in: context, liveUploads: protectedUploadPaths(), root: uploadStagingRoot)
        // Unsaved text of remote files must not stay when Files is never opened again.
        draftStore.removeExpired()

        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        let certificates = try context.fetch(FetchDescriptor<CertificateRecord>())
        let workplaces = try context.fetch(FetchDescriptor<Workplace>())

        let validServerIDs = Set(servers.map(\.id))
        let validKeyIDs = Set(keys.map(\.keychainID))
        let validCertificateIDs = Set(certificates.map(\.id))

        // A dangling id the gate keeps for now joins the record's allowed set, so the
        // filters below leave it in place.
        func allowed<ID: Hashable>(_ ids: [ID], valid: Set<ID>, reference: (ID) -> String) -> Set<ID> {
            var allowed = valid
            for id in ids where !valid.contains(id) && !gate.mayRemove(reference(id)) {
                allowed.insert(id)
            }
            return allowed
        }

        for key in keys {
            let existing = key.certificateIDs
            let keep = allowed(existing, valid: validCertificateIDs) { "key-cert:\(key.id)>\($0)" }
            let filtered = existing.filter { keep.contains($0) }
            let removed = existing.count - filtered.count
            if removed > 0 {
                key.certificateIDs = filtered
                result.removedKeyCertificateReferences += removed
            }
        }
        // Only adds links between records that are both here, so sync need not have settled.
        result.linkedKeyCertificates = CertificateLinks.attach(certificates, to: keys)

        func prune<ID: Hashable>(
            _ existing: [ID], valid: Set<ID>, reference: (ID) -> String, assign: ([ID]) -> Void
        ) -> Int {
            let keep = allowed(existing, valid: valid, reference: reference)
            let filtered = existing.filter { keep.contains($0) }
            let removed = existing.count - filtered.count
            if removed > 0 { assign(filtered) }
            return removed
        }

        for server in servers {
            result.removedKeyReferences += prune(
                server.preferredKeyIDs, valid: validKeyIDs,
                reference: { "server-key:\(server.id)>\($0)" },
                assign: { server.preferredKeyIDs = $0 }
            )
            result.removedCertificateReferences += prune(
                server.preferredCertificateIDs, valid: validCertificateIDs,
                reference: { "server-cert:\(server.id)>\($0)" },
                assign: { server.preferredCertificateIDs = $0 }
            )
            // A jump host that is missing or part of a loop stays as it is: connecting then says
            // so. Clearing it would turn the route into a direct connection without asking.
        }

        for workplace in workplaces {
            result.removedWorkplaceServerReferences += prune(
                workplace.serverIDs, valid: validServerIDs,
                reference: { "workplace:\(workplace.id)>\($0)" },
                assign: { workplace.serverIDs = $0 }
            )
        }
        result.deferredDanglingReferences = gate.deferred

        result.missingLocalSecrets = SecretInventory.catalog(
            servers: servers,
            keys: keys
        ).missingLocalSecretReferences(secureStore: secureStore)

        if result.didMutate {
            try context.save()
            maintenanceLog.info("Repaired persisted app data: \(result.summary, privacy: .public)")
        }
        // After the save: if it throws, the old ledger stays and the removal is retried.
        gate.persist()
        if result.deferredDanglingReferences > 0 {
            maintenanceLog.info(
                "Kept \(result.deferredDanglingReferences, privacy: .public) dangling references while iCloud sync settles"
            )
        }

        if result.hasMissingLocalSecrets {
            maintenanceLog.warning("Detected device-local secret gaps: \(result.missingLocalSecretsSummary, privacy: .public)")
        }

        return result
    }
}
