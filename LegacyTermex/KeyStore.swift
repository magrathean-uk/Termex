import Foundation

struct StoredKey: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    var createdAt: Date
    var passphraseKeychainID: String? = nil
}

enum KeyStore {
    private static let storedKeysKey = "settings.storedKeys"

    static func load() -> [StoredKey] {
        guard let data = UserDefaults.standard.data(forKey: storedKeysKey),
              let decoded = try? JSONDecoder().decode([StoredKey].self, from: data) else {
            return []
        }
        return decoded
    }

    static func save(_ keys: [StoredKey]) {
        guard let encoded = try? JSONEncoder().encode(keys) else { return }
        UserDefaults.standard.set(encoded, forKey: storedKeysKey)
    }

    static func add(_ key: StoredKey) {
        var keys = load()
        if let index = keys.firstIndex(where: { $0.id == key.id }) {
            keys[index] = key
        } else {
            keys.append(key)
        }
        save(keys)
    }

    static func remove(id: String) {
        var keys = load()
        keys.removeAll { $0.id == id }
        save(keys)
    }
}
