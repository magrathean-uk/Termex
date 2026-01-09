import Foundation

/// Local file-based storage for sensitive data (replaces Keychain)
enum LocalSecureStore {
    private static var storeDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("SecureStore", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private static func fileURL(for id: String) -> URL {
        storeDirectory.appendingPathComponent(id)
    }

    /// Save data to local storage
    static func save(id: String, data: Data) throws {
        let url = fileURL(for: id)
        try data.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
    }

    /// Save sensitive data (same as save, kept for API compatibility)
    static func saveSensitive(id: String, data: Data) throws {
        try save(id: id, data: data)
    }

    /// Read data from local storage
    static func read(id: String) -> Data? {
        let url = fileURL(for: id)
        return try? Data(contentsOf: url)
    }

    /// Delete data from local storage
    static func delete(id: String) {
        let url = fileURL(for: id)
        try? FileManager.default.removeItem(at: url)
    }

    enum LocalStoreError: Error {
        case saveFailed(Error)
    }
}
