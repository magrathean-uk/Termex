import Foundation
import SSHCore
import SwiftData

struct SecretInventory: Equatable {
    enum SecretKind: String, Hashable {
        case serverPassword
        case privateKey
        case keyPassphrase
        case archive

        var missingReferenceKind: MissingLocalSecretReference.Kind? {
            switch self {
            case .serverPassword:
                return .serverPassword
            case .privateKey:
                return .privateKey
            case .keyPassphrase:
                return .keyPassphrase
            case .archive:
                return nil
            }
        }
    }

    enum Scope: Hashable {
        case owned
        case preferredByServer(UUID)
        case archive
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

    static func forServer(_ server: ServerProfile, keys: [KeyRecord]) -> Self {
        let keyLookup = Dictionary(keys.map { ($0.keychainID, $0) }, uniquingKeysWith: { first, _ in first })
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
        entries.filter { entry in
            (kind == nil || entry.kind == kind)
                && secureStore.presenceStatus(entry.secretID) == .missing
        }
    }

    func missingLocalSecretReferences(secureStore: SecureStoreAdapter = .live) -> [MissingLocalSecretReference] {
        missingEntries(secureStore: secureStore).compactMap { entry in
            guard let kind = entry.kind.missingReferenceKind else { return nil }
            return MissingLocalSecretReference(
                kind: kind,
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

enum CredentialHealth {
    static func check(
        server: ServerProfile,
        keys: [KeyRecord],
        secureStore: SecureStoreAdapter = .live
    ) -> CredentialHealthIssue? {
        let inventory = SecretInventory.forServer(server, keys: keys)

        if !inventory.missingEntries(kind: .serverPassword, secureStore: secureStore).isEmpty {
            return CredentialHealthIssue(
                kind: .serverPassword,
                recordID: server.id,
                summary: "Password missing on this device"
            )
        }

        let missingPreferredKeyCount = inventory.missingEntries(
            kind: .privateKey,
            secureStore: secureStore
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
            secureStore: secureStore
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
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        guard let id = server.passwordKeychainID else { return }
        server.passwordKeychainID = nil
        do {
            try save(context)
        } catch {
            server.passwordKeychainID = id
            throw error
        }
        secureStore.delete(id)
    }

    static func savePassphrase(
        _ passphrase: String,
        for key: KeyRecord,
        secureStore: SecureStoreAdapter = .live
    ) throws {
        let id = key.passphraseKeychainID ?? UUID().uuidString
        try secureStore.saveSensitive(id, Data(passphrase.utf8))
        key.passphraseKeychainID = id
        KeyUnlockCache.shared.storePassphrase(passphrase, for: key.keychainID)
    }

    /// Unlinks the saved passphrase, persists that, and only then deletes the
    /// secret. A failed save restores the link and leaves the secret in place.
    static func clearPassphrase(
        for key: KeyRecord,
        in context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        guard let id = key.passphraseKeychainID else { return }
        key.passphraseKeychainID = nil
        do {
            try save(context)
        } catch {
            key.passphraseKeychainID = id
            throw error
        }
        secureStore.delete(id)
        KeyUnlockCache.shared.clear(id: key.keychainID)
    }

    /// Removes keys and the references servers hold to them. Their secrets are
    /// deleted only after the save succeeds; a failed save rolls the context
    /// back and leaves every secret in place.
    static func deleteKeys(
        _ keys: [KeyRecord],
        servers: [ServerProfile],
        in context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        unlockCache: KeyUnlockCache = .shared,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        var secretIDs: [String] = []
        var keychainIDs: [String] = []
        for key in keys {
            for server in servers {
                _ = server.removeStaleKeyID(key.keychainID)
            }
            secretIDs.append(contentsOf: SecretInventory.forKey(key).ownedSecretIDs)
            keychainIDs.append(key.keychainID)
            context.delete(key)
        }
        do {
            try save(context)
        } catch {
            context.rollback()
            throw error
        }
        for id in secretIDs { secureStore.delete(id) }
        for id in keychainIDs { unlockCache.clear(id: id) }
    }

    static func reimportPrivateKey(
        _ privateKeyData: Data,
        for key: KeyRecord,
        passphrase: String? = nil,
        secureStore: SecureStoreAdapter = .live
    ) throws {
        let publicInfo = try OpenSSHPrivateKeyParser.publicKeyInfo(privateKeyData)
        let isEncrypted = (try? OpenSSHPrivateKeyParser.isEncrypted(privateKeyData)) ?? false
        if isEncrypted {
            _ = try OpenSSHPrivateKeyParser.parse(privateKeyData, passphrase: passphrase)
        } else {
            _ = try OpenSSHPrivateKeyParser.parse(privateKeyData, passphrase: nil)
        }
        try secureStore.saveSensitive(key.keychainID, privateKeyData)
        key.keyType = publicInfo.type
        key.publicKeyData = publicInfo.data
        key.fingerprint = OpenSSHPublicKeyParser.fingerprint(for: publicInfo.data)
        if let passphrase, !passphrase.isEmpty {
            try savePassphrase(passphrase, for: key, secureStore: secureStore)
        }
    }
}
