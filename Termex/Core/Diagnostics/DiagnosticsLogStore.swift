import Foundation

struct DiagnosticsLogEntry: Codable, Identifiable, Hashable {
    var id: UUID
    var date: Date
    var serverID: UUID?
    var category: String
    var level: String
    var message: String
}

@MainActor @Observable
final class DiagnosticsLogStore {
    static let shared = DiagnosticsLogStore()

    nonisolated private static let storageKey = "termex.diagnosticsLogEntries"
    nonisolated private static let maxEntries = 500
    nonisolated private static let persistenceQueue = DispatchQueue(
        label: "com.magrathean.Termex.DiagnosticsLogStore",
        qos: .utility
    )

    private(set) var entries: [DiagnosticsLogEntry]
    private var pendingPersist: Task<Void, Never>?

    private init() {
        entries = Self.loadEntries()
    }

    func record(category: String, level: String, message: String, serverID: UUID? = nil, date: Date = Date()) {
        entries.append(
            DiagnosticsLogEntry(
                id: UUID(),
                date: date,
                serverID: serverID,
                category: category,
                level: level,
                message: message
            )
        )
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
        schedulePersist()
    }

    func clearAll() {
        pendingPersist?.cancel()
        pendingPersist = nil
        entries.removeAll()
        Self.persistenceQueue.sync {
            UserDefaults.standard.removeObject(forKey: Self.storageKey)
        }
    }

    /// Diagnostics fire in bursts exactly when connections flap; debouncing
    /// avoids re-encoding the whole 500-entry log once per event.
    private func schedulePersist() {
        guard pendingPersist == nil else { return }
        pendingPersist = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            self.pendingPersist = nil
            let snapshot = self.entries
            Self.persistenceQueue.async {
                let encoder = JSONEncoder()
                guard let data = try? encoder.encode(snapshot) else { return }
                UserDefaults.standard.set(data, forKey: Self.storageKey)
            }
        }
    }

    private static func loadEntries() -> [DiagnosticsLogEntry] {
        let decoder = JSONDecoder()
        guard
            let data = UserDefaults.standard.data(forKey: storageKey),
            let entries = try? decoder.decode([DiagnosticsLogEntry].self, from: data)
        else {
            return []
        }
        return entries
    }
}
