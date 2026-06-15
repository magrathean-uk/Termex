import Foundation

struct DiagnosticsEvent: Codable, Identifiable, Hashable {
    var id: UUID
    var timestamp: Date
    var subsystem: String
    var state: String
    var serverID: UUID
    var workspaceID: UUID?
    var message: String
    var errorCode: String?

    var date: Date { timestamp }
    var kind: String { state }

    init(
        id: UUID = UUID(),
        timestamp: Date,
        subsystem: String,
        state: String,
        serverID: UUID,
        workspaceID: UUID? = nil,
        message: String,
        errorCode: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.subsystem = subsystem
        self.state = state
        self.serverID = serverID
        self.workspaceID = workspaceID
        self.message = message
        self.errorCode = errorCode
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case timestamp
        case date
        case subsystem
        case state
        case kind
        case serverID
        case workspaceID
        case message
        case errorCode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)

        if let timestamp = try container.decodeIfPresent(Date.self, forKey: .timestamp) {
            self.timestamp = timestamp
        } else {
            self.timestamp = try container.decode(Date.self, forKey: .date)
        }

        subsystem = try container.decodeIfPresent(String.self, forKey: .subsystem)
            ?? (Bundle.main.bundleIdentifier ?? "com.magrathean.Termex")
        if let state = try container.decodeIfPresent(String.self, forKey: .state) {
            self.state = state
        } else {
            self.state = try container.decode(String.self, forKey: .kind)
        }

        serverID = try container.decode(UUID.self, forKey: .serverID)
        workspaceID = try container.decodeIfPresent(UUID.self, forKey: .workspaceID)
        message = try container.decode(String.self, forKey: .message)
        errorCode = try container.decodeIfPresent(String.self, forKey: .errorCode)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(timestamp, forKey: .timestamp)
        try container.encode(timestamp, forKey: .date)
        try container.encode(subsystem, forKey: .subsystem)
        try container.encode(state, forKey: .state)
        try container.encode(state, forKey: .kind)
        try container.encode(serverID, forKey: .serverID)
        try container.encodeIfPresent(workspaceID, forKey: .workspaceID)
        try container.encode(message, forKey: .message)
        try container.encodeIfPresent(errorCode, forKey: .errorCode)
    }
}

typealias SessionEvent = DiagnosticsEvent

@MainActor @Observable
final class SessionEventStore {
    static let shared = SessionEventStore()

    nonisolated private static let storageKey = "termex.sessionEvents"
    nonisolated private static let maxEvents = 250
    nonisolated private static let persistenceQueue = DispatchQueue(
        label: "com.magrathean.Termex.SessionEventStore",
        qos: .utility
    )

    private(set) var events: [DiagnosticsEvent]
    private var pendingPersist: Task<Void, Never>?

    private init() {
        events = Self.loadEvents()
    }

    func record(serverID: UUID, kind: String, message: String, date: Date = Date()) {
        record(serverID: serverID, state: kind, message: message, timestamp: date)
    }

    func record(
        serverID: UUID,
        workspaceID: UUID? = nil,
        state: String,
        message: String,
        errorCode: String? = nil,
        subsystem: String = Bundle.main.bundleIdentifier ?? "com.magrathean.Termex",
        timestamp: Date = Date()
    ) {
        events.append(
            DiagnosticsEvent(
                id: UUID(),
                timestamp: timestamp,
                subsystem: subsystem,
                state: state,
                serverID: serverID,
                workspaceID: workspaceID,
                message: message,
                errorCode: errorCode
            )
        )
        if events.count > Self.maxEvents {
            events.removeFirst(events.count - Self.maxEvents)
        }
        schedulePersist()
    }

    func recentEvents(for serverID: UUID, limit: Int = 20) -> [DiagnosticsEvent] {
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

    /// Session events fire in bursts during connection churn; debouncing
    /// avoids re-encoding the whole event log once per event.
    private func schedulePersist() {
        guard pendingPersist == nil else { return }
        pendingPersist = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            self.pendingPersist = nil
            let snapshot = self.events
            Self.persistenceQueue.async {
                let encoder = JSONEncoder()
                guard let data = try? encoder.encode(snapshot) else { return }
                UserDefaults.standard.set(data, forKey: Self.storageKey)
            }
        }
    }

    private static func loadEvents() -> [DiagnosticsEvent] {
        let decoder = JSONDecoder()
        guard
            let data = UserDefaults.standard.data(forKey: storageKey),
            let events = try? decoder.decode([DiagnosticsEvent].self, from: data)
        else {
            return []
        }
        return events
    }
}
