import Darwin
import XCTest

final class ChildExitStatusTests: XCTestCase {
    /// The test process is not its own child, so there is nothing to wait for.
    func testAFailedWaitIsNotAnExit() {
        XCTAssertThrowsError(try childExitStatus(of: getpid())) {
            XCTAssertEqual($0 as? ChildExitFailure, .waitFailed(errno: ECHILD))
        }
    }
}
