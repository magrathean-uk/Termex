import XCTest
@testable import Termex

final class ImportListSupportTests: XCTestCase {
    private func server(_ name: String, host: String, port: Int = 22, user: String) -> ServerProfile {
        ServerProfile(name: name, hostname: host, port: port, username: user, authModeRaw: AuthMode.auto.rawValue)
    }

    private func device(_ id: String, host: String) -> TailnetDevice {
        TailnetDevice(id: id, nodeID: id, name: host, hostname: nil, addresses: [], blocksIncomingConnections: false, authorized: true)
    }

    func testMatcherIgnoresHostCaseAndTrailingDotButNotPortOrUserCase() {
        let saved = [server("Mac", host: "Mac.local", port: 2222, user: "Deploy")]
        XCTAssertNotNil(SavedServerMatcher.savedServer(host: "mac.LOCAL.", port: 2222, user: "Deploy", in: saved))
        XCTAssertNil(SavedServerMatcher.savedServer(host: "mac.local", port: 22, user: "Deploy", in: saved))
        XCTAssertNil(SavedServerMatcher.savedServer(host: "mac.local", port: 2222, user: "deploy", in: saved))
        XCTAssertNotNil(SavedServerMatcher.savedServer(host: "mac.local", port: 2222, user: "deploy", caseSensitiveUser: false, in: saved))
        // Unknown user (Bonjour) matches any saved user at that endpoint.
        XCTAssertNotNil(SavedServerMatcher.savedServer(host: "mac.local", port: 2222, user: nil, in: saved))
        XCTAssertNil(SavedServerMatcher.savedServer(host: "  ", port: 22, user: nil, in: saved))
    }

    func testTailnetCandidateCarriesSavedName() {
        let saved = [server("Build box", host: "Builder.ts.net", user: "root")]
        let candidate = TailnetServerImportPlanner.candidate(
            from: device("n1", host: "builder.ts.net"), username: "root", existingServers: saved
        )
        XCTAssertEqual(candidate?.isDuplicate, true)
        XCTAssertEqual(candidate?.savedName, "Build box")
    }

    func testPlanSkipsSavedRepeatedAndUnresolvedWithReasons() {
        let saved = [server("Saved", host: "a.ts.net", user: "root")]
        let devices = [
            device("a", host: "a.ts.net"),
            device("b", host: "b.ts.net"),
            device("c", host: "B.ts.net"),
            TailnetDevice(id: "d", nodeID: "d", name: "d.ts.net", blocksIncomingConnections: true, authorized: true),
        ]
        let plan = TailnetImportPlan.plan(
            selectedIDs: ["a", "b", "c", "d", "gone"],
            devices: devices,
            username: "root",
            existingServers: saved
        )
        XCTAssertEqual(plan.toImport.map(\.id), ["b"])
        let reasons = Dictionary(uniqueKeysWithValues: plan.skipped.map { ($0.id, $0.reason) })
        XCTAssertEqual(reasons["a"], "Already saved as Saved.")
        XCTAssertEqual(reasons["c"], "Same destination as another selected device.")
        XCTAssertNotNil(reasons["d"])
        XCTAssertEqual(reasons["gone"], "No longer in the fetched device list.")
    }

    func testOutcomeCountsAndRetainedSelection() {
        var outcome = ImportOutcome(imported: 2)
        outcome.skipped = [.init(id: "s", label: "S", reason: "Already saved.")]
        outcome.failed = [.init(id: "f", label: "F", reason: "Disk full.")]
        XCTAssertEqual(outcome.summary, "2 imported, 1 skipped, 1 failed.")
        XCTAssertEqual(outcome.retainedSelectionIDs, ["s", "f"])
        XCTAssertTrue(outcome.hasProblems)
        XCTAssertFalse(ImportOutcome(imported: 1).hasProblems)
    }

    func testDevicesWithoutIdentityShareOneStableID() {
        XCTAssertEqual(TailnetDevice(id: "").stableID, TailnetDevice(id: " ").stableID)
    }

    @MainActor
    func testDiscoveryIsSearchingNotEmptyUntilResultsArrive() {
        XCTAssertEqual(SharedServerDiscovery.readyState(hasServices: false, hasDeliveredResults: false), .searching)
        XCTAssertEqual(SharedServerDiscovery.readyState(hasServices: false, hasDeliveredResults: true), .empty)
        XCTAssertEqual(SharedServerDiscovery.readyState(hasServices: true, hasDeliveredResults: false), .ready)
    }
}
