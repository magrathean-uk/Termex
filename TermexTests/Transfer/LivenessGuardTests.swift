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

    func testBackgroundCancelsActiveTransfers() {
        let guarder = LivenessGuard()
        var cancelled = false
        guarder.cancelAllActive = { cancelled = true }

        guarder.handleAppDidEnterBackground()

        XCTAssertTrue(cancelled)
    }
}
