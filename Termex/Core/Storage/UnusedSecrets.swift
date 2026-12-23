import Foundation
import SSHCore
import SwiftData

/// A stored password or key that no saved server or key names.
struct UnusedSecret: Equatable, Identifiable {
    var id: String
    var created: Date?
}

/// Finds secrets without a record, for example after another device deleted the record, or after
/// the app was reinstalled. The app never deletes them by itself: the records may still be in
/// iCloud, and the item here may be the only copy of a private key.
@MainActor
enum UnusedSecrets {
    enum DeletionError: LocalizedError {
        case recordsStillLoading
        case notDeleted(Int)

        var errorDescription: String? {
            switch self {
            case .recordsStillLoading:
                return "Some of your servers and keys may not have arrived here yet. Nothing was deleted. Try again later."
            case .notDeleted(let count):
                return "\(TermexDesign.plural(count, "item")) could not be deleted. Unlock the device and try again."
            }
        }
    }

    /// Nil while records may be missing here, so that nothing in use is offered for deletion. They
    /// are missing too while the file of an earlier version holds records that were not brought back.
    static func find(
        in context: ModelContext,
        policy: DanglingReferencePolicy = .live,
        earlierRecordsPending: Bool = EarlierStoreTakeover.isPending,
        storedItems: () throws -> [LocalSecureStore.StoredItem] = { try LocalSecureStore.storedItems() }
    ) throws -> [UnusedSecret]? {
        guard !policy.storeMayBeIncomplete, !earlierRecordsPending else { return nil }
        let referenced = try AppDataMaintenance.referencedSecretIDs(in: context)
        return try storedItems()
            // Secrets of servers and keys have a UUID. Another name belongs to a feature that
            // keeps its secret without a record, such as the Tailnet token.
            .filter { UUID(uuidString: $0.id) != nil && !referenced.contains($0.id) }
            .map { UnusedSecret(id: $0.id, created: $0.created) }
            .sorted { ($0.created ?? .distantPast, $0.id) < ($1.created ?? .distantPast, $1.id) }
    }

    /// Deletes those of `ids` that are still unused: a record may have arrived since the list was made.
    static func delete(
        _ ids: Set<String>,
        in context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        policy: DanglingReferencePolicy = .live,
        earlierRecordsPending: Bool = EarlierStoreTakeover.isPending,
        storedItems: () throws -> [LocalSecureStore.StoredItem] = { try LocalSecureStore.storedItems() }
    ) throws {
        guard let unused = try find(
            in: context, policy: policy, earlierRecordsPending: earlierRecordsPending, storedItems: storedItems
        ) else {
            throw DeletionError.recordsStillLoading
        }
        var failed = 0
        for secret in unused where ids.contains(secret.id) {
            secureStore.delete(secret.id)
            if secureStore.presenceStatus(secret.id) != .missing { failed += 1 }
        }
        if failed > 0 { throw DeletionError.notDeleted(failed) }
    }

    /// What the user can recognise the secret by. Never contains any part of the secret.
    static func describe(_ secret: UnusedSecret, secureStore: SecureStoreAdapter = .live) -> (title: String, detail: String?) {
        guard let data = secureStore.read(secret.id) else { return ("Unreadable item", nil) }
        if SecureEnclaveKeyStore.isStoredReference(data) { return ("Secure Enclave key", nil) }
        guard let info = try? OpenSSHPrivateKeyParser.publicKeyInfo(data) else {
            return ("Password or passphrase", nil)
        }
        return (
            "Private key (\(info.type))",
            KeyIdentityPresentation.fullFingerprint(OpenSSHPublicKeyParser.fingerprint(for: info.data))
        )
    }
}
