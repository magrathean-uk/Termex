import XCTest
@testable import Termex

@MainActor
final class WorkplaceRestoreTests: XCTestCase {
    private let a = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private let b = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000002")!
    private let c = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000003")!
    private let workplaceID = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000001")!

    func testWorkplaceRouteRoundTripsIdentityOrderAndFocus() throws {
        let route = PersistedRootRoute.workplace(workplaceID, serverIDs: [b, a], focusedPaneID: a)
        let data = try JSONEncoder().encode(route)
        let decoded = try JSONDecoder().decode(PersistedRootRoute.self, from: data)
        XCTAssertEqual(decoded.kind, .workplace)
        XCTAssertEqual(decoded.id, workplaceID)
        XCTAssertEqual(decoded.serverIDs, [b, a])
        XCTAssertEqual(decoded.focusedPaneID, a)
    }

    func testLegacyWorkplaceRouteWithoutMembersStillDecodes() throws {
        let json = #"{"kind":"workplace","id":"BBBBBBBB-0000-0000-0000-000000000001"}"#
        let decoded = try JSONDecoder().decode(PersistedRootRoute.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.id, workplaceID)
        XCTAssertTrue(decoded.serverIDs.isEmpty)
        XCTAssertNil(decoded.focusedPaneID)
        XCTAssertTrue(decoded.temporaryServerIDs.isEmpty)
        XCTAssertTrue(decoded.closedServerIDs.isEmpty)
    }

    func testTemporaryAndClosedPanesSurviveARestore() throws {
        // The workplace lists a and b. In this window c was added and a was closed.
        let route = PersistedRootRoute.workplace(
            workplaceID, serverIDs: [b, c], focusedPaneID: b, temporaryServerIDs: [c], closedServerIDs: [a]
        )
        let saved = try JSONDecoder().decode(PersistedRootRoute.self, from: JSONEncoder().encode(route))
        XCTAssertEqual(saved.kind, .workplace)
        XCTAssertEqual(saved.id, workplaceID)
        XCTAssertEqual(saved.focusedPaneID, b)
        func restored(workplace: [UUID]) -> [UUID] {
            WorkplaceMembers.merged(
                savedRouteIDs: saved.serverIDs,
                workplaceIDs: workplace,
                temporaryIDs: saved.temporaryServerIDs,
                closedIDs: saved.closedServerIDs
            )
        }
        XCTAssertEqual(restored(workplace: [a, b]), [b, c])
        // b was removed from the workplace meanwhile, and a new member was added to it.
        let d = UUID()
        XCTAssertEqual(restored(workplace: [a, d]), [c, d])
    }

    func testRemovingOneSessionKeepsSavedWorkplaceRoute() {
        let defaults = RouteDefaults().adapter
        RootRoutePersistence.save(.workplace(workplaceID, serverIDs: [a, b], focusedPaneID: b), defaults: defaults)
        SessionStore(defaults: defaults).remove(serverID: a)
        let route = RootRoutePersistence.load(defaults: defaults)
        XCTAssertEqual(route.kind, .workplace)
        XCTAssertEqual(route.id, workplaceID)
        XCTAssertEqual(route.serverIDs, [a, b])
    }

    func testMergedKeepsSavedOrderAppendsNewAndDropsRemoved() {
        XCTAssertEqual(WorkplaceMembers.merged(savedRouteIDs: [a, a, b], workplaceIDs: [a, b, b]), [a, b], "duplicate members")
        XCTAssertEqual(
            WorkplaceMembers.merged(savedRouteIDs: [b, a, c], workplaceIDs: [a, b]),
            [b, a]
        )
        XCTAssertEqual(
            WorkplaceMembers.merged(savedRouteIDs: [b], workplaceIDs: [a, b, c]),
            [b, a, c]
        )
    }

    func testEditorOrderKeepsExistingThenAppendsAdditions() {
        XCTAssertEqual(
            WorkplaceMembers.ordered(existing: [c, a], selected: [a, b, c], additions: [b]),
            [c, a, b]
        )
        XCTAssertEqual(
            WorkplaceMembers.ordered(existing: [c, a], selected: [a], additions: []),
            [a]
        )
    }

    func testFocusIsRetainedOnlyForMembers() {
        XCTAssertEqual(WorkplaceMembers.retainedFocus(a, members: [a, b]), a)
        XCTAssertNil(WorkplaceMembers.retainedFocus(c, members: [a, b]))
        XCTAssertNil(WorkplaceMembers.retainedFocus(nil, members: [a, b]))
    }
}

/// Preferences in memory, so that the route and the resume record of the app stay.
private final class RouteDefaults: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    var adapter: DefaultsAdapter {
        var adapter = DefaultsAdapter.live
        adapter.data = { [self] key in lock.withLock { values[key] } }
        adapter.setData = { [self] data, key in lock.withLock { values[key] = data } }
        adapter.string = { [self] key in lock.withLock { values[key].map { String(decoding: $0, as: UTF8.self) } } }
        adapter.setString = { [self] text, key in lock.withLock { values[key] = Data(text.utf8) } }
        adapter.remove = { [self] key in lock.withLock { _ = values.removeValue(forKey: key) } }
        return adapter
    }
}
