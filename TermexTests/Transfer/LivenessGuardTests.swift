import XCTest
@testable import Termex

@MainActor
final class LivenessGuardTests: XCTestCase {
    func testHasActiveTransfersDrivesQuitConfirm() {
        let guarder = LivenessGuard()
        guarder.activeTransferCount = 0
        XCTAssertFalse(guarder.shouldConfirmQuit())

        guarder.activeTransferCount = 2
        XCTAssertTrue(guarder.shouldConfirmQuit())
    }

    func testBackgroundRequestsPauseInsteadOfCancel() {
        let guarder = LivenessGuard()
        var cancelled = false
        var paused = false
        guarder.cancelAllActive = { cancelled = true }
        guarder.pauseAllActive = { paused = true }
        guarder.activeTransferCount = 1

        guarder.handleAppDidEnterBackground()

        XCTAssertFalse(cancelled)
        XCTAssertFalse(paused)

        guarder.expireBackgroundTask()

        XCTAssertFalse(cancelled)
        XCTAssertTrue(paused)
    }
}
