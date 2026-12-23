import Foundation
import XCTest
@testable import Termex

final class LiveActivityPausedStateTests: XCTestCase {
    func testPausedStateClaimsNoLiveSessionOrProgress() {
        var state = TermexLiveActivityAttributes.ContentState(activeSessions: 1, runningTransfers: 1)
        state.transferBytesTransferred = 50
        state.transferBytesTotal = 100
        XCTAssertEqual(state.transferFraction, 0.5)

        state.isPaused = true
        XCTAssertNil(state.transferFraction)
        XCTAssertEqual(state.headline, "Termex is paused")
        XCTAssertEqual(state.detailLine, "Open Termex to continue")
        XCTAssertEqual(state.compactText, "Paused")
    }

    func testActivityOfAnEarlierVersionStillDecodes() throws {
        let json = #"{"activeSessions":1,"runningTransfers":0,"retryingTransfers":0}"#
        let state = try JSONDecoder().decode(TermexLiveActivityAttributes.ContentState.self, from: Data(json.utf8))
        XCTAssertNil(state.isPaused)
        XCTAssertEqual(state.headline, "1 SSH session")
    }
}
