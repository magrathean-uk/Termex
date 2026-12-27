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

    func testLiteralTextPreservesExactBytes() {
        for command in ["", "echo }", "printf \\\\ \r\n", "e\u{301} 🗺️ 件名", "a\u{0}b"] {
            XCTAssertFalse(SnippetPlaceholders.hasPlaceholders(command))
            let result = SnippetPlaceholders.substitute(command, values: ["unused": "x"])
            XCTAssertEqual(Array(result.utf8), Array(command.utf8))
        }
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

    func testTemplatesOfOtherToolsAreSentAsWritten() {
        for command in [
            "docker ps --format '{{.Names}}'", "docker inspect -f '{{json .State}}' web",
            "helm template --set 'a={{ .Values.x | quote }}'", "echo {{a.b}} {{path/to}}"
        ] {
            XCTAssertEqual(SnippetPlaceholders.names(in: command), [], command)
            XCTAssertEqual(SnippetPlaceholders.substitute(command, values: [:]), command)
        }
    }

    func testBackslashKeepsBracesThatLookLikeAName() {
        let command = #"docker ps --format '{{if .Names}}{{.Names}}\{{end}}' {{host}}"#
        XCTAssertEqual(SnippetPlaceholders.names(in: command), ["host"])
        XCTAssertEqual(
            SnippetPlaceholders.substitute(command, values: ["host": "a", "end": "x"]),
            "docker ps --format '{{if .Names}}{{.Names}}{{end}}' a"
        )
    }

    func testNamesOfAnyScriptAndPlaceholdersBetweenOtherBraces() {
        XCTAssertEqual(SnippetPlaceholders.names(in: "echo {{größe}} {{件名}} {{log-file_2}}"), ["größe", "件名", "log-file_2"])
        XCTAssertEqual(SnippetPlaceholders.names(in: #"{"a":{{{value}}}}"#), ["value"])
        XCTAssertEqual(SnippetPlaceholders.substitute(#"{"a":{{{value}}}}"#, values: ["value": "1"]), #"{"a":{1}}"#)
    }

    func testEmptyBracesIgnored() {
        XCTAssertEqual(SnippetPlaceholders.names(in: "echo {{}} {{ }}"), [])
    }
}
