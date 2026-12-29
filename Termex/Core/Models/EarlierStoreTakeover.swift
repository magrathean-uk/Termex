import Foundation
import SwiftData

/// Brings back what earlier versions saved in files that the present one does not open:
///
/// - `default.store` held everything up to 3.0.0 build 9.
/// - `SyncedData.store` also held the trusted hosts in 3.0.0 builds 10 to 12.
///
/// The Keychain entries kept their service and names, so a record with its old
/// identifiers finds its secrets again. The old file is only ever copied. Records are
/// matched by identifier, a present record is never changed, and completion is noted
/// after the save, so a run that stops half way can be repeated.
struct EarlierStoreTakeover {
    struct Summary: Equatable {
        var servers = 0
        var keys = 0
        var certificates = 0
        var workplaces = 0
        var snippets = 0
        var trustedHosts = 0

        var isEmpty: Bool { self == Summary() }
    }

    enum TakeoverError: Error, LocalizedError {
        case triedTooOften
        /// The present version must not open the store yet, because it would drop the only trusted hosts.
        case notSetAside(any Error)

        var errorDescription: String? {
            switch self {
            case .triedTooOften:
                return nil
            case let .notSetAside(error):
                return "Termex could not copy the data of an earlier version, so it has not changed it. "
                    + "Free some storage space and try again. (\(error.localizedDescription))"
            }
        }
    }

    private enum Source: String {
        case defaultStore = "default"
        case trustedHosts = "SyncedData"
    }

    /// Records of the present types that are in no context yet.
    private struct Records {
        var servers: [ServerProfile] = []
        var keys: [KeyRecord] = []
        var certificates: [CertificateRecord] = []
        var workplaces: [Workplace] = []
        var snippets: [Snippet] = []
        var trustedHosts: [KnownHostRecord] = []

        var summary: Summary {
            Summary(
                servers: servers.count,
                keys: keys.count,
                certificates: certificates.count,
                workplaces: workplaces.count,
                snippets: snippets.count,
                trustedHosts: trustedHosts.count
            )
        }
    }

    /// A damaged file can end the process, which no `catch` sees. The count is written
    /// before each try, so that the app starts normally after the second one.
    private static let maximumAttempts = 2

    /// The folder that holds the stores.
    let directory: URL
    /// A new build may read what this one cannot, so it gets its own tries.
    var build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    /// Replaced only in tests to simulate a file operation failure.
    var files = FileManager.default

    private var defaultStore: URL { directory.appendingPathComponent("default.store") }
    private var syncedStore: URL { directory.appendingPathComponent("SyncedData.store") }
    private var localStore: URL { directory.appendingPathComponent("LocalData.store") }

    private var workFolder: URL { Self.workFolder(in: directory) }
    private var doneMarker: URL { workFolder.appendingPathComponent("default.done") }
    private var setAsideFolder: URL { workFolder.appendingPathComponent("SyncedData", isDirectory: true) }
    private var setAsideStore: URL { setAsideFolder.appendingPathComponent("SyncedData.store") }
    /// Written when the trusted hosts of the set-aside copy are saved. It lasts as long as that copy.
    private var setAsideDoneMarker: URL { workFolder.appendingPathComponent("SyncedData.done") }

    /// Whether the main file of an earlier version is still there and the user has neither got its
    /// records back nor said that they are not wanted. Its secrets then have no record here.
    var hasPendingDefaultStore: Bool { exists(defaultStore) && !exists(doneMarker) }

    /// `hasPendingDefaultStore` for the stores that the app uses.
    static var isPending: Bool { TermexModelContainerFactory.earlierStore.hasPendingDefaultStore }

    private static func workFolder(in directory: URL) -> URL {
        directory.appendingPathComponent("TermexEarlierStore", isDirectory: true)
    }

    /// Everything that earlier versions and this type leave in the folder, for a wipe.
    static func leftovers(in directory: URL) -> [URL] {
        ["default.store", "TransferHistory.store"].flatMap { name in
            ["", "-wal", "-shm"].map { directory.appendingPathComponent(name + $0) }
        } + [workFolder(in: directory)]
    }

    // MARK: - At launch

    /// Call before the present stores are opened, and do not open them when it throws. Returns true
    /// when this version has not opened them before.
    func prepareToOpen() throws -> Bool {
        // One present store without the other, as after a partial restore, was in use too.
        guard exists(syncedStore) else { return !exists(localStore) }
        // Without a local store, the synced one still has the 3.0.0 shape. Opening it
        // drops the trusted hosts, so a complete copy is set aside first. Opening it also makes the
        // local store, and then nothing would tell the next launch to try again.
        if !exists(localStore), !exists(setAsideFolder) {
            let incoming = workFolder.appendingPathComponent("incoming", isDirectory: true)
            do {
                _ = try copyStore(syncedStore, to: incoming)
                if exists(setAsideDoneMarker) {
                    // It belonged to a copy that is gone.
                    try files.removeItem(at: setAsideDoneMarker)
                }
                try files.moveItem(at: incoming, to: setAsideFolder)
            } catch {
                try? files.removeItem(at: incoming)
                logFailure("set the trusted hosts of an earlier version aside", error)
                throw TakeoverError.notSetAside(error)
            }
        }
        return false
    }

    /// Call after the present stores are opened. A failure is logged and leaves them as
    /// they are; it never stops the launch.
    func takeOverAtLaunch(into container: ModelContainer, isFirstOpen: Bool, syncMode: SyncMode) {
        if exists(setAsideDoneMarker) {
            // The hosts were saved at an earlier launch. One that is missing now was deleted on purpose.
            removeSetAsideCopy()
        } else if exists(setAsideStore) {
            do {
                try attempt(.trustedHosts) {
                    var records = Records()
                    records.trustedHosts = try read(setAsideStore).trustedHosts
                    let context = ModelContext(container)
                    try insert(missing(from: records, in: context), into: context)
                }
                do {
                    // Before the copy is removed, which can fail or be cut short.
                    try Data().write(to: setAsideDoneMarker)
                } catch {
                    logFailure("note that the trusted hosts of an earlier version are saved", error)
                }
                removeSetAsideCopy()
            } catch {
                logFailure("take over the trusted hosts of an earlier version", error)
            }
        }

        // Once this version has been in use, a missing record may have been deleted on
        // purpose. Then only the user can say whether it should come back.
        guard isFirstOpen, hasPendingDefaultStore else { return }
        do {
            try attempt(.defaultStore) {
                let context = ModelContext(container)
                var records = try missing(from: read(defaultStore), in: context)
                if syncMode == .appleCloud {
                    // iCloud may still deliver the other records, and a second copy would
                    // reach every device. Trusted hosts never sync.
                    let trustedHosts = records.trustedHosts
                    records = Records()
                    records.trustedHosts = trustedHosts
                }
                try insert(records, into: context)
            }
            if syncMode == .localOnly {
                try markDone()
            }
        } catch {
            logFailure("take over the data of an earlier version", error)
        }
    }

    /// Only cleans up. The note goes last, so that a copy that stays is not read again.
    private func removeSetAsideCopy() {
        do {
            if exists(setAsideFolder) {
                try files.removeItem(at: setAsideFolder)
            }
            if exists(setAsideDoneMarker) {
                try files.removeItem(at: setAsideDoneMarker)
            }
        } catch {
            logFailure("remove the copy of an earlier version's trusted hosts", error)
        }
    }

    // MARK: - On request

    /// What the old file holds and the present stores do not, or nil when there is
    /// nothing to ask about.
    func offer(in container: ModelContainer) -> Summary? {
        guard hasPendingDefaultStore else { return nil }
        do {
            let summary = try attempt(.defaultStore) {
                try missing(from: read(defaultStore), in: ModelContext(container)).summary
            }
            guard summary.isEmpty else { return summary }
            try markDone()
        } catch {
            logFailure("read the data of an earlier version", error)
        }
        return nil
    }

    func bringBack(into container: ModelContainer) throws {
        do {
            try attempt(.defaultStore) {
                let context = ModelContext(container)
                try insert(missing(from: read(defaultStore), in: context), into: context)
            }
        } catch {
            logFailure("bring back the data of an earlier version", error)
            throw error
        }
        // Everything is saved. Without the note, the next look finds nothing missing.
        try? markDone()
    }

    /// The old file stays where it is, but Termex does not ask about it again.
    func leaveOut() {
        do {
            try markDone()
        } catch {
            logFailure("note that the data of an earlier version is not wanted", error)
        }
    }

    // MARK: - Reading

    /// Opening a store can change it, so the old one is read from a copy.
    private func read(_ store: URL) throws -> Records {
        let folder = workFolder.appendingPathComponent("reading", isDirectory: true)
        defer { try? files.removeItem(at: folder) }
        return try Self.records(in: copyStore(store, to: folder))
    }

    private static func records(in store: URL) throws -> Records {
        let schema = EarlierStoreSchema.schema
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration("EarlierStore", schema: schema, url: store, cloudKitDatabase: .none)]
        )
        let context = ModelContext(container)
        var records = Records()
        records.servers = try context.fetch(FetchDescriptor<EarlierStoreSchema.ServerProfile>()).map {
            ServerProfile(
                id: $0.id,
                name: $0.name,
                hostname: $0.hostname,
                port: $0.port,
                username: $0.username,
                passwordKeychainID: $0.passwordKeychainID,
                authModeRaw: $0.authModeRaw,
                preferredKeyIDsData: $0.preferredKeyIDsData,
                preferredCertificateIDsData: $0.preferredCertificateIDsData,
                identitiesOnly: $0.identitiesOnly,
                portForwardsData: $0.portForwardsData,
                jumpHostID: $0.jumpHostID,
                usePersistentTmux: $0.usePersistentTmux,
                tmuxWorkingDirectory: $0.tmuxWorkingDirectory,
                startupCommand: $0.startupCommand
            )
        }
        records.keys = try context.fetch(FetchDescriptor<EarlierStoreSchema.KeyRecord>()).map {
            KeyRecord(
                id: $0.id,
                name: $0.name,
                keyType: $0.keyType,
                keychainID: $0.keychainID,
                passphraseKeychainID: $0.passphraseKeychainID,
                publicKeyData: $0.publicKeyData,
                fingerprint: $0.fingerprint,
                comment: $0.comment,
                certificateIDsData: $0.certificateIDsData
            )
        }
        records.certificates = try context.fetch(FetchDescriptor<EarlierStoreSchema.CertificateRecord>()).map {
            CertificateRecord(
                id: $0.id,
                name: $0.name,
                certType: $0.certType,
                publicKeyData: $0.publicKeyData,
                fingerprint: $0.fingerprint,
                comment: $0.comment,
                principalsData: $0.principalsData,
                validAfter: $0.validAfter,
                validBefore: $0.validBefore,
                signerKeyID: $0.signerKeyID
            )
        }
        records.workplaces = try context.fetch(FetchDescriptor<EarlierStoreSchema.Workplace>()).map {
            Workplace(id: $0.id, name: $0.name, serverIDsData: $0.serverIDsData)
        }
        records.snippets = try context.fetch(FetchDescriptor<EarlierStoreSchema.Snippet>()).map {
            Snippet(id: $0.id, name: $0.name, command: $0.command, createdAt: $0.createdAt)
        }
        records.trustedHosts = try context.fetch(FetchDescriptor<EarlierStoreSchema.KnownHostRecord>()).map {
            KnownHostRecord(
                id: $0.id,
                hostname: $0.hostname,
                port: $0.port,
                keyFingerprint: $0.keyFingerprint,
                keyType: $0.keyType,
                createdAt: $0.createdAt
            )
        }
        return records
    }

    // MARK: - Writing

    private func missing(from records: Records, in context: ModelContext) throws -> Records {
        // A host that is trusted now keeps its present key, whatever the old file says.
        let trusted = Set(try context.fetch(FetchDescriptor<KnownHostRecord>()).map { $0.endpointKey })
        var result = Records()
        result.servers = try missing(records.servers, in: context) { $0.id }
        result.keys = try missing(records.keys, in: context) { $0.id }
        result.certificates = try missing(records.certificates, in: context) { $0.id }
        result.workplaces = try missing(records.workplaces, in: context) { $0.id }
        result.snippets = try missing(records.snippets, in: context) { $0.id }
        result.trustedHosts = try missing(records.trustedHosts, in: context) { $0.id }
            .filter { !trusted.contains($0.endpointKey) }
        return result
    }

    private func missing<Record: PersistentModel>(
        _ records: [Record],
        in context: ModelContext,
        id: (Record) -> UUID
    ) throws -> [Record] {
        var known = Set(try context.fetch(FetchDescriptor<Record>()).map(id))
        return records.filter { known.insert(id($0)).inserted }
    }

    private func insert(_ records: Records, into context: ModelContext) throws {
        let summary = records.summary
        guard !summary.isEmpty else { return }
        for record in records.servers { context.insert(record) }
        for record in records.keys { context.insert(record) }
        for record in records.certificates { context.insert(record) }
        for record in records.workplaces { context.insert(record) }
        for record in records.snippets { context.insert(record) }
        for record in records.trustedHosts { context.insert(record) }
        try context.save()
        Log.diagnosticsInfo(
            "Took over from an earlier version: servers=\(summary.servers) keys=\(summary.keys) "
                + "certificates=\(summary.certificates) workplaces=\(summary.workplaces) "
                + "snippets=\(summary.snippets) trusted hosts=\(summary.trustedHosts)"
        )
    }

    private func markDone() throws {
        try createFolder(workFolder)
        try Data().write(to: doneMarker)
    }

    // MARK: - Files

    private func attempt<Value>(_ source: Source, _ work: () throws -> Value) throws -> Value {
        let file = workFolder.appendingPathComponent("\(source.rawValue).attempts")
        let lines = (try? String(contentsOf: file, encoding: .utf8))?.components(separatedBy: "\n") ?? []
        let used = lines.count == 2 && lines[0] == build ? Int(lines[1]) ?? 0 : 0
        guard used < Self.maximumAttempts else { throw TakeoverError.triedTooOften }
        try createFolder(workFolder)
        try "\(build)\n\(used + 1)".write(to: file, atomically: true, encoding: .utf8)
        let value = try work()
        try? files.removeItem(at: file)
        return value
    }

    /// Copies the store with its write-ahead log, which can hold the newest records.
    private func copyStore(_ store: URL, to folder: URL) throws -> URL {
        if exists(folder) {
            try files.removeItem(at: folder)
        }
        try createFolder(folder)
        let copy = folder.appendingPathComponent(store.lastPathComponent)
        try files.copyItem(at: store, to: copy)
        let log = URL(fileURLWithPath: store.path + "-wal")
        if exists(log) {
            try files.copyItem(at: log, to: URL(fileURLWithPath: copy.path + "-wal"))
        }
        return copy
    }

    private func createFolder(_ url: URL) throws {
        try files.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func exists(_ url: URL) -> Bool {
        files.fileExists(atPath: url.path)
    }

    private func logFailure(_ action: String, _ error: Error) {
        let details = error as NSError
        Log.diagnosticsError("Could not \(action): \(details.domain) \(details.code)")
    }
}
