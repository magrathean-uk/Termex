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
        for appendedLength in [1, 3584] {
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
            let newBytes = Data(repeating: 0x62, count: appendedLength)
            buffer.append(newBytes)
            let kept = Data(repeating: 0x61, count: 3584 - appendedLength)
            XCTAssertEqual(buffer.flattenedData(), kept + newBytes)
            withExtendedLifetime(buffer) { XCTAssertNil(payload) }
        }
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
        let next = snapshot("b needle\nc needle\n", start: "a needle\n".utf8.count)
        XCTAssertEqual(try index.update(with: next, isCancelled: { false }).matches.map(\.preview), ["b needle", "c needle"])

        // Everything read so far, and output never read, has been trimmed.
        let later = TranscriptSnapshot(chunks: [Data("d needle\n".utf8)], startOffset: 10_000)
        XCTAssertEqual(try index.update(with: later, isCancelled: { false }).matches.map(\.preview), ["d needle"])
    }

    func testRefreshKeepsMatchesInTrimmedLineSuffixes() throws {
        let prefix = "discard this prefix "
        let complete = prefix + "\u{1B}[31mﬁ café\u{1B}[0m\r\nAnother CAFÉ\n"
        let unfinished = "discard this too café"
        let all = complete + unfinished
        var index = TranscriptSearchIndex(query: "CAFE")
        let initial = try index.update(with: snapshot(all))
        XCTAssertEqual(initial.matches.count, 3)

        for start in [prefix.utf8.count, complete.utf8.count + "discard this too ".utf8.count] {
            let retained = String(decoding: all.utf8.dropFirst(start), as: UTF8.self)
            let trimmed = snapshot(retained, start: start)
            var fresh = TranscriptSearchIndex(query: "CAFE")
            let expected = try fresh.update(with: trimmed)
            let refreshed = try index.update(with: trimmed)
            XCTAssertEqual(refreshed, expected)
            XCTAssertEqual(refreshed.matches.first?.offset, start)
        }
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

    func testOnlyTheNewestMatchesKeepTheirPreview() throws {
        let limit = TranscriptSearchIndex.maxPublishedMatches
        let count = 50 * limit
        var index = TranscriptSearchIndex(query: "x")
        let results = try index.update(
            with: snapshot(String(repeating: "x\n", count: count)), isCancelled: { false }
        )
        XCTAssertEqual(results.matches.count, limit)
        XCTAssertEqual(results.olderMatchCount, count - limit)

        let stored = Mirror(reflecting: index).children.compactMap { $0.value as? [TranscriptSearchMatch] }
        let storedCount = stored.reduce(0) { $0 + $1.count }
        XCTAssertGreaterThanOrEqual(storedCount, limit)
        XCTAssertLessThanOrEqual(storedCount, 2 * limit)
    }

    func testSnapshotExtendsAnAppendAndReplaysAfterATrim() {
        var buffer = TranscriptBuffer(maxBytes: 64, trimSlackBytes: 16)
        buffer.append(Data(repeating: 97, count: 40))
        buffer.append(Data("needle".utf8))
        let append = buffer.searchSnapshot(indexedThrough: 40, indexedHistoryStart: 0)
        XCTAssertEqual(append.chunks, [Data("needle".utf8)])
        XCTAssertEqual(append.startOffset, 40)

        buffer.append(Data(repeating: 98, count: 24))
        XCTAssertGreaterThan(buffer.droppedBytes, 0)
        let trim = buffer.searchSnapshot(indexedThrough: 46, indexedHistoryStart: 0)
        XCTAssertEqual(trim.startOffset, buffer.droppedBytes)
        XCTAssertEqual(trim.chunks.reduce(into: Data(), { $0.append($1) }), buffer.flattenedData())
    }

    func testRefreshesFindTheSameAsReadingAllLinesAfresh() throws {
        let limit = TranscriptSearchIndex.maxPublishedMatches
        var random = SplitMix(state: 182)
        var index = TranscriptSearchIndex(query: "hit")
        // Every line ever printed with its offset; the last one is unfinished.
        var lines: [(offset: Int, text: String)] = [(0, "")]
        var end = 0
        var historyStart = 0
        var sawOlderMatches = false
        var allOutput = Data()

        for round in 0..<60 {
            let start = end
            let previousHistoryStart = historyStart
            if round % 3 == 2 {
                // Any byte up to the unfinished line, not only the start of a line; once, everything before it.
                let newestCut = lines[lines.count - 1].offset
                let oldestCut = round == 41 ? newestCut : max(historyStart, newestCut - 60_000)
                historyStart = Int.random(in: oldestCut...newestCut, using: &random)
            }

            var output = ""
            for _ in 0..<Int.random(in: 0...1000, using: &random) {
                let text = ["hit", "miss", "a longer hit \(round)", ""].randomElement(using: &random)!
                let isFinished = Int.random(in: 0..<20, using: &random) > 0
                output += text + (isFinished ? "\n" : "")
                end += text.utf8.count + (isFinished ? 1 : 0)
                lines[lines.count - 1].text += text
                if isFinished { lines.append((end, "")) }
            }
            let newBytes = Data(output.utf8)
            allOutput.append(newBytes)
            let snapshotStart = historyStart == previousHistoryStart ? start : historyStart
            let snapshotBytes = historyStart == previousHistoryStart ? newBytes : Data(allOutput.dropFirst(historyStart))
            let results = try index.update(
                with: TranscriptSnapshot(chunks: [snapshotBytes], startOffset: snapshotStart, historyStart: historyStart),
                isCancelled: { false }
            )
            let expected: [(offset: Int, text: String)] = lines.compactMap { line in
                let offset = max(line.offset, historyStart)
                let text = String(line.text.dropFirst(offset - line.offset))
                return text.contains("hit") ? (offset, text) : nil
            }
            XCTAssertEqual(results.matches.map(\.offset), expected.suffix(limit).map(\.offset), "round \(round)")
            XCTAssertEqual(results.matches.map(\.preview), expected.suffix(limit).map(\.text), "round \(round)")
            XCTAssertEqual(results.olderMatchCount, max(0, expected.count - limit), "round \(round)")
            sawOlderMatches = sawOlderMatches || results.olderMatchCount > limit
        }
        XCTAssertTrue(sawOlderMatches)
    }

    func testOutputWithoutLineEndsIsCutBetweenCharacters() throws {
        let limit = TranscriptLineParser.maxLineBytes
        let text = String(repeating: "é", count: limit) + "needle"
        let results = try search(snapshot("x" + text), "é")
        XCTAssertGreaterThan(results.count, 1)
        XCTAssertFalse(results.contains { $0.preview.contains("\u{FFFD}") })
        XCTAssertEqual(try search(snapshot(text), "needle").count, 1)
    }

    func testExcerptOfALongLineShowsTheHit() throws {
        let limit = TranscriptSearchIndex.maxPreviewCharacters
        let needle = "Needle"
        // Before, across and after the old cut, at both ends, and a line that just fits.
        for (before, after) in [(0, 0), (0, 1500), (limit - needle.count, 0), (limit - 3, 0), (limit - 3, 1500),
                                (limit + 20, 0), (1500, 3), (1500, 1500)] {
            for filler in ["a", "e\u{301}", "👩‍👩‍👧"] {
                let line = String(repeating: filler, count: before) + needle + String(repeating: filler, count: after)
                let message = "\(before) \(filler) before, \(after) after"
                let matches = try search(snapshot("first\n" + line + "\n"), "nEEDLE")
                XCTAssertEqual(matches.count, 1, message)
                XCTAssertEqual(matches.first?.offset, 6, message)
                let preview = try XCTUnwrap(matches.first?.preview)
                let kept = preview.filter { $0 != "…" }
                XCTAssertTrue(preview.contains(needle), message)
                XCTAssertTrue(line.contains(kept), message)
                XCTAssertEqual(kept.count, min(line.count, limit), message)
                XCTAssertEqual(preview.hasPrefix("…"), !line.hasPrefix(kept), message)
                XCTAssertEqual(preview.hasSuffix("…"), !line.hasSuffix(kept), message)
                // As much of the line on both sides as there is room for.
                let parts = kept.components(separatedBy: needle)
                guard parts.count == 2 else { continue }
                XCTAssertGreaterThanOrEqual(parts[0].count, min(before, (limit - needle.count) / 2), message)
                XCTAssertGreaterThanOrEqual(parts[1].count, min(after, (limit - needle.count) / 2), message)
            }
        }
    }

    func testExcerptShowsTheHitWhenFoldingChangesTheLength() throws {
        // Whatever folding makes of these, the hit after them must be in the excerpt.
        for filler in ["ß", "ﬁ", "İ", "ŉ", "e\u{301}\u{323}", "Å"] {
            let line = String(repeating: filler, count: 1000) + "needle" + String(repeating: filler, count: 1000)
            let preview = try XCTUnwrap(search(snapshot(line), "needle").first?.preview)
            XCTAssertTrue(preview.contains("needle"), filler)
        }
    }

    func testExcerptOfAQueryThatIsTooLongIsMarkedAsCut() throws {
        let limit = TranscriptSearchIndex.maxPreviewCharacters
        let query = String((0..<(limit + 50)).map { Character(String($0 % 10)) })
        let preview = try XCTUnwrap(search(snapshot("x" + query + "y"), query).first?.preview)
        XCTAssertEqual(preview, "…" + query.prefix(limit) + "…")
    }

    func testExcerptFollowsAnUnfinishedLineThatGrows() throws {
        var index = TranscriptSearchIndex(query: "needle")
        let first = String(repeating: "a", count: 420) + "needle"
        let early = try index.update(with: snapshot(first), isCancelled: { false }).matches
        let rest = String(repeating: "b", count: 420)
        let grown = try index.update(
            with: TranscriptSnapshot(chunks: [Data(rest.utf8)], startOffset: first.utf8.count, historyStart: 0),
            isCancelled: { false }
        ).matches
        XCTAssertEqual(early.map(\.id), grown.map(\.id))
        XCTAssertEqual(early.first?.preview.hasSuffix("needle"), true)
        XCTAssertEqual(grown.first?.preview.contains("aneedleb"), true)
    }

    /// The terminal wraps a long line into rows, and the row with the hit has to be found again.
    func testRowOfAWrappedLongLineIsFound() throws {
        let columns = 80
        for before in [0, 100, 420, 1000, 1990] {
            let line = String(String(repeating: "abcdefg ", count: 500).prefix(before)) + "needle"
                + String(repeating: " tuvwxyz", count: 200)
            let characters = Array(line)
            let wrapped = stride(from: 0, to: characters.count, by: columns).map {
                String(characters[$0..<min($0 + columns, characters.count)])
            }
            let expected = try XCTUnwrap(wrapped.firstIndex { $0.contains("needle") })
            let matches = try search(snapshot(line + "\n" + line + "\n"), "needle")
            XCTAssertEqual(matches.count, 2)
            for (later, start) in [(0, wrapped.count), (1, 0)] {
                XCTAssertEqual(
                    TranscriptRevealResolver.row(
                        in: wrapped + wrapped, query: "needle", preview: matches[1 - later].preview,
                        laterIdenticalMatches: later
                    ),
                    start + expected, "hit after \(before) characters"
                )
            }
        }
    }

    private func wrap(_ line: String, columns: Int) -> [String] {
        let characters = Array(line)
        return stride(from: 0, to: characters.count, by: columns).map {
            String(characters[$0..<min($0 + columns, characters.count)])
        }
    }

    /// Each line counts once, however many of its rows have a hit.
    func testRowOfTheFirstHitIsFoundWhenSeveralRowsHaveOne() throws {
        for hits in [[300, 420], [10, 120], [100, 420, 640]] {
            var line = Array((0..<900).map { Character(String($0 % 7)) })
            for hit in hits { line.replaceSubrange(hit..<(hit + 5), with: "error") }
            let rows = wrap(String(line), columns: 80)
            let matches = try search(snapshot(String(line) + "\n" + String(line) + "\n"), "error")
            XCTAssertEqual(matches.count, 2)
            for later in [0, 1] {
                XCTAssertEqual(
                    TranscriptRevealResolver.row(
                        in: rows + rows, query: "error", preview: matches[0].preview, laterIdenticalMatches: later
                    ),
                    (later == 0 ? rows.count : 0) + hits[0] / 80, "\(hits), \(later) later"
                )
            }
            XCTAssertNil(TranscriptRevealResolver.row(
                in: rows, query: "error", preview: matches[0].preview, laterIdenticalMatches: 1
            ))
        }
    }

    func testRowThatIsWiderThanTheExcerptIsFound() throws {
        for (columns, before) in [(300, 250), (300, 1), (500, 20), (500, 450), (500, 700)] {
            let line = String((0..<1200).map { Character(String($0 % 7)) }.prefix(before)) + "error"
                + String((0..<900).map { Character(String($0 % 9)) })
            let rows = wrap(line, columns: columns)
            let preview = try XCTUnwrap(search(snapshot(line), "error").first?.preview)
            XCTAssertEqual(
                TranscriptRevealResolver.row(in: rows, query: "error", preview: preview, laterIdenticalMatches: 0),
                before / columns, "\(columns) columns, hit at \(before)"
            )
            // Another line with the same hit but other text around it is not taken for it.
            XCTAssertNil(TranscriptRevealResolver.row(
                in: ["xerrorx", "another error"], query: "error", preview: preview, laterIdenticalMatches: 0
            ))
        }
    }

    func testAnotherRowWithAHitIsUsedWhenTheFirstHitIsWrapped() throws {
        let line = String(repeating: "a", count: 78) + "error" + String(repeating: "b", count: 100) + "error"
        XCTAssertEqual(
            TranscriptRevealResolver.row(
                in: wrap(line, columns: 80), query: "error", preview: line, laterIdenticalMatches: 0
            ), 2
        )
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

/// Gives the same numbers in every run.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
