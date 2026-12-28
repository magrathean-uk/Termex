import Foundation
import XCTest
import TerminalKit

@MainActor
final class TerminalControllerSearchSessionTests: XCTestCase {
    func testClosingTheSearchKeepsQueryAndSelectedMatch() async {
        let controller = TerminalController()
        controller.feed(Data("alpha hit\nbravo hit\ncharlie\n".utf8))
        controller.search(for: "hit", debounce: 0)
        await waitUntil("results") { controller.searchState == .results }
        let selected = controller.selectSearchResult(at: 1)

        controller.suspendLiveSearch()
        XCTAssertEqual(controller.searchState, .idle)
        XCTAssertTrue(controller.currentSearchResults.isEmpty)
        XCTAssertFalse(controller.hasSelectedSearchMatch)
        XCTAssertEqual(controller.currentSearchQuery, "hit")

        controller.feed(Data("delta hit\n".utf8))
        controller.search(for: controller.currentSearchQuery, debounce: 0)
        // The search field reports the restored text as an edit; that must not start the search over.
        controller.search(for: "hit")
        await waitUntil("resumed") { controller.searchState == .results }
        XCTAssertEqual(controller.currentSearchResults.count, 3)
        XCTAssertEqual(controller.selectedSearchMatchID, selected?.id)
        XCTAssertEqual(controller.currentSearchIndex, 1)
    }

    func testResetForgetsQueryAndSelection() async {
        let controller = TerminalController()
        controller.feed(Data("alpha\nbravo\n".utf8))
        controller.search(for: "br", debounce: 0)
        await waitUntil("results") { controller.searchState == .results }
        controller.selectSearchResult(at: 0)

        controller.resetSearch()

        XCTAssertEqual(controller.currentSearchQuery, "")
        XCTAssertNil(controller.selectedSearchMatchID)
        XCTAssertTrue(controller.currentSearchResults.isEmpty)
        XCTAssertEqual(controller.currentSearchIndex, 0)
    }

    func testMatchNumberCountsMatchesLeftOutOfTheList() async {
        let controller = TerminalController()
        controller.feed(Data((0..<1200).map { "hit \($0)\n" }.joined().utf8))
        controller.search(for: "hit", debounce: 0)
        await waitUntil("results") { controller.searchState == .results }

        XCTAssertEqual(controller.currentSearchResults.count, 1000)
        XCTAssertEqual(controller.searchMatchCount, 1200)
        XCTAssertEqual(controller.selectPreviousSearchResult()?.preview, "hit 1199")
        XCTAssertEqual(controller.currentSearchMatchNumber, 1200)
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
        XCTAssertGreaterThanOrEqual(transcript.count, secondChunk.utf8.count)
        XCTAssertTrue(transcript.suffix(secondChunk.utf8.count).allSatisfy { $0 == UInt8(ascii: "b") })
    }

    /// The transcript holds 2 MiB and goes down to 256 KiB less than that when it is full.
    func testOneLargeOutputEventKeepsItsNewestPart() {
        let limit = 2 * 1024 * 1024
        for (sizes, expected) in [
            ([limit - 1], limit - 1), ([limit], limit), ([limit + 1], limit - 256 * 1024),
            ([256 * 1024, 1900 * 1024], limit - 256 * 1024), ([limit - 10, 22], limit - 256 * 1024)
        ] {
            let controller = TerminalController()
            for size in sizes { controller.feed(Data(repeating: UInt8(ascii: "a"), count: size - 3) + Data("end".utf8)) }
            let transcript = controller.exportTranscript()
            XCTAssertEqual(transcript.count, expected, "\(sizes)")
            XCTAssertEqual(String(decoding: transcript.suffix(4), as: UTF8.self), "aend", "\(sizes)")
        }
    }

    func testSearchFollowsTheLinesOfACutChunk() async {
        let controller = TerminalController()
        let lines = (0..<200_000).map { String(format: "%06d é filler\n", $0) }.joined()
        controller.feed(Data("start\n".utf8))
        controller.search(for: "199999", debounce: 0)
        await waitUntil("no match yet") { controller.searchState == .noMatches }
        controller.feed(Data(lines.utf8))
        await waitUntil("results") { controller.searchState == .results }

        XCTAssertEqual(controller.currentSearchResults.map(\.preview), ["199999 é filler"])
        XCTAssertEqual(controller.currentSearchResults.first?.offset, 6 + 199_999 * 17)
        // The first line that is left is whole.
        XCTAssertEqual(String(decoding: controller.exportTranscript(), as: UTF8.self).prefix(17).last, "\n")
    }
}
