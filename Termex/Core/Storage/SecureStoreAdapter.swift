import Foundation

struct SecureStoreAdapter: Sendable {
    var read: @Sendable (String) -> Data?
    var presenceStatus: @Sendable (String) -> LocalSecureStore.SecretPresenceStatus
    var save: @Sendable (String, Data) throws -> Void
    var saveSensitive: @Sendable (String, Data) throws -> Void
    var delete: @Sendable (String) -> Void
    /// Only the live store has files from early builds.
    var migrateLegacyFiles: @Sendable () -> Void = {}

    static let live = Self(
        read: { LocalSecureStore.read(id: $0) },
        presenceStatus: { LocalSecureStore.presenceStatus(id: $0) },
        save: { try LocalSecureStore.save(id: $0, data: $1) },
        saveSensitive: { try LocalSecureStore.saveSensitive(id: $0, data: $1) },
        delete: { LocalSecureStore.delete(id: $0) },
        migrateLegacyFiles: { LocalSecureStore.migrateLegacyFiles() }
    )
}
