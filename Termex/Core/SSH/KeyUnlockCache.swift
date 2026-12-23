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
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var waiters: [UUID: Waiter] = [:]

    private struct Waiter {
        let id: String
        let action: @MainActor (String) -> Void
    }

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

    /// Every connection stores the passphrase it used. The time limit counts from the first of them,
    /// or a device that reconnects every few minutes would never ask again.
    func storePassphrase(_ passphrase: String, for id: String, at date: Date = Date()) {
        pruneExpiredEntries(now: date)
        unlockedIDs.insert(id)
        if passphrasesByID[id]?.passphrase != passphrase {
            passphrasesByID[id] = CachedPassphrase(passphrase: passphrase, storedAt: date)
        }
        scheduleExpiry()
        answerWaiters(for: id, with: passphrase)
    }

    /// Runs `action` once, when a passphrase for the key is stored, so that several prompts for one
    /// key need one answer. Cancel the returned waiter when its prompt goes away.
    func whenPassphraseIsStored(for id: String, _ action: @escaping @MainActor (String) -> Void) -> UUID {
        let waiterID = UUID()
        waiters[waiterID] = Waiter(id: id, action: action)
        return waiterID
    }

    func cancelWaiter(_ waiterID: UUID) {
        waiters[waiterID] = nil
    }

    private func answerWaiters(for id: String, with passphrase: String) {
        let answered = waiters.filter { $0.value.id == id }
        // Removed first, because an action may start waiting again.
        for waiterID in answered.keys {
            waiters[waiterID] = nil
        }
        for waiter in answered.values {
            waiter.action(passphrase)
        }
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
        expiryTask?.cancel()
        expiryTask = nil
    }

    /// Removes a passphrase when its time is up, not only when somebody asks for it next.
    private func scheduleExpiry() {
        expiryTask?.cancel()
        expiryTask = nil
        guard let lifetime = AppSettings.shared.passphraseLifetime.cacheLifetime,
              let oldest = passphrasesByID.values.map(\.storedAt).min() else { return }
        let delay = max(0, oldest.addingTimeInterval(lifetime).timeIntervalSinceNow)
        expiryTask = Task { [weak self] in
            // A little later than the limit, so that the entry has certainly expired.
            try? await Task.sleep(for: .seconds(delay + 0.1))
            guard !Task.isCancelled, let self else { return }
            self.pruneExpiredEntries(now: Date())
            self.scheduleExpiry()
        }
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
