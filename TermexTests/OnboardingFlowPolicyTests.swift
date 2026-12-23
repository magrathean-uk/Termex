import XCTest
@testable import Termex

final class OnboardingFlowPolicyTests: XCTestCase {
    func testProgressCountsEveryStepInOrder() {
        for (step, position) in [(OnboardingStep.welcome, 1), (.server, 2), (.finish, 3)] {
            XCTAssertEqual(OnboardingFlowPolicy.progress(for: step)?.current, position)
            XCTAssertEqual(OnboardingFlowPolicy.progress(for: step)?.total, 3)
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
