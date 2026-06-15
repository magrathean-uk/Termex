import XCTest
@testable import Termex

final class SnippetPlaceholdersTests: XCTestCase {
    func testNamesExtractsOrderedUnique() {
        let cmd = "scp {{file}} {{user}}@{{host}}:{{path}} && echo {{file}}"
        XCTAssertEqual(SnippetPlaceholders.names(in: cmd), ["file", "user", "host", "path"])
    }

    func testNamesTrimsWhitespaceAndCollapses() {
        XCTAssertEqual(SnippetPlaceholders.names(in: "tail -f {{ logfile }} {{logfile}}"), ["logfile"])
    }

    func testNoPlaceholders() {
        XCTAssertTrue(SnippetPlaceholders.names(in: "ls -la /var/log").isEmpty)
        XCTAssertFalse(SnippetPlaceholders.hasPlaceholders("uptime"))
        XCTAssertTrue(SnippetPlaceholders.hasPlaceholders("ping {{host}}"))
    }

    func testSubstituteReplacesAllOccurrences() {
        let result = SnippetPlaceholders.substitute(
            "ssh {{user}}@{{host}}; echo {{host}}",
            values: ["user": "root", "host": "example.com"]
        )
        XCTAssertEqual(result, "ssh root@example.com; echo example.com")
    }

    func testSubstituteMissingValueLeavesBlankNotBraces() {
        let result = SnippetPlaceholders.substitute("cat {{file}}", values: [:])
        XCTAssertEqual(result, "cat ")
    }

    func testUnclosedPlaceholderLeftLiteral() {
        XCTAssertEqual(SnippetPlaceholders.names(in: "echo {{broken"), [])
        XCTAssertEqual(SnippetPlaceholders.substitute("echo {{broken", values: ["broken": "x"]), "echo {{broken")
    }

    func testEmptyBracesIgnored() {
        XCTAssertEqual(SnippetPlaceholders.names(in: "echo {{}} {{ }}"), [])
    }
}
