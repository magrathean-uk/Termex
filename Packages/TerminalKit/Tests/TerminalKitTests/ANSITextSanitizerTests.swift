import XCTest
@testable import TerminalKit

final class ANSITextSanitizerTests: XCTestCase {
    func testANSITextSanitizerStripsOSCAndLeavesVisibleText() {
        let input: [UInt8] = [
            0x1B, 0x5D, 0x30, 0x3B,
            0x65, 0x76, 0x69, 0x6C,
            0x07,
            0x68, 0x69
        ]
        XCTAssertEqual(ANSITextSanitizer.stripEscapeSequences(from: input[...]), Array("hi".utf8))
    }

    func testBracketedPasteWrapsPayloadWithoutSanitisingByDefault() {
        let payload = Array("echo hi".utf8)
        let wrapped = BracketedPaste.wrap(payload[...])
        XCTAssertEqual(Array(wrapped.prefix(6)), BracketedPaste.startSequence)
        XCTAssertEqual(Array(wrapped.suffix(6)), BracketedPaste.endSequence)
        XCTAssertEqual(Array(wrapped.dropFirst(6).dropLast(6)), payload)
    }

    func testBracketedPasteCanSanitisePayloadWhenRequested() {
        let payload: [UInt8] = [0x1B, 0x5B, 0x32, 0x4A, 0x41]
        let wrapped = BracketedPaste.wrap(payload[...], sanitize: true)
        XCTAssertEqual(Array(wrapped.dropFirst(6).dropLast(6)), [0x41])
    }
}
