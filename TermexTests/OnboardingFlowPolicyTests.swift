import XCTest
@testable import Termex

final class OnboardingFlowPolicyTests: XCTestCase {
    func testAuthenticationNeedsASecret() {
        let cases: [(name: String, mode: AuthMode, password: String, keys: [String], expected: String?)] = [
            ("key missing", .key, "", [], "Key auth requires at least one selected or imported key."),
            ("key selected", .key, "", ["key-1"], nil),
            ("auto missing", .auto, "", [], "Auto auth requires a password or at least one selected/imported key."),
            ("auto password", .auto, "secret", [], nil),
            ("auto key", .auto, "", ["key-1"], nil),
        ]
        for item in cases {
            XCTAssertEqual(OnboardingAuthenticationValidation.message(
                authMode: item.mode, password: item.password, selectedKeyIDs: item.keys
            ), item.expected, item.name)
        }
    }

    func testLeavingAsksOnlyWhenSomethingWasEntered() {
        var form = ServerProfileDraftBuilder(
            name: "", hostname: " ", port: "22", username: "", password: "", authMode: .password,
            selectedKeyIDs: [], selectedCertificateIDs: [], identitiesOnly: false, portForwards: [],
            jumpHost: .direct, usePersistentTmux: true
        )
        XCTAssertFalse(form.hasEnteredDetails)

        form.hostname = "server.example"
        XCTAssertTrue(form.hasEnteredDetails)

        form.hostname = ""
        var jump = ServerProfileDraftBuilder.JumpHostFields(
            name: "", hostname: "", port: "22", username: "", password: "", authMode: .password,
            selectedKeyIDs: [], selectedCertificateIDs: [], identitiesOnly: false
        )
        form.jumpHost = .custom(jump)
        XCTAssertFalse(form.hasEnteredDetails)
        jump.hostname = "jump.example"
        form.jumpHost = .custom(jump)
        XCTAssertTrue(form.hasEnteredDetails)
    }
}
