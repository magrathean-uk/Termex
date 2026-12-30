#if !DEBUG
import XCTest
@testable import Termex

@MainActor
final class TransferUITestFixturesTests: XCTestCase {
    func testReleaseBuildSeedsNothing() {
        let rows = TransferUITestFixtures.active(isEnabled: true) + TransferUITestFixtures.recent(isEnabled: true)
        XCTAssertTrue(rows.isEmpty)
    }
}
#endif
