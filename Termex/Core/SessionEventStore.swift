import Foundation

struct SessionEvent: Codable, Identifiable, Hashable {
    var id: UUID
    var date: Date
    var serverID: UUID
    var kind: String
    var message: String
}

@MainActor @Observable
final class SessionEventStore {
    static let shared = SessionEventStore()

    nonisolated private static let storageKey = "termex.sessionEvents"
    nonisolated private static let maxEvents = 250
    nonisolated private static let persistenceQueue = DispatchQueue(
        label: "com.magrathean.Termex.SessionEventStore",
        qos: .utility
    )

    private(set) var events: [SessionEvent]

    private init() {
        events = Self.loadEvents()
    }

    func record(serverID: UUID, kind: String, message: String, date: Date = Date()) {
        events.append(
            SessionEvent(
                id: UUID(),
                date: date,
                serverID: serverID,
                kind: kind,
                message: message
            )
        )
        if events.count > Self.maxEvents {
            events.removeFirst(events.count - Self.maxEvents)
        }
        schedulePersist()
    }

    func recentEvents(for serverID: UUID, limit: Int = 20) -> [SessionEvent] {
        Array(events.filter { $0.serverID == serverID }.suffix(limit).reversed())
    }

    func clear(serverID: UUID) {
        events.removeAll { $0.serverID == serverID }
        schedulePersist()
    }

    func clearAll() {
        events.removeAll()
        schedulePersist()
    }

    private func schedulePersist() {
        let snapshot = events
        Self.persistenceQueue.async {
            let encoder = JSONEncoder()
            guard let data = try? encoder.encode(snapshot) else { return }
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    private static func loadEvents() -> [SessionEvent] {
        let decoder = JSONDecoder()
        guard
            let data = UserDefaults.standard.data(forKey: storageKey),
            let events = try? decoder.decode([SessionEvent].self, from: data)
        else {
            return []
        }
        return events
    }
}
