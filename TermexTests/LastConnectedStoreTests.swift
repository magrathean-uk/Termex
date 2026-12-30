import XCTest
@testable import Termex

final class LastConnectedStoreTests: XCTestCase {
    private func makeStore() -> LastConnectedStore {
        let defaults = UserDefaults(suiteName: "test-lastconnected-\(UUID().uuidString)")!
        return LastConnectedStore(defaults: defaults)
    }

    func testRecordsAndReads() {
        let store = makeStore()
        let id = UUID()
        XCTAssertNil(store.date(for: id))
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        store.record(serverID: id, at: when)
        XCTAssertEqual(store.date(for: id)?.timeIntervalSince1970 ?? 0, when.timeIntervalSince1970, accuracy: 0.001)
    }

    func testIndependentServers() {
        let store = makeStore()
        let a = UUID(), b = UUID()
        store.record(serverID: a, at: Date(timeIntervalSince1970: 100))
        store.record(serverID: b, at: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(store.date(for: a)?.timeIntervalSince1970, 100)
        XCTAssertEqual(store.date(for: b)?.timeIntervalSince1970, 200)
        XCTAssertEqual(store.allDates(), [
            a: Date(timeIntervalSince1970: 100),
            b: Date(timeIntervalSince1970: 200),
        ])
    }

    func testRecentSortOrdersByRecencyWithFavoritesFirst() {
        let recent = ServerProfile(name: "recent", hostname: "r", username: "u")
        let older = ServerProfile(name: "older", hostname: "o", username: "u")
        let never = ServerProfile(name: "never", hostname: "n", username: "u")
        let pinned = ServerProfile(name: "pinned", hostname: "p", username: "u", isFavorite: true)
        let dates: [UUID: Date] = [
            recent.id: Date(timeIntervalSince1970: 2000),
            older.id: Date(timeIntervalSince1970: 1000),
        ]
        let ordered = ServerListOrdering.ordered(
            [older, never, recent, pinned],
            sort: .recent,
            search: "",
            lastConnected: { dates[$0.id] }
        )
        // Favorite first, then most-recent, then older, then never-connected.
        XCTAssertEqual(ordered.map(\.name), ["pinned", "recent", "older", "never"])
    }
}
