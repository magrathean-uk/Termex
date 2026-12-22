import XCTest
@testable import TerminalKit

final class PasteSanitizerTests: XCTestCase {

    func testPlainTextPassesThrough() {
        let input: [UInt8] = Array("echo hello".utf8)
        let output = PasteSanitizer.sanitize(input[...])
        XCTAssertEqual(output, input)
    }

    func testStripsCSISequence() {
        // ESC [ 2 J = clear screen — should be stripped
        let input: [UInt8] = [0x1B, 0x5B, 0x32, 0x4A, 0x41]  // clear screen + 'A'
        let output = PasteSanitizer.sanitize(input[...])
        XCTAssertEqual(output, [0x41], "CSI sequence should be stripped, only 'A' remains")
    }

    func testStripsOSCSequence() {
        // ESC ] 0 ; title BEL = set terminal title — should be stripped
        var input: [UInt8] = [0x1B, 0x5D, 0x30, 0x3B]
        input.append(contentsOf: Array("evil".utf8))
        input.append(0x07)  // BEL
        input.append(0x41)  // 'A'
        let output = PasteSanitizer.sanitize(input[...])
        XCTAssertEqual(output, [0x41])
    }

    func testStripsEscapeFollowedBySingleChar() {
        // ESC c = full terminal reset — should be stripped
        let input: [UInt8] = [0x1B, 0x63, 0x41]
        let output = PasteSanitizer.sanitize(input[...])
        XCTAssertEqual(output, [0x41])
    }

    func testMultipleEscapeSequences() {
        // Two CSI sequences with text between
        let input: [UInt8] = [0x1B, 0x5B, 0x31, 0x6D,  // ESC[1m (bold)
                              0x48, 0x69,                  // "Hi"
                              0x1B, 0x5B, 0x30, 0x6D]     // ESC[0m (reset)
        let output = PasteSanitizer.sanitize(input[...])
        XCTAssertEqual(output, Array("Hi".utf8))
    }

    func testEmptyInput() {
        let output = PasteSanitizer.sanitize([][...])
        XCTAssertTrue(output.isEmpty)
    }

    func testTrailingEscapeOnly() {
        // Lone ESC at end of input
        let input: [UInt8] = [0x41, 0x1B]
        let output = PasteSanitizer.sanitize(input[...])
        XCTAssertEqual(output, [0x41])
    }

    func testDropsControlCharactersButKeepsTabAndLineEnds() {
        let input = "a\u{03}b\u{04}c\u{7F}d\u{85}e\u{9B}f\tg\nh\r\ni"
        XCTAssertEqual(PasteSanitizer.sanitize(Array(input.utf8)[...]), Array("abcdef\tg\nh\r\ni".utf8))
    }

    func testKeepsCharactersWhoseBytesLookLikeControls() {
        // These contain bytes 80 to 9F, and C2 followed by a printable character's byte.
        let input = "À 日本語 😀 £ ½ \u{A0}"
        XCTAssertEqual(PasteSanitizer.sanitize(Array(input.utf8)[...]), Array(input.utf8))
    }
}
