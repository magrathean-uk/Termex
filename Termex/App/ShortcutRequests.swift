import Foundation
import Observation

enum PendingShortcutRequest: Codable, Equatable, Sendable {
    case openServer(serverID: UUID)
    case runSnippet(serverID: UUID, snippetID: UUID)

    var serverID: UUID {
        switch self {
        case .openServer(let serverID), .runSnippet(let serverID, _):
            return serverID
        }
    }

    var snippetID: UUID? {
        if case .runSnippet(_, let snippetID) = self { return snippetID }
        return nil
    }
}

/// A shortcut request bound to a unique id and a creation time. The id is what
/// makes delivery one-time and lets feedback follow the intended request.
struct ShortcutRequestEnvelope: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let request: PendingShortcutRequest
    let createdAt: Date

    init(id: UUID = UUID(), request: PendingShortcutRequest, createdAt: Date = Date()) {
        self.id = id
        self.request = request
        self.createdAt = createdAt
    }

    func isExpired(at now: Date) -> Bool {
        // A creation time in the future (clock change) is ambiguous: treat as expired.
        let age = now.timeIntervalSince(createdAt)
        return age > TermexShortcutRequestStore.requestExpiry || age < -TermexShortcutRequestStore.requestExpiry
    }
}

enum ShortcutConsumeResult: Equatable, Sendable {
    case none
    case request(ShortcutRequestEnvelope)
    case expired(ShortcutRequestEnvelope)
}

enum ShortcutActiveStatus: Equatable, Sendable {
    /// Still waiting for its terminal to be ready.
    case pending(ShortcutRequestEnvelope)
    case expired(ShortcutRequestEnvelope)
    /// No active snippet request for this id, server or terminal: nothing to run.
    case unavailable
}

struct TermexShortcutRequestStore {
    /// One expiry for both server-open and snippet requests.
    static let requestExpiry: TimeInterval = 120

    private static let pendingRequestKey = "shortcut.pendingRequestEnvelope"
    private static let activeRequestKey = "shortcut.activeSnippetEnvelope"
    private static let latestRequestIDKey = "shortcut.latestRequestID"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Queues a request. A newer request supersedes any older pending or active one.
    @discardableResult
    func request(_ request: PendingShortcutRequest, now: Date = Date()) -> ShortcutRequestEnvelope {
        let envelope = ShortcutRequestEnvelope(request: request, createdAt: now)
        // First, because a window can take the request as soon as it is stored.
        defaults.set(envelope.id.uuidString, forKey: Self.latestRequestIDKey)
        if let data = try? JSONEncoder().encode(envelope) {
            defaults.set(data, forKey: Self.pendingRequestKey)
        }
        defaults.removeObject(forKey: Self.activeRequestKey)
        return envelope
    }

    @discardableResult
    func requestOpen(serverID: UUID, now: Date = Date()) -> ShortcutRequestEnvelope {
        request(.openServer(serverID: serverID), now: now)
    }

    /// Removes the pending request exactly once. An undecodable record is
    /// removed too, so it cannot linger.
    func consumePending(now: Date = Date()) -> ShortcutConsumeResult {
        guard let data = defaults.data(forKey: Self.pendingRequestKey) else { return .none }
        defaults.removeObject(forKey: Self.pendingRequestKey)
        guard let envelope = try? JSONDecoder().decode(ShortcutRequestEnvelope.self, from: data) else {
            return .none
        }
        return envelope.isExpired(at: now) ? .expired(envelope) : .request(envelope)
    }

    /// Whether a newer request was made since. It stays true after the newer one has been delivered.
    func isSuperseded(_ envelope: ShortcutRequestEnvelope) -> Bool {
        // A request that an earlier version stored has no record here.
        guard let latest = defaults.string(forKey: Self.latestRequestIDKey) else { return false }
        return latest != envelope.id.uuidString
    }

    /// Called once the server of a request has been found. False when a newer request decides what opens.
    func handOver(_ envelope: ShortcutRequestEnvelope) -> Bool {
        guard !isSuperseded(envelope) else { return false }
        activate(envelope)
        return true
    }

    /// Hands a snippet request over to the terminal of its target server, unless a newer request was made.
    func activate(_ envelope: ShortcutRequestEnvelope) {
        guard envelope.request.snippetID != nil,
              !isSuperseded(envelope),
              let data = try? JSONEncoder().encode(envelope)
        else { return }
        defaults.set(data, forKey: Self.activeRequestKey)
    }

    func activeEnvelope() -> ShortcutRequestEnvelope? {
        guard let data = defaults.data(forKey: Self.activeRequestKey) else { return nil }
        return try? JSONDecoder().decode(ShortcutRequestEnvelope.self, from: data)
    }

    /// Reports the active request only to the terminal of its own server.
    func activeStatus(for serverID: UUID, requestID: UUID? = nil, now: Date = Date()) -> ShortcutActiveStatus {
        guard let envelope = activeEnvelope(),
              envelope.request.serverID == serverID,
              requestID == nil || envelope.id == requestID
        else { return .unavailable }
        return envelope.isExpired(at: now) ? .expired(envelope) : .pending(envelope)
    }

    /// One-time claim: succeeds only for the active request with this id, and
    /// only if it is unexpired and targets this server.
    func claim(requestID: UUID, serverID: UUID, now: Date = Date()) -> ShortcutRequestEnvelope? {
        guard case .pending(let envelope) = activeStatus(for: serverID, requestID: requestID, now: now) else {
            return nil
        }
        defaults.removeObject(forKey: Self.activeRequestKey)
        return envelope
    }

    /// Drops the active request if it still has this id. Returns whether it did.
    @discardableResult
    func discardActive(requestID: UUID) -> Bool {
        guard let envelope = activeEnvelope(), envelope.id == requestID else { return false }
        defaults.removeObject(forKey: Self.activeRequestKey)
        return true
    }

    static func requestOpen(serverID: UUID) {
        TermexShortcutRequestStore().requestOpen(serverID: serverID)
    }

    static func request(_ request: PendingShortcutRequest) {
        TermexShortcutRequestStore().request(request)
    }
}

/// What the user sees about the current shortcut request.
@MainActor
@Observable
final class ShortcutFeedbackCenter {
    static let shared = ShortcutFeedbackCenter()

    enum Kind: Equatable, Sendable { case progress, success, failure }

    struct Message: Equatable, Identifiable, Sendable {
        let id = UUID()
        let requestID: UUID?
        let kind: Kind
        let text: String
    }

    private(set) var current: Message?

    /// Progress that is on show already keeps its message, so a wait can report as often as it checks.
    func show(_ kind: Kind, _ text: String, requestID: UUID?) {
        if kind == .progress, let requestID, let current,
           current.kind == kind, current.requestID == requestID, current.text == text {
            return
        }
        current = Message(requestID: requestID, kind: kind, text: text)
    }

    /// Clears the message, but only the one it belongs to when an id is given.
    func dismiss(requestID: UUID? = nil, messageID: UUID? = nil) {
        guard let current else { return }
        if let requestID, current.requestID != requestID { return }
        if let messageID, current.id != messageID { return }
        self.current = nil
    }
}
