import XCTest
@testable import TerminalKit

final class TerminalLatin1Tests: XCTestCase {
    func testOutputBecomesUTF8() {
        XCTAssertEqual(TerminalLatin1.utf8(from: [0x63, 0x61, 0x66, 0xE9, 0x24]), Array("café$".utf8))
        XCTAssertEqual(TerminalLatin1.utf8(from: Array("plain\r\n".utf8)), Array("plain\r\n".utf8))
    }

    func testEveryByteSurvivesTheWayInAndOut() {
        let all = (0...255).map { UInt8($0) }
        XCTAssertEqual(TerminalLatin1.bytes(fromUTF8: TerminalLatin1.utf8(from: all)[...]), all)
    }

    func testInputBecomesLatin1() {
        XCTAssertEqual(TerminalLatin1.bytes(fromUTF8: Array("é\r".utf8)[...]), [0xE9, 0x0D])
        XCTAssertEqual(TerminalLatin1.bytes(fromUTF8: Array("e\u{301}".utf8)[...]), [0xE9], "decomposed accents")
        XCTAssertEqual(TerminalLatin1.bytes(fromUTF8: Array("5€ 👍🏽!".utf8)[...]), Array("5? ?!".utf8))
    }

    func testInputThatIsNotTextPassesUnchanged() {
        let mouseReport: [UInt8] = [0x1B, 0x5B, 0x4D, 0x20, 0xF0, 0x41]
        XCTAssertEqual(TerminalLatin1.bytes(fromUTF8: mouseReport[...]), mouseReport)
    }
}
