#if canImport(UIKit)
import XCTest
@testable import TerminalKit

@MainActor
final class TerminalControllerSearchSessionTests: XCTestCase {
    func testSuspendLiveSearchClearsQueryAndResults() async {
        let controller = TerminalController()
        controller.feed(Data("alpha\nbravo\ncharlie\n".utf8))

        controller.search(for: "br", debounce: 0)
        XCTAssertEqual(controller.currentSearchQuery, "br")
        await waitUntil("results") { controller.searchState == .results }
        XCTAssertEqual(controller.currentSearchResults.count, 1)

        controller.suspendLiveSearch()

        XCTAssertEqual(controller.currentSearchQuery, "")
        XCTAssertTrue(controller.currentSearchResults.isEmpty)
        XCTAssertEqual(controller.currentSearchIndex, 0)
    }

    private func waitUntil(_ description: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), description)
    }

    func testSearchPublishesResultsAsynchronouslyAfterSearchingState() async {
        let controller = TerminalController()
        controller.feed(Data("alpha\nbravo\ncharlie\n".utf8))

        controller.search(for: "br", debounce: 0)
        XCTAssertEqual(controller.searchState, .searching)
        XCTAssertTrue(controller.currentSearchResults.isEmpty)

        await waitUntil("results") { controller.searchState == .results }
        XCTAssertEqual(controller.currentSearchResults.map(\.preview), ["bravo"])
        XCTAssertFalse(controller.hasSelectedSearchMatch)
    }

    func testNoMatchesOnlyAfterSearchCompletes() async {
        let controller = TerminalController()
        controller.feed(Data("alpha\n".utf8))

        controller.search(for: "zzz", debounce: 0)
        XCTAssertEqual(controller.searchState, .searching)

        await waitUntil("completed") { controller.searchState == .noMatches }
    }

    func testRapidEditsNeverPublishAnOlderQuery() async {
        let controller = TerminalController()
        controller.feed(Data("apple\nbanana\n".utf8))

        controller.search(for: "apple", debounce: 0.05)
        controller.search(for: "banana", debounce: 0.05)
        XCTAssertEqual(controller.searchState, .searching)
        XCTAssertTrue(controller.currentSearchResults.isEmpty)

        await waitUntil("latest query") { controller.searchState == .results }
        XCTAssertEqual(controller.currentSearchQuery, "banana")
        XCTAssertEqual(controller.currentSearchResults.map(\.preview), ["banana"])
    }

    func testSelectionStaysAnchoredWhileOutputContinues() async {
        let controller = TerminalController()
        controller.feed(Data("first hit\nsecond hit\n".utf8))
        controller.search(for: "hit", debounce: 0)
        await waitUntil("results") { controller.searchState == .results }

        let selected = controller.selectSearchResult(at: 1)
        XCTAssertEqual(selected?.preview, "second hit")
        // No terminal view is attached: nothing in the buffer, so the excerpt is labelled as history.
        XCTAssertEqual(controller.searchReveal, .earlierHistory(selected!))

        controller.feed(Data("zero hit\nanother hit\n".utf8))
        await waitUntil("refresh") { controller.currentSearchResults.count == 4 }
        XCTAssertEqual(controller.currentSearchResults[controller.currentSearchIndex].preview, "second hit")
    }

    func testContinuousOutputDoesNotPostponeRefreshIndefinitely() async {
        let controller = TerminalController()
        controller.feed(Data("start needle\n".utf8))
        controller.search(for: "needle", debounce: 0)
        await waitUntil("results") { controller.searchState == .results }

        controller.feed(Data("late needle\n".utf8))
        let deadline = Date().addingTimeInterval(3)
        while controller.currentSearchResults.count < 2, Date() < deadline {
            controller.feed(Data("noise\n".utf8)) // output arrives continuously
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(controller.currentSearchResults.count, 2)
    }

    func testResetCancelsInFlightSearch() async {
        let controller = TerminalController()
        controller.feed(Data("alpha\n".utf8))
        controller.search(for: "alpha", debounce: 0.05)
        controller.resetSearch()
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(controller.searchState, .idle)
        XCTAssertTrue(controller.currentSearchResults.isEmpty)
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
