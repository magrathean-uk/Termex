import XCTest
@testable import TerminalKit

final class TerminalRendererStatusTests: XCTestCase {
    private func activatedMetal() -> TerminalRendererTracker {
        var tracker = TerminalRendererTracker()
        XCTAssertEqual(tracker.request(.metalExperimental), .activateMetal)
        tracker.metalSetUpStarted()
        return tracker
    }

    func testMetalIsPendingUntilFirstFrame() {
        var tracker = activatedMetal()
        XCTAssertEqual(tracker.status.phase, .pending)
        XCTAssertNil(tracker.status.active)
        tracker.observe(.waitingForFirstFrame)
        XCTAssertEqual(tracker.status.phase, .pending)
        tracker.observe(.healthy)
        XCTAssertEqual(tracker.status.phase, .active)
        XCTAssertEqual(tracker.status.active, .metalExperimental)
    }

    func testRepeatedRequestsDoNotReactivate() {
        var tracker = activatedMetal()
        for _ in 0..<5 { XCTAssertEqual(tracker.request(.metalExperimental), .none) }
        tracker.observe(.healthy)
        XCTAssertEqual(tracker.request(.metalExperimental), .none)
    }

    func testExplicitCompatibilityStaysStable() {
        var tracker = TerminalRendererTracker()
        XCTAssertEqual(tracker.request(.swiftTerm), .none)
        XCTAssertEqual(tracker.status.active, .swiftTerm)
        XCTAssertEqual(tracker.status.phase, .active)
        XCTAssertFalse(tracker.observe(.healthy))
        XCTAssertEqual(tracker.status.active, .swiftTerm)
    }

    func testActivationFailureLatchesFallbackAcrossUpdates() {
        var tracker = activatedMetal()
        tracker.metalSetUpFailed(reason: "no device")
        XCTAssertEqual(tracker.status.phase, .fallback)
        XCTAssertEqual(tracker.status.active, .swiftTerm)
        XCTAssertEqual(tracker.status.reason, "no device")
        XCTAssertEqual(tracker.request(.metalExperimental), .none)
        XCTAssertTrue(tracker.status.canRetryMetal)
    }

    func testRuntimeRecoveryThenFallbackIsLatched() {
        var tracker = activatedMetal()
        tracker.observe(.healthy)
        tracker.observe(.recovering)
        XCTAssertEqual(tracker.status.phase, .recovering)
        tracker.observe(.healthy)
        XCTAssertEqual(tracker.status.phase, .active)
        tracker.observe(.recovering)
        tracker.observe(.fellBack)
        XCTAssertEqual(tracker.status.phase, .fallback)
        XCTAssertNotNil(tracker.status.reason)
        XCTAssertEqual(tracker.request(.metalExperimental), .none)
        // A stale frame report cannot undo the fallback.
        tracker.observe(.healthy)
        XCTAssertEqual(tracker.status.phase, .fallback)
    }

    func testRetryChangesReportedStateOnlyOnSuccess() {
        var tracker = activatedMetal()
        tracker.observe(.fellBack)
        let before = tracker.status
        XCTAssertEqual(tracker.retry(), .activateMetal)
        XCTAssertEqual(tracker.status, before)
        tracker.observe(.waitingForFirstFrame)
        XCTAssertEqual(tracker.status, before)
        tracker.observe(.healthy)
        XCTAssertEqual(tracker.status.phase, .active)
        XCTAssertEqual(tracker.status.active, .metalExperimental)
        XCTAssertEqual(tracker.retry(), .none)
    }

    func testFailedRetryKeepsFallbackWithNewReason() {
        var tracker = activatedMetal()
        tracker.observe(.fellBack)
        XCTAssertEqual(tracker.retry(), .activateMetal)
        tracker.metalSetUpStarted()
        tracker.metalSetUpFailed(reason: "still broken")
        XCTAssertEqual(tracker.status.phase, .fallback)
        XCTAssertEqual(tracker.status.reason, "still broken")
        XCTAssertEqual(tracker.request(.metalExperimental), .none)
    }

    func testChangedPreferenceIsANewOpportunity() {
        var tracker = activatedMetal()
        tracker.observe(.fellBack)
        XCTAssertEqual(tracker.request(.swiftTerm), .deactivateMetal)
        XCTAssertEqual(tracker.request(.metalExperimental), .activateMetal)
        XCTAssertEqual(tracker.status.phase, .pending)
    }

    func testRetryBeforeWindowStillAwaitsActivation() {
        var tracker = activatedMetal()
        tracker.observe(.fellBack)
        XCTAssertFalse(tracker.awaitsActivation)
        _ = tracker.retry()
        XCTAssertTrue(tracker.awaitsActivation)
    }
}
