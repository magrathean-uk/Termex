import XCTest
@testable import Termex

final class TerminalSceneOwnershipTests: XCTestCase {
    private let server = UUID()
    private let other = UUID()

    func testFreeSurfaceIsGrantedAndRepeatClaimIsIdempotent() {
        var registry = TerminalSurfaceOwnership()
        XCTAssertEqual(registry.claim(server, for: "A"), .granted)
        XCTAssertEqual(registry.claim(server, for: "A"), .granted)
        XCTAssertEqual(registry.owner(of: server), "A")
    }

    func testSecondWindowNeverTakesAnOwnedSurface() {
        var registry = TerminalSurfaceOwnership()
        _ = registry.claim(server, for: "A")
        XCTAssertEqual(registry.claim(server, for: "B"), .ownedElsewhere(sceneID: "A"))
        XCTAssertEqual(registry.owner(of: server), "A")
    }

    func testExplicitMoveTransfersAndReportsPreviousOwner() {
        var registry = TerminalSurfaceOwnership()
        _ = registry.claim(server, for: "A")
        XCTAssertEqual(registry.move(server, to: "B"), "A")
        XCTAssertEqual(registry.owner(of: server), "B")
        XCTAssertNil(registry.move(server, to: "B"))
    }

    func testLateReleaseFromOldWindowKeepsNewOwnersClaim() {
        var registry = TerminalSurfaceOwnership()
        _ = registry.claim(server, for: "A")
        registry.move(server, to: "B")
        registry.release(server, from: "A")
        XCTAssertEqual(registry.owner(of: server), "B")
        registry.release(server, from: "B")
        XCTAssertNil(registry.owner(of: server))
    }

    func testClosingAWindowFreesOnlyItsSurfaces() {
        var registry = TerminalSurfaceOwnership()
        _ = registry.claim(server, for: "A")
        _ = registry.claim(other, for: "B")
        XCTAssertEqual(registry.releaseAll(from: "A"), [server])
        XCTAssertNil(registry.owner(of: server))
        XCTAssertEqual(registry.owner(of: other), "B")
    }

    func testBackgroundingOneWindowSuspendsOnlyItsOwnSessions() {
        var registry = TerminalSurfaceOwnership()
        let unpresented = UUID()
        _ = registry.claim(server, for: "A")
        _ = registry.claim(other, for: "B")
        registry.sceneBecameActive("A")
        registry.sceneBecameActive("B")
        let all: Set<UUID> = [server, other, unpresented]

        XCTAssertEqual(registry.sceneEnteredBackground("A", allServers: all), [server])
        // The last window going away also suspends sessions nobody presents.
        XCTAssertEqual(registry.sceneEnteredBackground("B", allServers: all), [other, unpresented])
    }

    func testBecomingActiveResumesOwnAndUnpresentedOnly() {
        var registry = TerminalSurfaceOwnership()
        let unpresented = UUID()
        _ = registry.claim(server, for: "A")
        _ = registry.claim(other, for: "B")
        XCTAssertEqual(
            registry.serversToResume(forActive: "A", allServers: [server, other, unpresented]),
            [server, unpresented]
        )
    }

    func testForgettingASessionDropsItsOwner() {
        var registry = TerminalSurfaceOwnership()
        _ = registry.claim(server, for: "A")
        registry.forget(server)
        XCTAssertNil(registry.owner(of: server))
    }

    // MARK: - Capacity

    func testAdmissionAtTheLimit() {
        let existing = Set((0..<3).map { _ in UUID() })
        XCTAssertEqual(SessionAdmission.evaluate(existingServerIDs: existing, serverID: UUID(), limit: 3), .atCapacity)
        XCTAssertEqual(SessionAdmission.evaluate(existingServerIDs: existing, serverID: UUID(), limit: 4), .available)
    }

    func testAnExistingSessionIsAdmittedEvenAtTheLimit() {
        let id = UUID()
        XCTAssertEqual(SessionAdmission.evaluate(existingServerIDs: [id], serverID: id, limit: 1), .existing)
    }

    // MARK: - Per-scene routes

    private final class Store: @unchecked Sendable {
        var strings: [String: String] = [:]
        var adapter: DefaultsAdapter {
            var adapter = DefaultsAdapter.live
            adapter.string = { [self] key in strings[key] }
            adapter.setString = { [self] value, key in strings[key] = value }
            adapter.remove = { [self] key in strings.removeValue(forKey: key) }
            return adapter
        }
    }

    func testRoutesAreKeptPerScene() {
        let store = Store()
        let adapter = store.adapter
        RootRoutePersistence.save(.server(server), scene: "A", defaults: adapter)
        RootRoutePersistence.save(.server(other), scene: "B", defaults: adapter)
        XCTAssertEqual(RootRoutePersistence.load(scene: "A", defaults: adapter).id, server)
        XCTAssertEqual(RootRoutePersistence.load(scene: "B", defaults: adapter).id, other)

        RootRoutePersistence.clear(scene: "A", defaults: adapter)
        XCTAssertEqual(RootRoutePersistence.load(scene: "A", defaults: adapter).kind, .none)
        XCTAssertEqual(RootRoutePersistence.load(scene: "B", defaults: adapter).id, other)
    }

    func testSceneFallsBackToLegacyRouteOnlyUntilItLeaves() throws {
        // The key and the payload as version 3.0.0 wrote them, before routes were kept per window. They are
        // spelled out because installed copies still hold them: do not build them with the current code.
        let legacyKey = "termex.lastRootRoute"
        let legacyPayload = """
        {"kind":"server","id":"6F1C2B7E-3A54-4D0B-9E61-0C8A5D2F7B13",\
        "serverIDs":["6F1C2B7E-3A54-4D0B-9E61-0C8A5D2F7B13"],"updatedAt":799200000.5}
        """
        let legacyServer = try XCTUnwrap(UUID(uuidString: "6F1C2B7E-3A54-4D0B-9E61-0C8A5D2F7B13"))
        let store = Store()
        let adapter = store.adapter
        RootRoutePersistence.save(.server(other), scene: "B", defaults: adapter)
        let savedScenes = store.strings
        store.strings[legacyKey] = legacyPayload

        XCTAssertEqual(
            RootRoutePersistence.load(scene: "A", defaults: adapter),
            PersistedRootRoute(
                kind: .server,
                id: legacyServer,
                serverIDs: [legacyServer],
                updatedAt: Date(timeIntervalSinceReferenceDate: 799_200_000.5)
            )
        )
        XCTAssertEqual(RootRoutePersistence.load(scene: "B", defaults: adapter).id, other)

        RootRoutePersistence.clear(scene: "A", defaults: adapter)
        XCTAssertEqual(RootRoutePersistence.load(scene: "A", defaults: adapter), .none)
        XCTAssertEqual(RootRoutePersistence.load(scene: "C", defaults: adapter), .none)
        XCTAssertEqual(RootRoutePersistence.load(scene: "B", defaults: adapter).id, other)
        XCTAssertEqual(store.strings, savedScenes)
    }
}
