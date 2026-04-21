#if canImport(UIKit)
import XCTest
@testable import TerminalKit

final class TerminalControllerSearchSessionTests: XCTestCase {
    func testSuspendLiveSearchClearsQueryAndResults() {
        let controller = TerminalController()
        controller.feed(Data("alpha\nbravo\ncharlie\n".utf8))

        let results = controller.search(for: "br")
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(controller.currentSearchQuery, "br")

        controller.suspendLiveSearch()

        XCTAssertEqual(controller.currentSearchQuery, "")
        XCTAssertTrue(controller.currentSearchResults.isEmpty)
        XCTAssertEqual(controller.currentSearchIndex, 0)
    }
}
#endif
