import XCTest
@testable import Termex

final class SnippetFeatureTests: XCTestCase {
    func testDuplicateSnippetPreservesCommandAndAppendsCopyName() {
        let original = Snippet(name: "Deploy", command: "git push && ./deploy.sh")

        let duplicate = makeSnippetDuplicate(from: original)

        XCTAssertEqual(duplicate.name, "Deploy Copy")
        XCTAssertEqual(duplicate.command, original.command)
        XCTAssertNotEqual(duplicate.id, original.id)
    }

    func testDuplicateUntitledSnippetKeepsEmptyName() {
        let original = Snippet(name: "", command: "uptime")

        let duplicate = makeSnippetDuplicate(from: original)

        XCTAssertEqual(duplicate.name, "")
        XCTAssertEqual(duplicate.command, "uptime")
    }
}
