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
/// Strategy: let `sh`, `bash`, `zsh` and `dash` print every adversarial
/// payload with `printf '%s\0' <quoted>`, and assert that each value is
/// exactly the original input. If any shell can break out of the quoting,
/// `printf` would receive different bytes and the assertion fires.
final class TmuxSessionPlanShellQuotingTests: XCTestCase {
    private static let shells: [String] = ["/bin/sh", "/bin/bash", "/bin/zsh", "/bin/dash"]

    /// Only harmless commands: when the quoting is wrong, a real shell runs them.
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
        "${IFS}echo injected",
        "$(command substitution)",
        "$(echo injected)",
        "; echo injected",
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
        "mixed 'with \"all\" $kinds & \\backslash` echo injected",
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

        // One process for each shell: starting one takes far longer than the check.
        let script = Self.payloads.map { "printf '%s\\0' \(TmuxSessionPlan.shellQuoted($0))" }.joined(separator: "\n")
        for shellPath in Self.shells {
            let output: String
            do {
                output = try Self.runShell(shellPath, command: script)
            } catch {
                XCTFail("\(shellPath) failed: \(error)")
                continue
            }
            let recovered = output.components(separatedBy: "\0").dropLast()
            XCTAssertEqual(recovered.count, Self.payloads.count, "\(shellPath) printed another number of values")
            for (value, input) in zip(recovered, Self.payloads) {
                XCTAssertEqual(
                    value,
                    input,
                    "Roundtrip failed: shell=\(shellPath), input=\(input.debugDescription), quoted=\(TmuxSessionPlan.shellQuoted(input)), got=\(value.debugDescription)"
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

        // The bytes coming back are the unquoted payloads verbatim, each with
        // a NUL behind it. Decode as UTF-8 — payloads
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
