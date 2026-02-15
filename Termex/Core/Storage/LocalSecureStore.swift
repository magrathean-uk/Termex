import Foundation
import Security

/// Keychain-backed storage for sensitive data (migrates legacy local files).
enum LocalSecureStore {
    private static let service = "com.magrathean.Termex.securestore"

    private static var legacyStoreDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("SecureStore", isDirectory: true)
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

    /// Save data to secure storage
    static func save(id: String, data: Data) throws {
        var query = keychainQuery(for: id)
        SecItemDelete(query as CFDictionary)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw LocalStoreError.saveFailed(status)
        }
    }

    /// Save sensitive data (same as save, kept for API compatibility)
    static func saveSensitive(id: String, data: Data) throws {
        try save(id: id, data: data)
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
        if status != errSecItemNotFound {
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
        try? save(id: id, data: legacyData)
        try? FileManager.default.removeItem(at: legacyURL)
        return legacyData
    }

    /// Delete data from secure storage
    static func delete(id: String) {
        let query = keychainQuery(for: id)
        SecItemDelete(query as CFDictionary)
        let legacyURL = legacyFileURL(for: id)
        try? FileManager.default.removeItem(at: legacyURL)
    }

    /// Delete all secure items stored by this app's secure store.
    static func deleteAll() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        SecItemDelete(query as CFDictionary)
        try? FileManager.default.removeItem(at: legacyStoreDirectory)
    }

    enum LocalStoreError: Error {
        case saveFailed(OSStatus)
    }
}
