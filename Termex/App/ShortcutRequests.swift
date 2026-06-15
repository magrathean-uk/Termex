import Foundation

enum PendingShortcutRequest: Codable, Equatable, Sendable {
    case openServer(serverID: UUID)
    case runSnippet(serverID: UUID, snippetID: UUID)

    var serverID: UUID {
        switch self {
        case .openServer(let serverID), .runSnippet(let serverID, _):
            return serverID
        }
    }
}

struct TermexShortcutRequestStore {
    private static let pendingServerIDKey = "shortcut.pendingServerID"
    private static let pendingRequestKey = "shortcut.pendingRequest"
    private static let pendingSnippetPrefix = "shortcut.pendingSnippet."
    private static let pendingSnippetExpiry: TimeInterval = 60

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func request(_ request: PendingShortcutRequest) {
        if let data = try? JSONEncoder().encode(request) {
            defaults.set(data, forKey: Self.pendingRequestKey)
        }
        defaults.set(request.serverID.uuidString, forKey: Self.pendingServerIDKey)
    }

    func consumePendingRequest() -> PendingShortcutRequest? {
        guard let data = defaults.data(forKey: Self.pendingRequestKey),
              let request = try? JSONDecoder().decode(PendingShortcutRequest.self, from: data)
        else {
            return nil
        }
        defaults.removeObject(forKey: Self.pendingRequestKey)
        defaults.removeObject(forKey: Self.pendingServerIDKey)
        return request
    }

    func requestOpen(serverID: UUID) {
        request(.openServer(serverID: serverID))
    }

    func consumePendingServerID() -> UUID? {
        guard let request = consumePendingRequest() else {
            guard let rawValue = defaults.string(forKey: Self.pendingServerIDKey),
                  let id = UUID(uuidString: rawValue)
            else {
                return nil
            }
            defaults.removeObject(forKey: Self.pendingServerIDKey)
            return id
        }

        if case .runSnippet(_, let snippetID) = request {
            defaults.set(
                "\(snippetID.uuidString)|\(Date().timeIntervalSince1970)",
                forKey: Self.pendingSnippetPrefix + request.serverID.uuidString
            )
        }
        return request.serverID
    }

    func consumePendingSnippetID(for serverID: UUID) -> UUID? {
        let key = Self.pendingSnippetPrefix + serverID.uuidString
        guard let rawValue = defaults.string(forKey: key) else { return nil }
        defaults.removeObject(forKey: key)
        // Without an expiry, a snippet queued by a failed shortcut launch would
        // fire on the next manual connect — possibly days later.
        let parts = rawValue.split(separator: "|", maxSplits: 1)
        guard let id = UUID(uuidString: String(parts[0])) else { return nil }
        guard parts.count == 2,
              let storedAt = TimeInterval(parts[1]),
              Date().timeIntervalSince1970 - storedAt <= Self.pendingSnippetExpiry
        else {
            return nil
        }
        return id
    }

    static func requestOpen(serverID: UUID) {
        TermexShortcutRequestStore().requestOpen(serverID: serverID)
    }

    static func request(_ request: PendingShortcutRequest) {
        TermexShortcutRequestStore().request(request)
    }

    static func consumePendingServerID() -> UUID? {
        TermexShortcutRequestStore().consumePendingServerID()
    }

    static func consumePendingSnippetID(for serverID: UUID) -> UUID? {
        TermexShortcutRequestStore().consumePendingSnippetID(for: serverID)
    }
}
