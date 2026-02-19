import SwiftUI
import Combine

@MainActor
final class KeyUnlockCache: ObservableObject {
    static let shared = KeyUnlockCache()

    @Published private(set) var unlockedIDs: Set<String> = []
    @Published private(set) var passphrasesByID: [String: String] = [:]

    func markUnlocked(id: String) {
        unlockedIDs.insert(id)
    }

    func storePassphrase(_ passphrase: String, for id: String) {
        unlockedIDs.insert(id)
        passphrasesByID[id] = passphrase
    }

    func passphrase(for id: String) -> String? {
        passphrasesByID[id]
    }

    func allPassphrases() -> [String: String] {
        passphrasesByID
    }

    func clear(id: String) {
        unlockedIDs.remove(id)
        passphrasesByID.removeValue(forKey: id)
    }

    func clearAll() {
        unlockedIDs.removeAll()
        passphrasesByID.removeAll()
    }
}
