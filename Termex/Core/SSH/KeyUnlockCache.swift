import SwiftUI
import Combine

@MainActor
final class KeyUnlockCache: ObservableObject {
    static let shared = KeyUnlockCache()

    @Published private(set) var unlockedIDs: Set<String> = []

    func markUnlocked(id: String) {
        unlockedIDs.insert(id)
    }

    func clear(id: String) {
        unlockedIDs.remove(id)
    }
}
