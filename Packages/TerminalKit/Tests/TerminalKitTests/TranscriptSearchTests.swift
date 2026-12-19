import XCTest
@testable import TerminalKit

final class TranscriptSearchTests: XCTestCase {
    private func snapshot(_ text: String, start: Int = 0) -> TranscriptSnapshot {
        // Split across chunks to prove chunk boundaries do not matter.
        let bytes = Array(text.utf8)
        let mid = bytes.count / 2
        return TranscriptSnapshot(chunks: [Data(bytes[..<mid]), Data(bytes[mid...])], startOffset: start)
    }

    func testEscapeSequencesAreNotSearchable() throws {
        let text = "\u{1B}[31mred\u{1B}[0m text\r\n\u{1B}]0;title\u{07}prompt$ ls\n"
        let lines = try TranscriptSearchIndexer.readableLines(in: Data(text.utf8), startOffset: 0)
        XCTAssertEqual(lines.map(\.text), ["red text", "prompt$ ls"])
        XCTAssertTrue(try TranscriptSearchIndexer.search(snapshot: snapshot(text), query: "31m").isEmpty)
        XCTAssertTrue(try TranscriptSearchIndexer.search(snapshot: snapshot(text), query: "title").isEmpty)
        XCTAssertEqual(try TranscriptSearchIndexer.search(snapshot: snapshot(text), query: "RED").count, 1)
    }

    func testMatchIdentityIsStableAsHistoryIsTrimmed() throws {
        let full = "alpha\nbravo needle\ncharlie\ndelta needle\n"
        let before = try TranscriptSearchIndexer.search(snapshot: snapshot(full), query: "needle")
        XCTAssertEqual(before.map(\.preview), ["bravo needle", "delta needle"])

        let dropped = "alpha\n".utf8.count
        let trimmed = String(full.dropFirst("alpha\n".count))
        let after = try TranscriptSearchIndexer.search(snapshot: snapshot(trimmed + "echo needle\n", start: dropped), query: "needle")
        XCTAssertEqual(after.count, 3)
        XCTAssertEqual(after[0].id, before[0].id)
        XCTAssertEqual(after[1].id, before[1].id)
        XCTAssertNotEqual(after[0].lineIndex, before[0].lineIndex)
        XCTAssertEqual(Set(after.map(\.id)).count, 3)
    }

    func testCancellationStopsIndexing() {
        let big = String(repeating: "line of output\n", count: 200_000)
        let task = Task.detached { try TranscriptSearchIndexer.search(snapshot: TranscriptSnapshot(chunks: [Data(big.utf8)], startOffset: 0), query: "zzz") }
        task.cancel()
        let result = expectation(description: "done")
        Task {
            if case .failure(let error) = await task.result { XCTAssertTrue(error is CancellationError) }
            result.fulfill()
        }
        wait(for: [result], timeout: 10)
    }

    func testRetentionLimitSizedTranscriptIsProcessedInBoundedTime() throws {
        let line = "2024-01-01 12:00:00 INFO request handled path=/api/v1/items id=12345\n"
        let text = String(repeating: line, count: (2 * 1024 * 1024) / line.utf8.count)
        let start = Date()
        let results = try TranscriptSearchIndexer.search(snapshot: snapshot(text), query: "ITEMS")
        XCTAssertGreaterThan(results.count, 1000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 30)
    }

    func testRevealResolverOnlyReturnsGenuineBufferRows() {
        let rows = ["$ build", "error: boom", "ok", "error: boom", ""]
        XCTAssertEqual(TranscriptRevealResolver.row(in: rows, query: "boom", preview: "error: boom", laterIdenticalMatches: 0), 3)
        XCTAssertEqual(TranscriptRevealResolver.row(in: rows, query: "boom", preview: "error: boom", laterIdenticalMatches: 1), 1)
        // Older occurrence that has scrolled out of the buffer: no row, so only the excerpt is shown.
        XCTAssertNil(TranscriptRevealResolver.row(in: rows, query: "boom", preview: "error: boom", laterIdenticalMatches: 2))
        XCTAssertNil(TranscriptRevealResolver.row(in: rows, query: "missing", preview: "missing", laterIdenticalMatches: 0))
    }
}
