import XCTest
@testable import TerminalKit

final class PasteSanitizerTests: XCTestCase {

    func testStripsEscapeFollowedBySingleChar() {
        // ESC c = full terminal reset — should be stripped
        let input: [UInt8] = [0x1B, 0x63, 0x41]
        let output = PasteSanitizer.sanitize(input[...])
        XCTAssertEqual(output, [0x41])
    }

    func testEmptyInput() {
        let output = PasteSanitizer.sanitize([][...])
        XCTAssertTrue(output.isEmpty)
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
