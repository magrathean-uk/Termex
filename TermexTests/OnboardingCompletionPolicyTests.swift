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

    func testFailedSaveNamesItsReason() {
        let error = ServerProfileWriterError.invalidJumpHost("This jump host creates a connection loop.")
        let message = OnboardingCompletionPolicy.saveErrorMessage(for: error)
        XCTAssertTrue(message.hasPrefix("This jump host creates a connection loop."), message)
    }

    func testMissingCredentialIsReportedOnceUntilItIsLostAgain() {
        let password = MissingLocalSecretReference(kind: .serverPassword, recordID: UUID(), recordName: "Office")
        let key = MissingLocalSecretReference(kind: .privateKey, recordID: UUID(), recordName: "Work")

        let first = MissingLocalSecretsReport(current: [password], reported: "")
        XCTAssertEqual(first.newGaps, [password])
        let nextLaunch = MissingLocalSecretsReport(current: [password], reported: first.reported)
        XCTAssertEqual(nextLaunch.newGaps, [])
        let another = MissingLocalSecretsReport(current: [password, key], reported: nextLaunch.reported)
        XCTAssertEqual(another.newGaps, [key])

        let restored = MissingLocalSecretsReport(current: [key], reported: another.reported)
        XCTAssertEqual(restored.newGaps, [])
        let lostAgain = MissingLocalSecretsReport(current: [password, key], reported: restored.reported)
        XCTAssertEqual(lostAgain.newGaps, [password])
    }
}
