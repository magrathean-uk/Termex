import SwiftUI

@MainActor @Observable
final class KeyUnlockCache {
    struct CachedPassphrase {
        let passphrase: String
        let storedAt: Date
    }

    static let shared = KeyUnlockCache()

    private(set) var unlockedIDs: Set<String> = []
    private(set) var passphrasesByID: [String: CachedPassphrase] = [:]

    /// Listens for the whole app going to the background, so the lifetime setting
    /// also holds when no session is open.
    init(notificationCenter: NotificationCenter = .default) {
        notificationCenter.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applicationDidEnterBackground() }
        }
    }

    func markUnlocked(id: String) {
        unlockedIDs.insert(id)
    }

    func storePassphrase(_ passphrase: String, for id: String, at date: Date = Date()) {
        unlockedIDs.insert(id)
        passphrasesByID[id] = CachedPassphrase(passphrase: passphrase, storedAt: date)
    }

    func passphrase(for id: String, now: Date = Date()) -> String? {
        pruneExpiredEntries(now: now)
        return passphrasesByID[id]?.passphrase
    }

    func isMarkedUnlocked(_ id: String, now: Date = Date()) -> Bool {
        pruneExpiredEntries(now: now)
        return unlockedIDs.contains(id)
    }

    func allPassphrases(now: Date = Date()) -> [String: String] {
        pruneExpiredEntries(now: now)
        return passphrasesByID.mapValues(\.passphrase)
    }

    func clear(id: String) {
        unlockedIDs.remove(id)
        passphrasesByID.removeValue(forKey: id)
    }

    func clearAll() {
        unlockedIDs.removeAll()
        passphrasesByID.removeAll()
    }

    private func applicationDidEnterBackground() {
        if AppSettings.shared.passphraseLifetime == .session {
            clearAll()
        } else {
            pruneExpiredEntries(now: Date())
        }
    }

    private func pruneExpiredEntries(now: Date) {
        let lifetime = AppSettings.shared.passphraseLifetime
        guard lifetime != .session, let expiryInterval = lifetime.cacheLifetime else { return }

        let expiredIDs = passphrasesByID.compactMap { id, entry -> String? in
            now.timeIntervalSince(entry.storedAt) >= expiryInterval ? id : nil
        }

        for id in expiredIDs {
            clear(id: id)
        }
    }
}
