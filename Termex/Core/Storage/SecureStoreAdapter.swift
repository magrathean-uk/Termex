import Foundation
import Security

struct SecureStoreAdapter: Sendable {
    /// Nil also when the secret exists but cannot be read now; `lookUp` tells the two apart.
    var read: @Sendable (String) -> Data?
    var presenceStatus: @Sendable (String) -> LocalSecureStore.SecretPresenceStatus
    var save: @Sendable (String, Data) throws -> Void
    var delete: @Sendable (String) -> Void
    /// Only the live store has files from early builds.
    var migrateLegacyFiles: @Sendable () -> Void = {}

    static let live = Self(
        read: { LocalSecureStore.read(id: $0) },
        presenceStatus: { LocalSecureStore.presenceStatus(id: $0) },
        save: { try LocalSecureStore.save(id: $0, data: $1) },
        delete: { LocalSecureStore.delete(id: $0) },
        migrateLegacyFiles: { LocalSecureStore.migrateLegacyFiles() }
    )
}

/// What the secure store knows about one secret. A secret that cannot be read now must never be
/// called missing: the user would enter or import again what is still there.
enum SecretLookup<Value> {
    case found(Value)
    case missing
    case unavailable(SecretUnavailability)
}

enum SecretUnavailability: Equatable, Sendable {
    case deviceLocked
    case readFailed

    /// `subject` is what could not be read, such as "The saved password". Without a full stop.
    func message(for subject: String) -> String {
        switch self {
        case .deviceLocked:
            return "\(subject) cannot be read while the device is locked; unlock it and try again"
        case .readFailed:
            return "\(subject) could not be read from the Keychain; nothing was deleted, so try again"
        }
    }
}

extension SecureStoreAdapter {
    func lookUp(_ id: String?) -> SecretLookup<Data> {
        guard let id else { return .missing }
        if let data = read(id) { return .found(data) }
        switch presenceStatus(id) {
        case .missing:
            return .missing
        case .present:
            return .unavailable(.readFailed)
        case .unavailable(let status):
            return .unavailable(status == errSecInteractionNotAllowed ? .deviceLocked : .readFailed)
        }
    }

    /// A password or passphrase. An empty one counts as missing.
    func lookUpText(_ id: String?) -> SecretLookup<String> {
        switch lookUp(id) {
        case .found(let data):
            guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { return .missing }
            return .found(text)
        case .missing:
            return .missing
        case .unavailable(let cause):
            return .unavailable(cause)
        }
    }
}

// MARK: - Second name of save

extension SecureStoreAdapter {
    /// For callers that still name a second save function. It never did more than `save`.
    init(
        read: @escaping @Sendable (String) -> Data?,
        presenceStatus: @escaping @Sendable (String) -> LocalSecureStore.SecretPresenceStatus,
        save: @escaping @Sendable (String, Data) throws -> Void,
        saveSensitive _: @escaping @Sendable (String, Data) throws -> Void,
        delete: @escaping @Sendable (String) -> Void
    ) {
        self.init(read: read, presenceStatus: presenceStatus, save: save, delete: delete)
    }

    var saveSensitive: @Sendable (String, Data) throws -> Void { save }
}

extension LocalSecureStore {
    static func saveSensitive(id: String, data: Data) throws {
        try save(id: id, data: data)
    }
}
