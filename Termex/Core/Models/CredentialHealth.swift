import Foundation
import SSHCore
import Observation
import SwiftData

struct SecretInventory: Equatable {
    enum SecretKind: String, Hashable {
        case serverPassword
        case privateKey
        case keyPassphrase

        var missingReferenceKind: MissingLocalSecretReference.Kind {
            switch self {
            case .serverPassword:
                return .serverPassword
            case .privateKey:
                return .privateKey
            case .keyPassphrase:
                return .keyPassphrase
            }
        }
    }

    enum Scope: Hashable {
        case owned
        case preferredByServer(UUID)
    }

    struct Entry: Hashable, Identifiable {
        var kind: SecretKind
        var secretID: String
        var recordID: UUID
        var recordName: String
        var scope: Scope

        var id: String {
            "\(kind.rawValue):\(secretID):\(recordID.uuidString):\(scope)"
        }
    }

    var entries: [Entry]

    init(entries: [Entry] = []) {
        self.entries = entries
    }

    var ownedSecretIDs: Set<String> {
        Set(entries.compactMap { entry in
            entry.scope == .owned ? entry.secretID : nil
        })
    }

    static func catalog(servers: [ServerProfile], keys: [KeyRecord]) -> Self {
        Self(entries: servers.flatMap { ownedEntries(for: $0) } + keys.flatMap { ownedEntries(for: $0) })
    }

    /// Key records by keychain ID. Duplicate IDs keep the first record (#27).
    static func keyLookup(for keys: [KeyRecord]) -> [String: KeyRecord] {
        Dictionary(keys.map { ($0.keychainID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    static func forServer(_ server: ServerProfile, keys: [KeyRecord]) -> Self {
        forServer(server, keyLookup: keyLookup(for: keys))
    }

    static func forServer(_ server: ServerProfile, keyLookup: [String: KeyRecord]) -> Self {
        var entries = ownedEntries(for: server)

        for keyID in server.preferredKeyIDs {
            guard let key = keyLookup[keyID] else { continue }
            entries.append(
                Entry(
                    kind: .privateKey,
                    secretID: key.keychainID,
                    recordID: key.id,
                    recordName: key.displayName,
                    scope: .preferredByServer(server.id)
                )
            )
            if let passphraseKeychainID = key.passphraseKeychainID {
                entries.append(
                    Entry(
                        kind: .keyPassphrase,
                        secretID: passphraseKeychainID,
                        recordID: key.id,
                        recordName: key.displayName,
                        scope: .preferredByServer(server.id)
                    )
                )
            }
        }

        return Self(entries: entries)
    }

    static func forKey(_ key: KeyRecord) -> Self {
        Self(entries: ownedEntries(for: key))
    }

    func missingEntries(
        kind: SecretKind? = nil,
        secureStore: SecureStoreAdapter = .live
    ) -> [Entry] {
        missingEntries(kind: kind, presence: secureStore.presenceStatus)
    }

    func missingEntries(
        kind: SecretKind? = nil,
        presence: (String) -> LocalSecureStore.SecretPresenceStatus
    ) -> [Entry] {
        entries.filter { entry in
            (kind == nil || entry.kind == kind)
                && presence(entry.secretID) == .missing
        }
    }

    func missingLocalSecretReferences(secureStore: SecureStoreAdapter = .live) -> [MissingLocalSecretReference] {
        missingEntries(secureStore: secureStore).map { entry in
            MissingLocalSecretReference(
                kind: entry.kind.missingReferenceKind,
                recordID: entry.recordID,
                recordName: entry.recordName
            )
        }
    }

    private static func ownedEntries(for server: ServerProfile) -> [Entry] {
        guard let passwordKeychainID = server.passwordKeychainID else { return [] }
        return [
            Entry(
                kind: .serverPassword,
                secretID: passwordKeychainID,
                recordID: server.id,
                recordName: server.displayName,
                scope: .owned
            )
        ]
    }

    private static func ownedEntries(for key: KeyRecord) -> [Entry] {
        var entries = [
            Entry(
                kind: .privateKey,
                secretID: key.keychainID,
                recordID: key.id,
                recordName: key.displayName,
                scope: .owned
            )
        ]
        if let passphraseKeychainID = key.passphraseKeychainID {
            entries.append(
                Entry(
                    kind: .keyPassphrase,
                    secretID: passphraseKeychainID,
                    recordID: key.id,
                    recordName: key.displayName,
                    scope: .owned
                )
            )
        }
        return entries
    }
}

struct CredentialHealthIssue: Equatable, Identifiable {
    enum Kind: String {
        case serverPassword
        case preferredKey
        case keyPassphrase
    }

    var kind: Kind
    var recordID: UUID?
    var summary: String

    var id: String {
        "\(kind.rawValue):\(recordID?.uuidString ?? summary)"
    }
}

/// Issues for a set of servers, keyed by object identity so servers that
/// share an ID (#27) each keep their own row.
struct CredentialHealthSnapshot {
    var issues: [ObjectIdentifier: CredentialHealthIssue] = [:]
    /// Distinct secret IDs looked up while building this snapshot.
    var presenceLookupCount = 0

    var issueCount: Int { issues.count }

    func issue(for server: ServerProfile) -> CredentialHealthIssue? {
        issues[ObjectIdentifier(server)]
    }
}

/// What a credential-health snapshot depends on, from stored fields only, so
/// comparing it needs no decoding and no secure-store access.
struct CredentialHealthInputs: Hashable {
    private struct ServerInput: Hashable {
        /// The snapshot finds a row by its object, so a new object with the same fields is a change.
        var object: ObjectIdentifier
        var id: UUID
        var passwordKeychainID: String?
        var preferredKeyIDsData: Data?
    }

    private struct KeyInput: Hashable {
        var id: UUID
        var keychainID: String
        var passphraseKeychainID: String?
    }

    private var servers: [ServerInput]
    private var keys: [KeyInput]

    init(servers: [ServerProfile], keys: [KeyRecord]) {
        self.servers = servers.map {
            ServerInput(
                object: ObjectIdentifier($0),
                id: $0.id,
                passwordKeychainID: $0.passwordKeychainID,
                preferredKeyIDsData: $0.preferredKeyIDsData
            )
        }
        self.keys = keys.map {
            KeyInput(id: $0.id, keychainID: $0.keychainID, passphraseKeychainID: $0.passphraseKeychainID)
        }
    }
}

/// Holds the dashboard's credential-health snapshot. Rebuilds only when the
/// inputs or the secure store change, never on a render or a progress tick.
@MainActor
@Observable
final class CredentialHealthStore {
    private(set) var snapshot = CredentialHealthSnapshot()
    private(set) var rebuildCount = 0
    @ObservationIgnored private var builtInputs: CredentialHealthInputs?
    @ObservationIgnored private var isStale = true
    @ObservationIgnored private let secureStore: SecureStoreAdapter

    init(secureStore: SecureStoreAdapter = .live) {
        self.secureStore = secureStore
    }

    var issueCount: Int { snapshot.issueCount }

    func summary(for server: ServerProfile) -> String? {
        snapshot.issue(for: server)?.summary
    }

    /// Marks the snapshot out of date; the next `refresh` rebuilds it.
    func invalidate() {
        isStale = true
    }

    func refresh(servers: [ServerProfile], keys: [KeyRecord]) {
        let inputs = CredentialHealthInputs(servers: servers, keys: keys)
        guard isStale || inputs != builtInputs else { return }
        snapshot = CredentialHealth.snapshot(servers: servers, keys: keys, secureStore: secureStore)
        builtInputs = inputs
        isStale = false
        rebuildCount += 1
    }
}

enum CredentialHealth {
    static func check(
        server: ServerProfile,
        keys: [KeyRecord],
        secureStore: SecureStoreAdapter = .live
    ) -> CredentialHealthIssue? {
        check(
            server: server,
            keyLookup: SecretInventory.keyLookup(for: keys),
            presence: secureStore.presenceStatus
        )
    }

    /// Health for every server from one key lookup and at most one presence
    /// lookup per secret ID.
    static func snapshot(
        servers: [ServerProfile],
        keys: [KeyRecord],
        secureStore: SecureStoreAdapter = .live
    ) -> CredentialHealthSnapshot {
        let keyLookup = SecretInventory.keyLookup(for: keys)
        var presenceCache: [String: LocalSecureStore.SecretPresenceStatus] = [:]
        let presence: (String) -> LocalSecureStore.SecretPresenceStatus = { id in
            if let cached = presenceCache[id] { return cached }
            let status = secureStore.presenceStatus(id)
            presenceCache[id] = status
            return status
        }
        var issues: [ObjectIdentifier: CredentialHealthIssue] = [:]
        for server in servers {
            if let issue = check(server: server, keyLookup: keyLookup, presence: presence) {
                issues[ObjectIdentifier(server)] = issue
            }
        }
        return CredentialHealthSnapshot(issues: issues, presenceLookupCount: presenceCache.count)
    }

    private static func check(
        server: ServerProfile,
        keyLookup: [String: KeyRecord],
        presence: (String) -> LocalSecureStore.SecretPresenceStatus
    ) -> CredentialHealthIssue? {
        let inventory = SecretInventory.forServer(server, keyLookup: keyLookup)
        let secureStore = presence

        if !inventory.missingEntries(kind: .serverPassword, presence: secureStore).isEmpty {
            return CredentialHealthIssue(
                kind: .serverPassword,
                recordID: server.id,
                summary: "Password missing on this device"
            )
        }

        let missingPreferredKeyCount = inventory.missingEntries(
            kind: .privateKey,
            presence: secureStore
        ).count
        if missingPreferredKeyCount > 0 {
            return CredentialHealthIssue(
                kind: .preferredKey,
                recordID: server.id,
                summary: missingPreferredKeyCount == 1
                    ? "Preferred key needs re-import"
                    : "\(missingPreferredKeyCount) preferred keys need re-import"
            )
        }

        let missingPassphraseCount = inventory.missingEntries(
            kind: .keyPassphrase,
            presence: secureStore
        ).count
        if missingPassphraseCount > 0 {
            return CredentialHealthIssue(
                kind: .keyPassphrase,
                recordID: server.id,
                summary: missingPassphraseCount == 1
                    ? "Saved passphrase missing on this device"
                    : "\(missingPassphraseCount) saved passphrases missing on this device"
            )
        }

        return nil
    }

    static func check(key: KeyRecord, secureStore: SecureStoreAdapter = .live) -> [CredentialHealthIssue] {
        let inventory = SecretInventory.forKey(key)
        var issues: [CredentialHealthIssue] = []
        if !inventory.missingEntries(kind: .privateKey, secureStore: secureStore).isEmpty {
            issues.append(
                CredentialHealthIssue(
                    kind: .preferredKey,
                    recordID: key.id,
                    summary: "Private key missing on this device"
                )
            )
        }
        if !inventory.missingEntries(kind: .keyPassphrase, secureStore: secureStore).isEmpty {
            issues.append(
                CredentialHealthIssue(
                    kind: .keyPassphrase,
                    recordID: key.id,
                    summary: "Saved passphrase missing on this device"
                )
            )
        }
        return issues
    }
}

extension KeyRecord {
    /// Fingerprint in the form `OpenSSHPublicKeyParser` returns. Records stored
    /// without the public key have only the text, with or without its prefix and padding.
    var comparableFingerprint: String? {
        if let publicKeyData {
            return OpenSSHPublicKeyParser.fingerprint(for: publicKeyData)
        }
        guard var text = fingerprint, !text.isEmpty else { return nil }
        if text.hasPrefix("SHA256:") {
            text.removeFirst("SHA256:".count)
        }
        return text.hasSuffix("=") ? text : text + "="
    }
}

enum CertificateLinks {
    /// Links each certificate to every key it was issued for; login offers only
    /// linked certificates. Returns the number of links added.
    @discardableResult
    static func attach(
        _ certificates: [CertificateRecord],
        to keys: [KeyRecord],
        fingerprint: (KeyRecord) -> String? = { $0.comparableFingerprint }
    ) -> Int {
        guard !keys.isEmpty else { return 0 }
        // Each fingerprint is a hash, so all certificates share one pass over the keys.
        var keysByFingerprint: [String?: [KeyRecord]]?
        var added = 0
        for certificate in certificates {
            let line = "\(certificate.certType) \(certificate.publicKeyData.base64EncodedString())"
            guard let subject = OpenSSHPublicKeyParser.parseCertificate(line)?.subjectFingerprint else { continue }
            let index = keysByFingerprint ?? Dictionary(grouping: keys, by: fingerprint)
            keysByFingerprint = index
            for key in index[subject] ?? [] {
                var ids = key.certificateIDs
                guard !ids.contains(certificate.id) else { continue }
                ids.append(certificate.id)
                key.certificateIDs = ids
                added += 1
            }
        }
        return added
    }
}

/// Secrets written ahead of the record that needs them. When that record cannot be saved,
/// `rollback` removes the new ones and puts the replaced ones back.
struct StagedSecrets {
    private struct Entry {
        var id: String
        var previous: Data?
    }

    private struct UnreadableSecret: LocalizedError {
        let cause: SecretUnavailability

        var errorDescription: String? {
            cause.message(for: "The existing credential") + "."
        }
    }

    private let secureStore: SecureStoreAdapter
    private var entries: [Entry] = []

    init(_ secureStore: SecureStoreAdapter) {
        self.secureStore = secureStore
    }

    mutating func save(_ id: String, _ data: Data) throws {
        if !entries.contains(where: { $0.id == id }) {
            let previous: Data?
            switch secureStore.lookUp(id) {
            case .found(let value): previous = value
            case .missing: previous = nil
            case .unavailable(let cause): throw UnreadableSecret(cause: cause)
            }
            try secureStore.save(id, data)
            entries.append(Entry(id: id, previous: previous))
        } else {
            try secureStore.save(id, data)
        }
    }

    mutating func rollback() {
        for entry in entries.reversed() {
            if let previous = entry.previous {
                try? secureStore.save(entry.id, previous)
            } else {
                secureStore.delete(entry.id)
            }
        }
        entries.removeAll()
    }
}

enum KeyRepairError: LocalizedError, Equatable {
    case wrongPassphrase
    case passphraseRequired
    case differentKey
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .wrongPassphrase:
            return "This passphrase does not unlock the key."
        case .passphraseRequired:
            return "This key is encrypted. Enter its passphrase."
        case .differentKey:
            return "This is a different key. Its fingerprint does not match the saved one. Import it as a new key instead."
        case .unsupported(let message):
            return message
        }
    }
}

enum PrivateKeyCheck {
    /// Reads the whole private key and throws when that fails.
    static func verify(_ data: Data, keyType: String, passphrase: String?) throws {
        do {
            if SecurityKeySSHSupport.detectKeyType(keyType) != .notSecurityKey {
                _ = try OpenSSHPrivateKeyParser.securityKeyInfo(data, passphrase: passphrase)
            } else {
                _ = try OpenSSHPrivateKeyParser.parse(data, passphrase: passphrase)
            }
        } catch OpenSSHKeyFileError.wrongPassphrase {
            throw KeyRepairError.wrongPassphrase
        }
    }
}

@MainActor
enum CredentialRepair {
    static func savePassword(
        _ password: String,
        for server: ServerProfile,
        secureStore: SecureStoreAdapter = .live
    ) throws {
        let id = server.passwordKeychainID ?? UUID().uuidString
        try secureStore.save(id, Data(password.utf8))
        server.passwordKeychainID = id
    }

    /// Unlinks the saved password, persists that, and only then deletes the
    /// secret. A failed save restores the link and leaves the secret in place.
    static func clearPassword(
        for server: ServerProfile,
        in context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        defaults: UserDefaults = .standard,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        guard let id = server.passwordKeychainID else { return }
        server.passwordKeychainID = nil
        do {
            try AppDataMaintenance.commitRemovingSecrets(
                [id], in: context, secureStore: secureStore, defaults: defaults
            ) { try save(context) }
        } catch {
            server.passwordKeychainID = id
            throw error
        }
    }

    /// Saves a passphrase after trying it on the private key, when that is on this device. A
    /// failed save restores the record and the previous passphrase.
    static func savePassphrase(
        _ passphrase: String,
        for key: KeyRecord,
        secureStore: SecureStoreAdapter = .live,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        if let keyData = secureStore.read(key.keychainID) {
            try PrivateKeyCheck.verify(keyData, keyType: key.keyType, passphrase: passphrase)
        }
        let previousID = key.passphraseKeychainID
        let id = previousID ?? UUID().uuidString
        var staged = StagedSecrets(secureStore)
        do {
            try staged.save(id, Data(passphrase.utf8))
            key.passphraseKeychainID = id
            if let context = key.modelContext { try save(context) }
        } catch {
            key.passphraseKeychainID = previousID
            staged.rollback()
            throw error
        }
        KeyUnlockCache.shared.storePassphrase(passphrase, for: key.keychainID)
    }

    /// Unlinks the saved passphrase, persists that, and only then deletes the
    /// secret. A failed save restores the link and leaves the secret in place.
    static func clearPassphrase(
        for key: KeyRecord,
        in context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        defaults: UserDefaults = .standard,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        guard let id = key.passphraseKeychainID else { return }
        key.passphraseKeychainID = nil
        do {
            try AppDataMaintenance.commitRemovingSecrets(
                [id], in: context, secureStore: secureStore, defaults: defaults
            ) { try save(context) }
        } catch {
            key.passphraseKeychainID = id
            throw error
        }
        KeyUnlockCache.shared.clear(id: key.keychainID)
    }

    /// Removes keys and the references servers hold to them. Their secrets are
    /// deleted only after the save succeeds; a failed save rolls the context
    /// back and leaves every secret in place. Synced stores can hold several
    /// records for one key, so references and secrets stay while a copy remains.
    static func deleteKeys(
        _ keys: [KeyRecord],
        servers: [ServerProfile],
        in context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        defaults: UserDefaults = .standard,
        unlockCache: KeyUnlockCache = .shared,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        let deletedModelIDs = Set(keys.map(\.persistentModelID))
        let remaining = try context.fetch(FetchDescriptor<KeyRecord>())
            .filter { !deletedModelIDs.contains($0.persistentModelID) }
        let removedKeyIDs = Set(keys.map(\.keychainID)).subtracting(remaining.map(\.keychainID))
        let removedSecretIDs = SecretInventory.catalog(servers: [], keys: keys).ownedSecretIDs
            .subtracting(SecretInventory.catalog(servers: servers, keys: remaining).ownedSecretIDs)
        for server in servers {
            for id in removedKeyIDs {
                _ = server.removeStaleKeyID(id)
            }
        }
        for key in keys {
            context.delete(key)
        }
        do {
            try AppDataMaintenance.commitRemovingSecrets(
                removedSecretIDs, in: context, secureStore: secureStore, defaults: defaults
            ) { try save(context) }
        } catch {
            context.rollback()
            throw error
        }
        for id in removedKeyIDs { unlockCache.clear(id: id) }
    }

    /// Removes a certificate and, unless another record with the same id remains,
    /// the references keys and servers hold to it.
    static func deleteCertificate(
        _ certificate: CertificateRecord,
        in context: ModelContext,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        let id = certificate.id
        let modelID = certificate.persistentModelID
        let certificates = try context.fetch(FetchDescriptor<CertificateRecord>())
        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        if !certificates.contains(where: { $0.id == id && $0.persistentModelID != modelID }) {
            for key in keys where key.certificateIDs.contains(id) {
                key.certificateIDs = key.certificateIDs.filter { $0 != id }
            }
            for server in servers {
                _ = server.removePreferredCertificateID(id)
            }
        }
        context.delete(certificate)
        do {
            try save(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Puts the private key of an existing record back, so the servers that use the record keep
    /// working. Refuses another key. A failed save restores the record and the old secrets.
    /// A passphrase is saved when `savesPassphrase` asks for it or the record already had one,
    /// because the saved one may not fit the new file.
    static func reimportPrivateKey(
        _ privateKeyData: Data,
        for key: KeyRecord,
        passphrase: String? = nil,
        savesPassphrase: Bool = true,
        secureStore: SecureStoreAdapter = .live,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        let publicInfo = try OpenSSHPrivateKeyParser.publicKeyInfo(privateKeyData)
        if let message = SecurityKeyImportPolicy.rejectionMessage(keyType: publicInfo.type) {
            throw KeyRepairError.unsupported(message)
        }
        let fingerprint = OpenSSHPublicKeyParser.fingerprint(for: publicInfo.data)
        if let expected = key.comparableFingerprint, expected != fingerprint {
            throw KeyRepairError.differentKey
        }
        let passphrase = passphrase.flatMap { $0.isEmpty ? nil : $0 }
        let isEncrypted = try OpenSSHPrivateKeyParser.isEncrypted(privateKeyData)
        if isEncrypted, passphrase == nil { throw KeyRepairError.passphraseRequired }
        try PrivateKeyCheck.verify(
            privateKeyData, keyType: publicInfo.type, passphrase: isEncrypted ? passphrase : nil
        )

        let old = (type: key.keyType, publicKey: key.publicKeyData, fingerprint: key.fingerprint, passphraseID: key.passphraseKeychainID)
        var staged = StagedSecrets(secureStore)
        var savedPassphrase: String?
        do {
            try staged.save(key.keychainID, privateKeyData)
            if isEncrypted, let passphrase, savesPassphrase || old.passphraseID != nil {
                let id = old.passphraseID ?? UUID().uuidString
                try staged.save(id, Data(passphrase.utf8))
                key.passphraseKeychainID = id
                savedPassphrase = passphrase
            }
            key.keyType = publicInfo.type
            key.publicKeyData = publicInfo.data
            key.fingerprint = fingerprint
            if let context = key.modelContext { try save(context) }
        } catch {
            key.keyType = old.type
            key.publicKeyData = old.publicKey
            key.fingerprint = old.fingerprint
            key.passphraseKeychainID = old.passphraseID
            staged.rollback()
            throw error
        }
        // A remembered passphrase may belong to the replaced file.
        KeyUnlockCache.shared.clear(id: key.keychainID)
        if let savedPassphrase { KeyUnlockCache.shared.storePassphrase(savedPassphrase, for: key.keychainID) }
    }
}
