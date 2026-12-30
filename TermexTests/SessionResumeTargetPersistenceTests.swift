import Foundation
import XCTest
@testable import Termex

final class SessionResumeTargetPersistenceTests: XCTestCase {
    func testPruningServersPreservesValidTmuxWorkspaceAndSession() {
        let retainedServerID = UUID()
        let removedServerID = UUID()
        let workspaceID = UUID()
        let target = ResumeTarget(
            serverIDs: [removedServerID, retainedServerID],
            primaryServerID: removedServerID,
            disposition: .tmux(
                serverID: retainedServerID,
                workspaceID: workspaceID,
                sessionName: "build"
            ),
            expectsPersistentTmux: true,
            lastUpdatedAt: Date(timeIntervalSince1970: 100)
        )

        let pruned = target.retainingOnlyServers(in: [retainedServerID])

        XCTAssertEqual(pruned?.serverIDs, [retainedServerID])
        XCTAssertEqual(pruned?.primaryServerID, retainedServerID)
        XCTAssertEqual(
            pruned?.disposition,
            .tmux(serverID: retainedServerID, workspaceID: workspaceID, sessionName: "build")
        )
    }
}
