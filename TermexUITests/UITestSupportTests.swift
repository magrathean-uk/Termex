import XCTest

/// Checks the helpers of the UI tests themselves. Starts no app and needs no server.
final class UITestSupportTests: XCTestCase {
    func testTerminalIsReadyOnlyWhenTheExpectedServerIsConnected() {
        XCTAssertEqual(TerminalReadiness(closeLabel: "Disconnect").state, .ready)
        XCTAssertEqual(TerminalReadiness(closeLabel: "Close Session").state, .waiting)
        // Another server is connected, so no bar has the expected title.
        XCTAssertEqual(TerminalReadiness(closeLabel: nil).state, .waiting)
    }

    func testVisibleFailureCountsBeforeAConnectedTerminal() {
        XCTAssertEqual(TerminalReadiness(showsConnectionError: true, closeLabel: "Disconnect").state, .failed)
        XCTAssertEqual(TerminalReadiness(offersReconnect: true, closeLabel: "Disconnect").state, .failed)
        XCTAssertEqual(TerminalReadiness(offersReconnect: true).state, .failed)
    }
}
