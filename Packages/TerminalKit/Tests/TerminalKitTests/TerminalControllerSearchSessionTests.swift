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

    func testTranscriptTrimsLargeBuffersAndKeepsNewestOutput() {
        let controller = TerminalController()
        let firstChunk = String(repeating: "a", count: 1_600_000)
        let secondChunk = String(repeating: "b", count: 1_000_000)

        controller.feed(Data(firstChunk.utf8))
        controller.feed(Data(secondChunk.utf8))

        let transcript = controller.exportTranscript()
        XCTAssertLessThanOrEqual(transcript.count, 2 * 1024 * 1024)
        XCTAssertTrue(String(decoding: transcript.suffix(32), as: UTF8.self).allSatisfy { $0 == "b" })
    }
}
#endif
