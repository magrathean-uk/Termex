import XCTest
@testable import Termex

final class RootRouteRestoreCoordinatorTests: XCTestCase {
    func testNewerResumeTargetWinsOnlyOverAWorkplaceRouteThatNamesNoServers() {
        let serverID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let workplaceID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let route = PersistedRootRoute(
            kind: .workplace,
            id: workplaceID,
            serverIDs: [],
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        let target = ResumeTarget(
            serverIDs: [serverID],
            primaryServerID: serverID,
            disposition: .tmux(serverID: serverID, workspaceID: nil, sessionName: nil),
            expectsPersistentTmux: true,
            lastUpdatedAt: Date(timeIntervalSince1970: 200)
        )

        XCTAssertTrue(RootRouteRestoreCoordinator.shouldRestoreResumeTarget(target, over: route))

        // The user closed the last pane: the workplace itself is still where they were.
        let emptied = PersistedRootRoute(
            kind: .workplace,
            id: workplaceID,
            serverIDs: [],
            closedServerIDs: [serverID],
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        XCTAssertFalse(RootRouteRestoreCoordinator.shouldRestoreResumeTarget(target, over: emptied))
    }

    func testMatchingPersistedServerRouteSuppressesEquivalentResumeTarget() {
        let serverID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let route = PersistedRootRoute(
            kind: .server,
            id: serverID,
            serverIDs: [serverID],
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        let target = ResumeTarget(
            serverIDs: [serverID],
            primaryServerID: serverID,
            disposition: .tmux(serverID: serverID, workspaceID: nil, sessionName: nil),
            expectsPersistentTmux: true,
            lastUpdatedAt: Date(timeIntervalSince1970: 200)
        )

        XCTAssertFalse(RootRouteRestoreCoordinator.shouldRestoreResumeTarget(target, over: route))
    }

    func testSavedRouteWinsOverNewerTargetWithTheSessionsOfOtherWindows() {
        let ids = (0..<3).map { _ in UUID() }
        let target = ResumeTarget(
            serverIDs: ids,
            primaryServerID: ids[2],
            expectsPersistentTmux: true,
            lastUpdatedAt: Date(timeIntervalSince1970: 200)
        )
        func route(to id: UUID) -> PersistedRootRoute {
            PersistedRootRoute(kind: .server, id: id, serverIDs: [id], updatedAt: Date(timeIntervalSince1970: 100))
        }

        XCTAssertFalse(RootRouteRestoreCoordinator.shouldRestoreResumeTarget(target, over: route(to: ids[2])))
        // A plain shell is never in the record.
        XCTAssertFalse(RootRouteRestoreCoordinator.shouldRestoreResumeTarget(target, over: route(to: UUID())))
        let workspace = PersistedRootRoute(
            kind: .workspace,
            id: nil,
            serverIDs: [ids[0], ids[1]],
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        XCTAssertFalse(RootRouteRestoreCoordinator.shouldRestoreResumeTarget(target, over: workspace))
        XCTAssertTrue(RootRouteRestoreCoordinator.shouldRestoreResumeTarget(target, over: .none))
    }

    func testUncoveredTargetLeavesOutOtherWindowsAndOpenSessions() {
        let ids = (0..<4).map { _ in UUID() }
        let target = ResumeTarget(
            serverIDs: ids,
            primaryServerID: ids[0],
            expectsPersistentTmux: true,
            lastUpdatedAt: Date(timeIntervalSince1970: 200)
        )
        let uncovered = RootRouteRestoreCoordinator.uncovered(
            target,
            by: [.server(ids[0]), .none],
            openServerIDs: [ids[2]]
        )
        XCTAssertEqual(uncovered?.serverIDs, [ids[1], ids[3]])
        XCTAssertEqual(uncovered?.primaryServerID, ids[3])
        XCTAssertNil(RootRouteRestoreCoordinator.uncovered(target, by: [.workspace(ids)], openServerIDs: []))
    }

    func testWorkspaceBuiltFromTargetStartsWithPrimaryServerAndMatchesItLater() {
        let ids = (0..<3).map { _ in UUID() }
        let target = ResumeTarget(
            serverIDs: ids,
            primaryServerID: ids[2],
            expectsPersistentTmux: true,
            lastUpdatedAt: Date(timeIntervalSince1970: 200)
        )
        let workspaceIDs = RootRouteRestoreCoordinator.workspaceServerIDs(for: target)
        XCTAssertEqual(workspaceIDs, [ids[2], ids[0], ids[1]])

        let route = PersistedRootRoute(
            kind: .workspace,
            id: nil,
            serverIDs: workspaceIDs,
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        XCTAssertFalse(RootRouteRestoreCoordinator.shouldRestoreResumeTarget(target, over: route))
    }

    func testInitialRestoreDelayRequiresMissingServersAndPendingRouteState() {
        let serverID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
        let route = PersistedRootRoute(
            kind: .server,
            id: serverID,
            serverIDs: [],
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        let target = ResumeTarget(
            serverIDs: [serverID],
            primaryServerID: serverID,
            expectsPersistentTmux: true,
            lastUpdatedAt: Date(timeIntervalSince1970: 200)
        )
        func delays(hasServers: Bool, _ target: ResumeTarget?, _ route: PersistedRootRoute) -> Bool {
            RootRouteRestoreCoordinator.shouldDelayInitialRouteRestore(
                hasServers: hasServers,
                resumeTarget: target,
                route: route
            )
        }

        XCTAssertTrue(delays(hasServers: false, nil, route))
        XCTAssertTrue(delays(hasServers: false, target, .none))
        XCTAssertFalse(delays(hasServers: true, target, route), "nothing is missing once the servers are there")
        XCTAssertFalse(delays(hasServers: false, nil, .none), "there is nothing to wait for")
    }
}
