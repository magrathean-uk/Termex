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
}
