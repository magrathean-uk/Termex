import Foundation

/// Tracks when each server was last connected, for the "Recent" sort and a
/// relative-time hint on rows. Device-local (UserDefaults) by design — recency
/// is per-device and should not sync. Injectable defaults for testing.
// UserDefaults is thread-safe (Apple-documented) but not Sendable-annotated;
// this struct only holds an immutable reference to it.
struct LastConnectedStore: @unchecked Sendable {
    static let shared = LastConnectedStore()

    private let defaults: UserDefaults
    private let key = "termex.lastConnectedAt"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func record(serverID: UUID, at date: Date = Date()) {
        var map = storedMap()
        map[serverID.uuidString] = date.timeIntervalSince1970
        defaults.set(map, forKey: key)
    }

    func date(for serverID: UUID) -> Date? {
        guard let ts = storedMap()[serverID.uuidString] else { return nil }
        return Date(timeIntervalSince1970: ts)
    }

    /// All dates in one read, for sorting a whole list.
    func allDates() -> [UUID: Date] {
        var dates: [UUID: Date] = [:]
        for (key, seconds) in storedMap() {
            if let id = UUID(uuidString: key) { dates[id] = Date(timeIntervalSince1970: seconds) }
        }
        return dates
    }

    private func storedMap() -> [String: Double] {
        (defaults.dictionary(forKey: key) as? [String: Double]) ?? [:]
    }
}
