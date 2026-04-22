import XCTest
@testable import Termex

final class RootRouteRestoreCoordinatorTests: XCTestCase {
    func testResumeTargetWinsWhenItIsNewerThanPersistedWorkplaceRoute() {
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
        XCTAssertTrue(RootRouteRestoreCoordinator.routeMatchesResumeTarget(route, target: target))
    }

    func testInitialRestoreDelayRequiresMissingServersAndPendingRouteState() {
        XCTAssertFalse(
            RootRouteRestoreCoordinator.shouldDelayInitialRouteRestore(
                hasServers: true,
                resumeTarget: nil,
                route: .none
            )
        )
        XCTAssertTrue(
            RootRouteRestoreCoordinator.shouldDelayInitialRouteRestore(
                hasServers: false,
                resumeTarget: nil,
                route: PersistedRootRoute(
                    kind: .server,
                    id: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!,
                    serverIDs: [],
                    updatedAt: Date(timeIntervalSince1970: 100)
                )
            )
        )
    }
}
