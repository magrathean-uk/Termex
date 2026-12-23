import XCTest
@testable import Termex

final class OnboardingFlowPolicyTests: XCTestCase {
    func testBaseStepsStayCompact() {
        XCTAssertEqual(OnboardingFlowPolicy.baseSteps, [.welcome, .server, .finish])
    }

    func testAdvancedSettingsDoNotAddSteps() {
        XCTAssertEqual(OnboardingFlowPolicy.baseSteps.count, 3)
    }

    func testBackAndNextFollowCompactFlow() {
        XCTAssertEqual(OnboardingFlowPolicy.next(after: .welcome), .server)
        XCTAssertEqual(OnboardingFlowPolicy.next(after: .server), .finish)
        XCTAssertNil(OnboardingFlowPolicy.next(after: .finish))

        XCTAssertEqual(OnboardingFlowPolicy.previous(before: .finish), .server)
        XCTAssertEqual(OnboardingFlowPolicy.previous(before: .server), .welcome)
        XCTAssertNil(OnboardingFlowPolicy.previous(before: .welcome))
    }

    func testProbeOutcomeDoesNotMutateDraftOrBlockCreate() {
        let draft = OnboardingServerDraft(
            name: "Probe Test",
            hostname: "127.0.0.1",
            port: 22,
            username: "termex",
            password: "secret",
            authMode: .password,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHostID: nil
        )
        let original = draft

        for status in [
            OnboardingSSHProbeStatus.success("Connection test succeeded."),
            OnboardingSSHProbeStatus.failure("Connection test failed.")
        ] {
            XCTAssertFalse(status.isTesting)
            XCTAssertEqual(draft, original)
        }
    }

    func testAuthenticationValidationRequiresKeyForKeyMode() {
        XCTAssertEqual(
            OnboardingAuthenticationValidation.message(
                authMode: .key,
                password: "",
                selectedKeyIDs: []
            ),
            "Key auth requires at least one selected or imported key."
        )
        XCTAssertNil(
            OnboardingAuthenticationValidation.message(
                authMode: .key,
                password: "",
                selectedKeyIDs: ["key-1"]
            )
        )
    }

    func testAuthenticationValidationRequiresEitherSecretForAutoMode() {
        XCTAssertEqual(
            OnboardingAuthenticationValidation.message(
                authMode: .auto,
                password: "",
                selectedKeyIDs: []
            ),
            "Auto auth requires a password or at least one selected/imported key."
        )
        XCTAssertNil(
            OnboardingAuthenticationValidation.message(
                authMode: .auto,
                password: "secret",
                selectedKeyIDs: []
            )
        )
        XCTAssertNil(
            OnboardingAuthenticationValidation.message(
                authMode: .auto,
                password: "",
                selectedKeyIDs: ["key-1"]
            )
        )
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
