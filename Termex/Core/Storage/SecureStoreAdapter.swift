import Foundation

struct SecureStoreAdapter: Sendable {
    var read: @Sendable (String) -> Data?
    var presenceStatus: @Sendable (String) -> LocalSecureStore.SecretPresenceStatus
    var save: @Sendable (String, Data) throws -> Void
    var saveSensitive: @Sendable (String, Data) throws -> Void
    var delete: @Sendable (String) -> Void

    static let live = Self(
        read: { LocalSecureStore.read(id: $0) },
        presenceStatus: { LocalSecureStore.presenceStatus(id: $0) },
        save: { try LocalSecureStore.save(id: $0, data: $1) },
        saveSensitive: { try LocalSecureStore.saveSensitive(id: $0, data: $1) },
        delete: { LocalSecureStore.delete(id: $0) }
    )
}

extension TermexArchiveSecureStore {
    init(_ adapter: SecureStoreAdapter) {
        self.init(
            read: adapter.read,
            presenceStatus: adapter.presenceStatus,
            save: adapter.save,
            saveSensitive: adapter.saveSensitive,
            delete: adapter.delete
        )
    }
}
