import Foundation

/// Waits for a server record that a new route needs and that may arrive a moment later.
enum ServerRouteLookup {
    enum Outcome<Record> {
        case found(Record, attempt: Int)
        case notFound
        /// The route went away or changed. Its view must not get a result any more.
        case cancelled
    }

    @MainActor
    static func run<Record>(
        attempts: Int = 20,
        delay: Duration = .milliseconds(100),
        fetch: () -> Record?
    ) async -> Outcome<Record> {
        for attempt in 0 ..< attempts {
            if Task.isCancelled { return .cancelled }
            if let record = fetch() { return .found(record, attempt: attempt) }
            do {
                try await Task.sleep(for: delay)
            } catch {
                return .cancelled
            }
        }
        return .notFound
    }
}

extension ServerRouteLookup.Outcome: Sendable where Record: Sendable {}
