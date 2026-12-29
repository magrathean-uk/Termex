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

    func testCertificateLaunchValuesMatchTheExpectedOnes() throws {
        let names: [(configured: String?, expected: String)] = [
            (nil, "test_id_ed25519-cert.pub"),
            (" ", "test_id_ed25519-cert.pub"),
            ("demo-cert", "demo-cert"),
            (" demo-cert\n", "demo-cert")
        ]
        for name in names {
            var values = [
                "TERMEX_UI_TEST_CERT_HOST": "192.0.2.1",
                "TERMEX_UI_TEST_CERT_USERNAME": "demo",
                "TERMEX_UI_TEST_CERT_TEXT": "example certificate"
            ]
            values["TERMEX_UI_TEST_CERT_NAME"] = name.configured
            let certificate = try XCTUnwrap(LiveSSHCertificateConfiguration.load { values[$0] })
            XCTAssertEqual(certificate.certName, name.expected)
            XCTAssertEqual(certificate.launchEnvironment, [
                "TERMEX_UI_TEST_CERT_NAME": name.expected,
                "TERMEX_UI_TEST_CERT_TEXT": "example certificate"
            ])
        }
    }
}
