import Foundation
import Security
import os

/// Keychain-backed storage for sensitive data (migrates legacy local files).
enum LocalSecureStore {
    enum SecretPresenceStatus: Equatable, Sendable {
        case present
        case missing
        case unavailable(OSStatus)
    }

    private static let service = "com.magrathean.Termex.securestore"
    private static let logger = Logger(subsystem: "com.magrathean.Termex", category: "SecureStore")

    private static var legacyStoreDirectory: URL {
        let searchPaths = [
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
            FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        ]
        let baseDirectory = searchPaths.compactMap { $0 }.first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return baseDirectory.appendingPathComponent("SecureStore", isDirectory: true)
    }

    private static func legacyFileURL(for id: String) -> URL {
        legacyStoreDirectory.appendingPathComponent(id)
    }

    private static func keychainQuery(for id: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id
        ]
    }

    /// The Keychain calls `save` needs, injectable so tests can force failures.
    struct KeychainOperations: Sendable {
        var add: @Sendable (_ attributes: CFDictionary) -> OSStatus
        var update: @Sendable (_ query: CFDictionary, _ attributes: CFDictionary) -> OSStatus

        static let live = KeychainOperations(
            add: { SecItemAdd($0, nil) },
            update: { SecItemUpdate($0, $1) }
        )
    }

    /// Posted after every save, delete or wipe, success or not, so cached
    /// credential-health snapshots know to rebuild.
    static let didChangeNotification = Notification.Name("uk.magrathean.termex.secureStoreDidChange")

    /// True while a change waits to be announced, so that a batch of saves causes one refresh.
    private static let isAnnouncementPending = OSAllocatedUnfairLock(initialState: false)

    private static func postDidChange() {
        let isFirst = isAnnouncementPending.withLock { isPending in
            let isFirst = !isPending
            isPending = true
            return isFirst
        }
        guard isFirst else { return }
        // On the main thread, because observers update UI state, and after the work that runs there now.
        DispatchQueue.main.async {
            isAnnouncementPending.withLock { $0 = false }
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }

    /// Save data to secure storage.
    ///
    /// Updates the existing item in place and only adds when none exists, so a failed
    /// save never removes the previous secret. A concurrent save that adds the item
    /// between our update and add surfaces as a duplicate, which we resolve by updating.
    static func save(id: String, data: Data, keychain: KeychainOperations = .live) throws {
        defer { postDidChange() }
        let query = keychainQuery(for: id)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = keychain.update(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = keychain.add(query.merging(attributes) { $1 } as CFDictionary)
            if status == errSecDuplicateItem {
                status = keychain.update(query as CFDictionary, attributes as CFDictionary)
            }
        }
        guard status == errSecSuccess else {
            logger.error("Keychain save failed for '\(id)': OSStatus \(status)")
            throw LocalStoreError.saveFailed(status)
        }
        // An old file would outlive the new value and end up in device backups.
        removeLegacyFile(for: id)
    }

    /// An empty identifier would name the folder itself.
    private static func removeLegacyFile(for id: String) {
        guard !id.isEmpty else { return }
        try? FileManager.default.removeItem(at: legacyFileURL(for: id))
    }

    /// Moves every secret that an early build left as a file into the Keychain and removes the
    /// file. The Keychain wins when it already holds the secret. A file that cannot be moved now
    /// stays for the next launch.
    static func migrateLegacyFiles(
        in directory: URL? = nil,
        presence: (String) -> SecretPresenceStatus = { LocalSecureStore.keychainStatus(id: $0) },
        save: (String, Data) throws -> Void = { try LocalSecureStore.save(id: $0, data: $1) }
    ) {
        let fileManager = FileManager.default
        let directory = directory ?? legacyStoreDirectory
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return }
        for file in files where (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            let id = file.lastPathComponent
            do {
                switch presence(id) {
                case .present: break
                case .missing: try save(id, Data(contentsOf: file))
                case .unavailable: continue
                }
                if fileManager.fileExists(atPath: file.path) { try fileManager.removeItem(at: file) }
            } catch {
                logger.error("Could not move an old secret file: \(error.localizedDescription, privacy: .private)")
            }
        }
        if (try? fileManager.contentsOfDirectory(atPath: directory.path))?.isEmpty == true {
            try? fileManager.removeItem(at: directory)
        }
    }

    /// Read data from secure storage
    static func read(id: String) -> Data? {
        var query = keychainQuery(for: id)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess {
            return item as? Data
        }
        guard status == errSecItemNotFound else {
            // Unexpected Keychain error — log for diagnostics
            let description: String
            switch status {
            case errSecInteractionNotAllowed:
                description = "Device locked — Keychain access denied"
            case errSecAuthFailed:
                description = "Keychain authentication failed"
            case errSecDuplicateItem:
                description = "Duplicate Keychain item"
            default:
                description = "Unknown error"
            }
            logger.error("Keychain read failed for '\(id)': \(description) (OSStatus \(status))")
            return nil
        }

        // Legacy migration: if file exists, move it into Keychain.
        let legacyURL = legacyFileURL(for: id)
        guard FileManager.default.fileExists(atPath: legacyURL.path) else {
            return nil
        }
        guard let legacyData = try? Data(contentsOf: legacyURL) else {
            return nil
        }
        do {
            try save(id: id, data: legacyData)
        } catch {
            return nil
        }
        try? FileManager.default.removeItem(at: legacyURL)
        return legacyData
    }

    /// Determine whether a secure item is present, missing, or temporarily unavailable.
    static func presenceStatus(id: String) -> SecretPresenceStatus {
        let status = keychainStatus(id: id)
        guard status == .missing else { return status }
        return FileManager.default.fileExists(atPath: legacyFileURL(for: id).path) ? .present : .missing
    }

    /// The same for the Keychain alone, without the files of early builds.
    static func keychainStatus(id: String) -> SecretPresenceStatus {
        let query = keychainQuery(for: id)
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        switch status {
        case errSecSuccess:
            return .present
        case errSecItemNotFound:
            return .missing
        case errSecInteractionNotAllowed, errSecAuthFailed:
            logger.notice("Keychain presence check deferred for '\(id)' because the item is temporarily inaccessible (OSStatus \(status))")
            return .unavailable(status)
        default:
            logger.warning("Keychain presence check failed for '\(id)' with OSStatus \(status)")
            return .unavailable(status)
        }
    }

    /// An item of the secure store as the Keychain lists it, without its value.
    struct StoredItem: Equatable, Sendable {
        var id: String
        var created: Date?
    }

    static func storedItems() throws -> [StoredItem] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = found as? [[String: Any]] else {
            throw LocalStoreError.listFailed(status)
        }
        return items.compactMap { item in
            (item[kSecAttrAccount as String] as? String).map {
                StoredItem(id: $0, created: item[kSecAttrCreationDate as String] as? Date)
            }
        }
    }

    /// Delete data from secure storage
    static func delete(id: String) {
        defer { postDidChange() }
        let query = keychainQuery(for: id)
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            logger.warning("Keychain delete for '\(id)' returned OSStatus \(status)")
        }
        removeLegacyFile(for: id)
    }

    /// Delete all secure items stored by this app's secure store.
    static func deleteAll() {
        defer { postDidChange() }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            logger.error("Keychain wipe returned OSStatus \(status)")
        }
        try? FileManager.default.removeItem(at: legacyStoreDirectory)
    }

    enum LocalStoreError: Error, LocalizedError {
        case saveFailed(OSStatus)
        case listFailed(OSStatus)

        var errorDescription: String? {
            switch self {
            case .saveFailed(let status):
                switch status {
                case errSecInteractionNotAllowed:
                    return "Cannot access secure storage — device is locked"
                case errSecAuthFailed:
                    return "Keychain authentication failed"
                default:
                    return "Failed to save to secure storage (code \(status))"
                }
            case .listFailed(let status):
                return status == errSecInteractionNotAllowed
                    ? "Cannot access secure storage — device is locked"
                    : "Failed to read secure storage (code \(status))"
            }
        }
    }
}
