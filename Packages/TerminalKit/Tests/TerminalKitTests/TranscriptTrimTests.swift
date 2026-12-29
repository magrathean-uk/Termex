import Foundation
import XCTest
@testable import TerminalKit

final class TranscriptTrimTests: XCTestCase {
    /// What is left of `chunks` after one trim.
    private func trimmed(_ chunks: [String], retaining: Int, slack: Int) -> [String] {
        let data = chunks.map { Data($0.utf8) }
        let trim = TranscriptTrim(
            chunks: data[...], byteCount: data.reduce(0) { $0 + $1.count }, retaining: retaining, slack: slack
        )
        var rest = Array(data.dropFirst(trim.droppedChunks))
        if trim.cutBytes > 0 { rest[0] = rest[0].dropFirst(trim.cutBytes) }
        return rest.map { String(decoding: $0, as: UTF8.self) }
    }

    func testSmallChunksGoWhole() {
        XCTAssertEqual(trimmed(["one\n", "two\n", "three\n"], retaining: 9, slack: 4), ["three\n"])
        XCTAssertEqual(trimmed(["one\n", "two\n"], retaining: 8, slack: 4), ["one\n", "two\n"])
    }

    func testAnOversizedNewestChunkKeepsItsEnd() {
        let line = String(repeating: "a", count: 100)
        XCTAssertEqual(trimmed([line], retaining: 80, slack: 10), [String(repeating: "a", count: 80)])
        XCTAssertEqual(trimmed(["old\n", line], retaining: 80, slack: 10), [String(repeating: "a", count: 80)])
    }

    func testACutPrefersTheStartOfALine() {
        XCTAssertEqual(trimmed(["0123456789\nabc\ndef\n"], retaining: 12, slack: 6), ["abc\ndef\n"])
        XCTAssertEqual(trimmed(["0123456789\rabc\rdef\r"], retaining: 12, slack: 6), ["abc\rdef\r"])
        XCTAssertEqual(trimmed(["0123456789\r\nabc\r\n"], retaining: 6, slack: 6), ["abc\r\n"])
        // The only line start leaves nothing behind it.
        XCTAssertEqual(trimmed(["0123456789\n"], retaining: 4, slack: 6), ["789\n"])
    }

    func testALargeOlderChunkKeepsItsEndToo() {
        let lines = String(repeating: "0123456\n", count: 10)
        XCTAssertEqual(
            trimmed([lines, "new\n"], retaining: 40, slack: 16), [String(repeating: "0123456\n", count: 4), "new\n"]
        )
        XCTAssertEqual(
            trimmed([String(repeating: "a", count: 80), "new\n"], retaining: 40, slack: 16),
            [String(repeating: "a", count: 36), "new\n"]
        )
    }

    func testACutNeverSplitsACharacter() {
        let text = String(repeating: "a€😀é", count: 20)
        // The last character is two bytes long, so a smaller limit has room for none.
        for retained in 2..<text.utf8.count {
            let rest = trimmed([text], retaining: retained, slack: 4)
            XCTAssertTrue(text.hasSuffix(rest.first ?? "?"), "retaining \(retained)")
            XCTAssertLessThanOrEqual(rest.first?.utf8.count ?? 0, retained)
        }
    }

    func testACutNeverSplitsAnEscapeSequence() {
        let clipboard = "\u{1B}]52;c;c2VjcmV0c2VjcmV0\u{07}"
        let device = "\u{1B}Pq#0~~~~\u{1B}\\"
        let bellInDevice = "\u{1B}Pq\u{07}\n~~\u{1B}\\"
        let deleteInside = "\u{1B}\u{7F}[31m"
        let pieces = [
            "ab", "\u{1B}[38;5;196m", "cd", clipboard, "ef", device, "gh", "\u{1B}(B", "ij", bellInDevice, "kl",
            deleteInside, "mn"
        ]
        let text = pieces.joined()
        // Every place at which a sequence is complete.
        var allowed: Set<Int> = []
        var offset = 0
        for piece in pieces {
            let isText = !piece.hasPrefix("\u{1B}")
            for step in 0..<piece.utf8.count where isText || step == 0 { allowed.insert(offset + step) }
            offset += piece.utf8.count
        }
        // The same output in one event, and with the start of every sequence in an earlier event.
        for split in 0..<text.utf8.count {
            let first = String(decoding: Array(text.utf8)[..<split], as: UTF8.self)
            let last = String(decoding: Array(text.utf8)[split...], as: UTF8.self)
            for retained in 1..<last.utf8.count {
                let rest = trimmed([first, last].filter { !$0.isEmpty }, retaining: retained, slack: 2).joined()
                XCTAssertTrue(allowed.contains(text.utf8.count - rest.utf8.count), "split \(split), retaining \(retained)")
                XCTAssertFalse(rest.isEmpty)
            }
        }
    }

    func testOnlyAnUnfinishedControlStringLeavesNothing() {
        XCTAssertEqual(trimmed(["\u{1B}]52;c;" + String(repeating: "A", count: 100)], retaining: 40, slack: 8), [])
    }
}
