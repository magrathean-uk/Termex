import Foundation
import XCTest
@testable import TerminalKit

final class TerminalClipboardPolicyTests: XCTestCase {
    private typealias Policy = TerminalClipboardPolicy

    func testTextIsWrittenOnlyWhereTheUserCanSeeTheNotice() {
        let content = Data("kubectl get pods".utf8)
        XCTAssertEqual(Policy.decide(content: content, isVisible: true), .write("kubectl get pods"))
        XCTAssertEqual(Policy.decide(content: content, isVisible: false), .ignore)
    }

    func testSizeLimit() {
        let limit = Policy.maximumByteCount
        XCTAssertEqual(
            Policy.decide(content: Data(repeating: 0x61, count: limit), isVisible: true),
            .write(String(repeating: "a", count: limit))
        )
        XCTAssertEqual(
            Policy.decide(content: Data(repeating: 0x61, count: limit + 1), isVisible: true),
            .refuseTooLarge(byteCount: limit + 1)
        )
    }

    func testEmptyRequestDoesNotWipeTheClipboard() {
        XCTAssertEqual(Policy.decide(content: Data(), isVisible: true), .ignore)
    }

    func testTextThatIsNotUTF8IsReadAsLatin1() {
        XCTAssertEqual(Policy.decide(content: Data([0x63, 0xE9]), isVisible: true), .write("cé"))
    }

    func testPreviewIsOneShortLine() {
        XCTAssertEqual(TerminalClipboardWrite(text: "ls -l\n\u{1B}rm x\n", changeCount: 1).preview, "ls -l rm x")
        let long = TerminalClipboardWrite(text: String(repeating: "a", count: 200), changeCount: 1).preview
        XCTAssertEqual(long, String(repeating: "a", count: 60) + "…")
    }
}
