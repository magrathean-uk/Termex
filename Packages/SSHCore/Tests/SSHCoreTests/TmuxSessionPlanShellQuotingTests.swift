import Foundation
@testable import SSHCore
import XCTest

/// Roundtrip-fuzzes `TmuxSessionPlan.shellQuoted` against real shells.
///
/// `shellQuoted` is the entire defense against shell injection in
/// `prepareScript`/`attachCommand`. Hostname / username / working-directory
/// text from `TmuxSessionConfig` is user-controlled and gets spliced into
/// scripts evaluated remotely. A flaw in this one helper would let a crafted
/// hostname execute arbitrary commands during the tmux attach.
///
/// Strategy: for each adversarial payload, run
/// `<shell> -c "printf %s <quoted>"` against `sh`, `bash`, `zsh`, `dash`
/// and assert stdout exactly matches the original input. If any shell
/// can break out of the quoting, `printf` would receive different bytes
/// and the assertion fires.
final class TmuxSessionPlanShellQuotingTests: XCTestCase {
    private static let shells: [String] = ["/bin/sh", "/bin/bash", "/bin/zsh", "/bin/dash"]

    private static let payloads: [String] = [
        "",
        "simple",
        "with spaces",
        "with\ttab",
        "with\nlinefeed",
        "with\rcarriage",
        "single ' quote",
        "leading 'quote",
        "trailing quote'",
        "double \" quote",
        "back ` tick",
        "${parameter}",
        "${IFS}rm -rf",
        "$(command substitution)",
        "$(rm -rf /)",
        "; rm -rf /",
        "&& malicious",
        "|| fallback",
        "| pipe",
        "& background",
        "redirect > /dev/null",
        "<input.txt",
        "embedded \\backslash",
        "embedded \\\"escape\\\"",
        "control \u{01}\u{02}\u{1F}",
        "DEL\u{7F}",
        "emoji 😀 🔒 🛡",
        "你好世界",
        "mixed 'with \"all\" $kinds & \\backslash` rm -rf /",
        // The single quote sequence that shellQuoted's escape splices in.
        "'\"'\"'",
        // Payloads chained with the escape sequence so we exercise repeats.
        "'a'b'c'd'e'",
        // A quote and a combining mark are one Character in Swift, but two for the shell.
        "it'\u{301}s; echo injected",
        "'\u{20DD}'\u{301}",
        // A long string to confirm length isn't a constraint.
        String(repeating: "x", count: 1024),
        String(repeating: "'", count: 32),
    ]

    func testShellQuotedRoundtripsAcrossShells() throws {
        for shellPath in Self.shells {
            guard FileManager.default.isExecutableFile(atPath: shellPath) else {
                XCTFail("Required shell missing on test host: \(shellPath)")
                continue
            }
        }

        for input in Self.payloads {
            let quoted = TmuxSessionPlan.shellQuoted(input)
            for shellPath in Self.shells {
                let recovered: String
                do {
                    recovered = try Self.runShell(shellPath, command: "printf %s \(quoted)")
                } catch {
                    XCTFail("\(shellPath) failed for input \(input.debugDescription) (quoted: \(quoted)): \(error)")
                    continue
                }
                XCTAssertEqual(
                    recovered,
                    input,
                    "Roundtrip failed: shell=\(shellPath), input=\(input.debugDescription), quoted=\(quoted), got=\(recovered.debugDescription)"
                )
            }
        }
    }

    private static func runShell(_ shell: String, command: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-c", command]
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        if process.terminationStatus != 0 {
            let errText = String(data: errData, encoding: .utf8) ?? "<non-utf8>"
            throw NSError(
                domain: "TmuxSessionPlanShellQuotingTests",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "shell exit \(process.terminationStatus): \(errText)"]
            )
        }

        // `printf %s` does not emit a trailing newline, so the bytes coming
        // back are the unquoted payload verbatim. Decode as UTF-8 — payloads
        // with invalid UTF-8 are out of scope (NUL is forbidden in shell argv
        // anyway and we don't include it in the fixture set).
        guard let text = String(data: data, encoding: .utf8) else {
            throw NSError(
                domain: "TmuxSessionPlanShellQuotingTests",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "non-UTF-8 stdout from \(shell)"]
            )
        }
        return text
    }
}
