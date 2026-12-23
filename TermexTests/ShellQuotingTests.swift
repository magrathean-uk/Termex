import Darwin
import Foundation
import XCTest
@testable import Termex

final class ShellQuotingTests: XCTestCase {
    /// A combining mark makes one character with the quote before it, so quoting by characters leaves
    /// that quote as it is and the rest of the value becomes shell code.
    func testAQuoteBeforeACombiningMarkIsQuoted() {
        XCTAssertEqual(
            Array(ShellQuoting.quote("a'\u{301};id").unicodeScalars),
            Array("'a'\"'\"'\u{301};id'".unicodeScalars)
        )
    }

    /// fish reads `\\` and `\'` inside single quotes as escapes.
    func testABackslashStandsOutsideTheQuotes() {
        XCTAssertEqual(ShellQuoting.quote(#"a\"#), #"'a'\\''"#)
    }

    func testShellReadsTheValueBack() throws {
        for value in ["", "plain", "it's", "'\u{301}'; exit 7; '", #"\\ \' end\"#, "$(exit 7) `exit 7`\nline"] {
            XCTAssertEqual(try exitStatus(of: "[ \(ShellQuoting.quote(value)) = \"$1\" ]", argument: value), 0, value)
        }
    }

    /// Runs `script` under `/bin/sh` with `argument` as `$1`. Skips when the platform cannot spawn a shell.
    private func exitStatus(of script: String, argument: String) throws -> Int32 {
        var argv: [UnsafeMutablePointer<CChar>?] = ["/bin/sh", "-c", script, "sh", argument].map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, "/bin/sh", nil, nil, &argv, nil)
        guard spawned == 0 else {
            throw XCTSkip("Cannot spawn /bin/sh here (errno \(spawned))")
        }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        return (status >> 8) & 0xff
    }
}
