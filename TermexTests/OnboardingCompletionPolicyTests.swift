import XCTest
@testable import Termex

final class OnboardingCompletionPolicyTests: XCTestCase {
    func testOutcomeAfterSetup() {
        let serverID = UUID()
        let cases: [(name: String, saved: UUID?, pending: Bool, expected: OnboardingCompletionPolicy.Outcome)] = [
            ("failed save", nil, true, .stayOnboarding),
            ("saved server", serverID, false, .enterRoot(serverID: serverID)),
            ("add later", nil, false, .enterRoot(serverID: nil)),
        ]
        for item in cases {
            XCTAssertEqual(OnboardingCompletionPolicy.outcome(savedServerID: item.saved, hasPendingDraft: item.pending),
                           item.expected, item.name)
        }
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
