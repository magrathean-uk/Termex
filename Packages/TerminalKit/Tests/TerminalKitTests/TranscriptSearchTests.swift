import Foundation
import XCTest
@testable import TerminalKit

final class TranscriptSearchTests: XCTestCase {
    private func snapshot(_ text: String, start: Int = 0) -> TranscriptSnapshot {
        // Split across chunks to prove chunk boundaries do not matter.
        let bytes = Array(text.utf8)
        let mid = bytes.count / 2
        return TranscriptSnapshot(chunks: [Data(bytes[..<mid]), Data(bytes[mid...])], startOffset: start)
    }

    private func search(_ snapshot: TranscriptSnapshot, _ query: String) throws -> [TranscriptSearchMatch] {
        var index = TranscriptSearchIndex(query: query)
        return try index.update(with: snapshot, isCancelled: { false }).matches
    }

    func testTrimReleasesDiscardedPayloadBeforeArrayCompaction() {
        final class Owner: Sendable {}
        var buffer = TranscriptBuffer(maxBytes: 4096, trimSlackBytes: 512)
        weak var payload: Owner?

        func appendTrackedChunk() {
            let owner = Owner()
            payload = owner
            let bytes = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 1)
            bytes.initializeMemory(as: UInt8.self, repeating: 0x61, count: 4096)
            buffer.append(Data(bytesNoCopy: bytes, count: 4096, deallocator: .custom { pointer, _ in
                withExtendedLifetime(owner) { pointer.deallocate() }
            }))
        }

        appendTrackedChunk()
        XCTAssertNotNil(payload)
        buffer.append(Data([0x62]))
        XCTAssertEqual(buffer.flattenedData(), Data([0x62]))
        withExtendedLifetime(buffer) { XCTAssertNil(payload) }
    }

    func testEscapeSequencesAreNotSearchable() throws {
        let text = "\u{1B}[31mred\u{1B}[0m text\r\n\u{1B}]0;title\u{07}prompt$ ls\n"
        XCTAssertEqual(try search(snapshot(text), "t").map(\.preview), ["red text", "prompt$ ls"])
        XCTAssertTrue(try search(snapshot(text), "31m").isEmpty)
        XCTAssertTrue(try search(snapshot(text), "title").isEmpty)
        XCTAssertEqual(try search(snapshot(text), "RED").count, 1)
    }

    func testMatchIdentityIsStableAsHistoryIsTrimmed() throws {
        let full = "alpha\nbravo needle\ncharlie\ndelta needle\n"
        let before = try search(snapshot(full), "needle")
        XCTAssertEqual(before.map(\.preview), ["bravo needle", "delta needle"])

        let dropped = "alpha\n".utf8.count
        let trimmed = String(full.dropFirst("alpha\n".count))
        let after = try search(snapshot(trimmed + "echo needle\n", start: dropped), "needle")
        XCTAssertEqual(after.count, 3)
        XCTAssertEqual(after[0].id, before[0].id)
        XCTAssertEqual(after[1].id, before[1].id)
        XCTAssertEqual(Set(after.map(\.id)).count, 3)
    }

    func testReadingInPiecesFindsTheSameAsReadingAtOnce() throws {
        let bytes = Array("one needle\r\n\u{1B}[31mtwo\u{1B}[0m needle\r\n\u{1B}]0;needle\u{1B}\\three\nfour é needle".utf8)
        let whole = try search(TranscriptSnapshot(chunks: [Data(bytes)], startOffset: 0), "needle")
        XCTAssertEqual(whole.map(\.preview), ["one needle", "two needle", "four é needle"])

        // Every split point, so that lines, escape sequences and CR LF are all cut in the middle.
        for split in 0...bytes.count {
            var index = TranscriptSearchIndex(query: "needle")
            _ = try index.update(
                with: TranscriptSnapshot(chunks: [Data(bytes[..<split])], startOffset: 0), isCancelled: { false }
            )
            let rest = TranscriptSnapshot(chunks: [Data(bytes[split...])], startOffset: split, historyStart: 0)
            XCTAssertEqual(try index.update(with: rest, isCancelled: { false }).matches, whole, "split at \(split)")
        }
    }

    func testMatchesOfTrimmedLinesAreDropped() throws {
        var index = TranscriptSearchIndex(query: "needle")
        let first = "a needle\nb needle\n"
        _ = try index.update(with: snapshot(first), isCancelled: { false })
        let next = TranscriptSnapshot(
            chunks: [Data("c needle\n".utf8)], startOffset: first.utf8.count, historyStart: "a needle\n".utf8.count
        )
        XCTAssertEqual(try index.update(with: next, isCancelled: { false }).matches.map(\.preview), ["b needle", "c needle"])

        // Everything read so far, and output never read, has been trimmed.
        let later = TranscriptSnapshot(chunks: [Data("d needle\n".utf8)], startOffset: 10_000)
        XCTAssertEqual(try index.update(with: later, isCancelled: { false }).matches.map(\.preview), ["d needle"])
    }

    func testOnlyTheNewestMatchesArePublishedWithACountOfTheRest() throws {
        let limit = TranscriptSearchIndex.maxPublishedMatches
        let text = (0..<(limit + 5)).map { "hit \($0)\n" }.joined() + "hit unfinished"
        var index = TranscriptSearchIndex(query: "hit")
        let results = try index.update(with: snapshot(text), isCancelled: { false })
        XCTAssertEqual(results.matches.count, limit)
        XCTAssertEqual(results.olderMatchCount, 6)
        XCTAssertEqual(results.matches.first?.preview, "hit 6")
        XCTAssertEqual(results.matches.last?.preview, "hit unfinished")
    }

    func testOutputWithoutLineEndsIsCutBetweenCharacters() throws {
        let limit = TranscriptLineParser.maxLineBytes
        let text = String(repeating: "é", count: limit) + "needle"
        let results = try search(snapshot("x" + text), "é")
        XCTAssertGreaterThan(results.count, 1)
        XCTAssertFalse(results.contains { $0.preview.contains("\u{FFFD}") })
        XCTAssertEqual(try search(snapshot(text), "needle").count, 1)
    }

    func testCancellationBeforeTheStartStopsIndexing() async {
        let task = Task.detached {
            while !Task.isCancelled { await Task.yield() }
            var index = TranscriptSearchIndex(query: "zzz")
            return try index.update(with: TranscriptSnapshot(chunks: [Data("line\n".utf8)], startOffset: 0))
        }
        task.cancel()
        guard case .failure(let error) = await task.result else {
            return XCTFail("a cancelled search finished")
        }
        XCTAssertTrue(error is CancellationError)
    }

    func testCancellationDuringAPassStopsIndexing() {
        let big = Data(String(repeating: "line of output\n", count: 50_000).utf8)
        var checks = 0
        var index = TranscriptSearchIndex(query: "zzz")
        XCTAssertThrowsError(
            try index.update(with: TranscriptSnapshot(chunks: [big], startOffset: 0), isCancelled: {
                checks += 1
                return checks == 4
            })
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(checks, 4)
    }

    func testRetentionLimitSizedTranscriptIsProcessedInBoundedTime() throws {
        let line = "2024-01-01 12:00:00 INFO request handled path=/api/v1/items id=12345\n"
        let text = String(repeating: line, count: (2 * 1024 * 1024) / line.utf8.count)
        let start = Date()
        XCTAssertFalse(try search(snapshot(text), "ITEMS").isEmpty)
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

    func testRevealCountsOnlyMatchingFragmentsFromTheNewestRow() {
        let rows = [" café ", "", "CAFÉ", "cafe elsewhere", "   "]
        func resolve(_ later: Int) -> Int? {
            TranscriptRevealResolver.row(
                in: rows, query: " CAFE ", preview: "open café now", laterIdenticalMatches: later
            )
        }

        XCTAssertEqual(resolve(0), 2)
        XCTAssertEqual(resolve(1), 0)
        XCTAssertNil(resolve(2))
        XCTAssertNil(resolve(-1))
    }
}
