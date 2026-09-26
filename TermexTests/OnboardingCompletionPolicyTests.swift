import XCTest
@testable import Termex

final class OnboardingCompletionPolicyTests: XCTestCase {
    func testFailedSaveWithRetainedDraftStaysOnboarding() {
        XCTAssertEqual(
            OnboardingCompletionPolicy.outcome(savedServerID: nil, hasPendingDraft: true),
            .stayOnboarding
        )
    }

    func testSuccessfulSaveEntersRootAndPreservesAutoOpenTarget() {
        let serverID = UUID()

        XCTAssertEqual(
            OnboardingCompletionPolicy.outcome(savedServerID: serverID, hasPendingDraft: false),
            .enterRoot(serverID: serverID)
        )
    }

    func testAddLaterEntersRootWithoutAnAutoOpenTarget() {
        XCTAssertEqual(
            OnboardingCompletionPolicy.outcome(savedServerID: nil, hasPendingDraft: false),
            .enterRoot(serverID: nil)
        )
    }
}
