import XCTest
@testable import TerminalKit

final class UTF8StreamDecoderTests: XCTestCase {

    // MARK: - Basic ASCII

    func testPureASCII() {
        let decoder = UTF8StreamDecoder()
        let input: [UInt8] = Array("Hello, world!".utf8)
        let output = decoder.decode(input[...])
        XCTAssertEqual(output, input)
    }

    func testSingleASCIIByteDoesNotReadPastInput() {
        let decoder = UTF8StreamDecoder()
        XCTAssertEqual(decoder.decode([0x41][...]), [0x41])
    }

    func testEmptyInput() {
        let decoder = UTF8StreamDecoder()
        let output = decoder.decode([][...])
        XCTAssertTrue(output.isEmpty)
    }

    // MARK: - Multi-byte sequences

    func testCompleteTwoByteSequence() {
        let decoder = UTF8StreamDecoder()
        // "é" = 0xC3 0xA9
        let input: [UInt8] = [0xC3, 0xA9]
        let output = decoder.decode(input[...])
        XCTAssertEqual(output, input)
    }

    func testCompleteThreeByteSequence() {
        let decoder = UTF8StreamDecoder()
        // "€" = 0xE2 0x82 0xAC
        let input: [UInt8] = [0xE2, 0x82, 0xAC]
        let output = decoder.decode(input[...])
        XCTAssertEqual(output, input)
    }

    func testCompleteFourByteSequence() {
        let decoder = UTF8StreamDecoder()
        // "😀" = 0xF0 0x9F 0x98 0x80
        let input: [UInt8] = [0xF0, 0x9F, 0x98, 0x80]
        let output = decoder.decode(input[...])
        XCTAssertEqual(output, input)
    }

    // MARK: - Chunk boundary splitting (critical bug fix)

    func testTwoByteSequenceSplitAcrossChunks() {
        let decoder = UTF8StreamDecoder()
        // Split "é" across two chunks
        let chunk1 = decoder.decode([0xC3][...])
        XCTAssertTrue(chunk1.isEmpty, "First byte of 2-byte sequence should be buffered")

        let chunk2 = decoder.decode([0xA9][...])
        XCTAssertEqual(chunk2, [0xC3, 0xA9], "Second chunk should complete the sequence")
    }

    func testThreeByteSequenceSplitAtByte2() {
        let decoder = UTF8StreamDecoder()
        // "€" split after first byte
        let chunk1 = decoder.decode([0xE2][...])
        XCTAssertTrue(chunk1.isEmpty)

        let chunk2 = decoder.decode([0x82, 0xAC][...])
        XCTAssertEqual(chunk2, [0xE2, 0x82, 0xAC])
    }

    func testFourByteSequenceSplitAtByte3() {
        let decoder = UTF8StreamDecoder()
        // "😀" split after 3 bytes
        let chunk1 = decoder.decode([0xF0, 0x9F, 0x98][...])
        XCTAssertTrue(chunk1.isEmpty)

        let chunk2 = decoder.decode([0x80][...])
        XCTAssertEqual(chunk2, [0xF0, 0x9F, 0x98, 0x80])
    }

    func testASCIIBeforeSplitSequence() {
        let decoder = UTF8StreamDecoder()
        // "A" + incomplete "é"
        let chunk1 = decoder.decode([0x41, 0xC3][...])
        XCTAssertEqual(chunk1, [0x41], "ASCII byte should pass through")

        let chunk2 = decoder.decode([0xA9][...])
        XCTAssertEqual(chunk2, [0xC3, 0xA9])
    }

    // MARK: - Invalid sequences

    func testStrayLeadByteDoesNotHoldBackPlainText() {
        let decoder = UTF8StreamDecoder()
        // ISO Latin 1 "é$" and "ña": both lead bytes promise more bytes than the chunk holds.
        XCTAssertEqual(decoder.decode([0xE9, 0x24][...]), [0xEF, 0xBF, 0xBD, 0x24])
        XCTAssertEqual(decoder.decode([0xF1, 0x61][...]), [0xEF, 0xBF, 0xBD, 0x61])
        XCTAssertTrue(decoder.flush().isEmpty)
    }

    func testStartThatCannotBecomeACharacterIsReplacedAtOnce() {
        let decoder = UTF8StreamDecoder()
        // 0xE0 0x80 is the start of an overlong encoding, whatever follows.
        XCTAssertEqual(decoder.decode([0xE0, 0x80][...]), [0xEF, 0xBF, 0xBD, 0xEF, 0xBF, 0xBD])
        XCTAssertTrue(decoder.flush().isEmpty)
    }

    func testValidTextAroundInvalidBytesIsKept() {
        let decoder = UTF8StreamDecoder()
        let input = Array("a€".utf8) + [0xFF] + Array("é😀b".utf8)
        XCTAssertEqual(decoder.decode(input[...]), Array("a€\u{FFFD}é😀b".utf8))
    }

    func testInvalidLeadingByte() {
        let decoder = UTF8StreamDecoder()
        // 0xFF is never valid in UTF-8
        let output = decoder.decode([0xFF, 0x41][...])
        // Should produce replacement character (U+FFFD = EF BF BD) then 'A'
        XCTAssertEqual(output, [0xEF, 0xBF, 0xBD, 0x41])
    }

    func testInvalidContinuationByte() {
        let decoder = UTF8StreamDecoder()
        // 0xC3 expects a continuation byte (0x80-0xBF), but gets 0x41
        let output = decoder.decode([0xC3, 0x41][...])
        // Should produce replacement then 'A'
        XCTAssertEqual(output, [0xEF, 0xBF, 0xBD, 0x41])
    }

    func testOrphanContinuationByte() {
        let decoder = UTF8StreamDecoder()
        // 0x80 without a leading byte
        let output = decoder.decode([0x80][...])
        XCTAssertEqual(output, [0xEF, 0xBF, 0xBD])
    }

    func testRejectsOverlongSequence() {
        let decoder = UTF8StreamDecoder()
        // U+0000 encoded with two bytes is prohibited by UTF-8.
        let output = decoder.decode([0xC0, 0x80][...])
        XCTAssertEqual(output, [0xEF, 0xBF, 0xBD, 0xEF, 0xBF, 0xBD])
    }

    func testRejectsSurrogateAndOutOfRangeScalars() {
        let decoder = UTF8StreamDecoder()

        // U+D800 and U+110000 are not Unicode scalar values.
        let surrogate = decoder.decode([0xED, 0xA0, 0x80][...])
        XCTAssertEqual(surrogate, [0xEF, 0xBF, 0xBD, 0xEF, 0xBF, 0xBD, 0xEF, 0xBF, 0xBD])

        let outOfRange = decoder.decode([0xF4, 0x90, 0x80, 0x80][...])
        XCTAssertEqual(outOfRange, [0xEF, 0xBF, 0xBD, 0xEF, 0xBF, 0xBD, 0xEF, 0xBF, 0xBD, 0xEF, 0xBF, 0xBD])
    }

    // MARK: - Flush

    func testFlushIncompleteSequence() {
        let decoder = UTF8StreamDecoder()
        _ = decoder.decode([0xC3][...])  // Buffer incomplete
        let flushed = decoder.flush()
        XCTAssertEqual(flushed, [0xEF, 0xBF, 0xBD])
    }

    func testFlushEmpty() {
        let decoder = UTF8StreamDecoder()
        let flushed = decoder.flush()
        XCTAssertTrue(flushed.isEmpty)
    }

    // MARK: - Mixed content (realistic SSH output)

    func testMixedASCIIAndMultiByte() {
        let decoder = UTF8StreamDecoder()
        // "Hé" + "llo" in one chunk
        let input: [UInt8] = [0x48, 0xC3, 0xA9, 0x6C, 0x6C, 0x6F]
        let output = decoder.decode(input[...])
        XCTAssertEqual(output, input)
    }

    func testFullAndPartialSlicesAcrossACharacterBoundary() {
        let decoder = UTF8StreamDecoder()
        var input = Array("a€b".utf8)
        let decoded = decoder.decode(input[...])
        input[0] = 0x78
        XCTAssertEqual(decoded, Array("a€b".utf8))
        XCTAssertEqual(decoder.decode(input[1..<4]), Array("€".utf8))
        XCTAssertEqual(decoder.decode(input[..<3]), [0x78])
        XCTAssertEqual(decoder.decode(input[3...]), Array("€b".utf8))
        XCTAssertTrue(decoder.flush().isEmpty)
    }

    func testInvalidByteBeforeAnIncompleteCharacterInASlice() {
        let decoder = UTF8StreamDecoder()
        let input: [UInt8] = [0, 0xFF, 0x61, 0xE2, 0]
        XCTAssertEqual(decoder.decode(input[1..<4]), [0xEF, 0xBF, 0xBD, 0x61])
        XCTAssertEqual(decoder.decode([0x82, 0xAC][...]), Array("€".utf8))
        XCTAssertTrue(decoder.flush().isEmpty)
    }

    func testLargeASCIIPayload() {
        let decoder = UTF8StreamDecoder()
        let input = Array(String(repeating: "x", count: 4096).utf8)
        let output = decoder.decode(input[...])
        XCTAssertEqual(output.count, 4096)
    }
}
