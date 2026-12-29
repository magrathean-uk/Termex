import Darwin
import Foundation
import TerminalKit
import XCTest
@testable import Termex

/// Issue #44: the rc path is user-typed and must never be evaluated as shell code.
final class ShellIntegrationInstallerTests: XCTestCase {
    /// Each one would run `touch "$HOME/pwned"` if the path were ever evaluated.
    private let hostile = [
        "~/.zshrc; touch \"$HOME/pwned\"",
        "$(touch \"$HOME/pwned\")",
        "`touch \"$HOME/pwned\"`",
        "~/it's.rc'; touch \"$HOME/pwned\"; '",
        "~/a\ntouch \"$HOME/pwned\"",
        "~/$(touch $HOME/pwned)",
        "$HOME/${IFS}`touch $HOME/pwned`",
    ]

    private func commands(rcPath: String) -> [(String, String)] {
        [
            ("install", ShellIntegrationInstaller.installCommand(rcPath: rcPath, snippet: "# snippet")),
            ("uninstall", ShellIntegrationInstaller.uninstallCommand(rcPath: rcPath)),
        ]
    }

    func testGeneratedScriptsNeverEval() {
        for rcPath in ["~/.zshrc", "/etc/profile"] + hostile {
            for (name, command) in commands(rcPath: rcPath) {
                XCTAssertFalse(command.contains("eval"), "\(name) script for \(rcPath) uses eval")
            }
        }
    }

    func testHostilePathIsOneSingleQuotedLiteral() {
        for rcPath in hostile {
            let quoted = "'" + rcPath.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
            for (name, command) in commands(rcPath: rcPath) {
                XCTAssertTrue(
                    command.contains("TARGET=\(quoted)\n"),
                    "\(name): \(rcPath.debugDescription) is not assigned as one quoted literal"
                )
            }
        }
    }

    // MARK: - Running the generated scripts with /bin/sh

    func testTildeHomeAbsoluteAndRelativePathsResolve() throws {
        let home = try makeHome()
        let absolute = home.appendingPathComponent("abs/profile").path
        let cases: [(rcPath: String, expected: String)] = [
            ("~/.zshrc", ".zshrc"),
            ("$HOME/.bashrc", ".bashrc"),
            ("${HOME}/.profile", ".profile"),
            ("~/.config/fish/config.fish", ".config/fish/config.fish"),
            (absolute, "abs/profile"),
            ("-rf", "-rf"),
        ]
        for (rcPath, expected) in cases {
            let file = home.appendingPathComponent(expected)
            try XCTAssertEqual(run(ShellIntegrationInstaller.installCommand(rcPath: rcPath, snippet: snippet), home: home), 0, rcPath)
            XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains(ShellIntegrationSnippet.marker), rcPath)

            try XCTAssertEqual(run(ShellIntegrationInstaller.uninstallCommand(rcPath: rcPath), home: home), 0, rcPath)
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains(ShellIntegrationSnippet.marker), rcPath)
        }
    }

    func testHostilePathsAreLiteralFileNamesAndNeverRun() throws {
        for rcPath in hostile {
            let home = try makeHome()
            let pwned = home.appendingPathComponent("pwned")

            try XCTAssertEqual(run(ShellIntegrationInstaller.installCommand(rcPath: rcPath, snippet: snippet), home: home), 0, rcPath)
            try XCTAssertEqual(run(ShellIntegrationInstaller.uninstallCommand(rcPath: rcPath), home: home), 0, rcPath)

            XCTAssertFalse(FileManager.default.fileExists(atPath: pwned.path), "\(rcPath.debugDescription) ran a command")
        }
    }

    /// Issue #44 acceptance: a name containing `;` or `$(...)` is a literal file name,
    /// including one that starts with `$(`, `$;` or a backtick.
    func testShellSyntaxNamesInstallAndUninstallAsLiteralFiles() throws {
        for name in ["$(touch pwned)", "`touch pwned`", "a;touch pwned", "$;x", "$1rc", "x$(touch pwned)"] {
            let home = try makeHome()
            let file = home.appendingPathComponent(name)

            try XCTAssertEqual(run(ShellIntegrationInstaller.installCommand(rcPath: name, snippet: snippet), home: home), 0, name)
            XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains(ShellIntegrationSnippet.marker), name)

            try XCTAssertEqual(run(ShellIntegrationInstaller.uninstallCommand(rcPath: name), home: home), 0, name)
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains(ShellIntegrationSnippet.marker), name)

            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path), [name], "\(name) ran a command")
        }
    }

    func testVariableAndUserPrefixesAreRefused() throws {
        let home = try makeHome()
        for rcPath in ["~user/.rc", "~", "$XDG_CONFIG_HOME/rc", "${XDG_CONFIG_HOME}/rc", "$_x/rc", "$HOME", "${HOME}"] {
            try XCTAssertEqual(run(ShellIntegrationInstaller.installCommand(rcPath: rcPath, snippet: snippet), home: home), 2, rcPath)
            try XCTAssertEqual(run(ShellIntegrationInstaller.uninstallCommand(rcPath: rcPath), home: home), 2, rcPath)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path), [])
    }

    func testPathWithShellSyntaxIsWrittenLiterally() throws {
        let home = try makeHome()
        let rcPath = "~/odd; $(x) `y` 'z'.rc"

        try XCTAssertEqual(run(ShellIntegrationInstaller.installCommand(rcPath: rcPath, snippet: snippet), home: home), 0)

        let file = home.appendingPathComponent("odd; $(x) `y` 'z'.rc")
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains(ShellIntegrationSnippet.marker))
    }

    // MARK: - What removal leaves behind

    func testRemovalKeepsEveryLineOutsideTheBlock() throws {
        let home = try makeHome()
        let file = home.appendingPathComponent(".zshrc")
        try "export A=1\n".write(to: file, atomically: true, encoding: .utf8)
        // A second install must not add a second block.
        for _ in 0..<2 {
            try XCTAssertEqual(run(ShellIntegrationInstaller.installCommand(rcPath: "~/.zshrc", snippet: snippet), home: home), 0)
        }
        let installed = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(installed.components(separatedBy: ShellIntegrationSnippet.marker).count, 2)
        try (installed + "alias b='c'\n").write(to: file, atomically: true, encoding: .utf8)

        try XCTAssertEqual(run(ShellIntegrationInstaller.uninstallCommand(rcPath: "~/.zshrc"), home: home), 0)

        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "export A=1\n\nalias b='c'\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path), [".zshrc"])
    }

    /// Earlier versions installed other contents under the same markers.
    func testInstallReplacesAnOlderBlockInItsPlace() throws {
        let home = try makeHome()
        let file = home.appendingPathComponent(".zshrc")
        let old = "\(ShellIntegrationSnippet.marker)\nprecmd() { :; }\n\(ShellIntegrationSnippet.endMarker)\n"
        try "export A=1\n\(old)alias b='c'\n\(old)alias d=e\n".write(to: file, atomically: true, encoding: .utf8)

        for _ in 0..<2 {
            try XCTAssertEqual(run(ShellIntegrationInstaller.installCommand(rcPath: "~/.zshrc", snippet: snippet), home: home), 0)
            XCTAssertEqual(
                try String(contentsOf: file, encoding: .utf8),
                "export A=1\n\(snippet)\nalias b='c'\nalias d=e\n"
            )
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path), [".zshrc"])
    }

    /// The first versions wrote no end marker.
    func testWithoutAnEndMarkerNothingChanges() throws {
        let marker = ShellIntegrationSnippet.marker
        let unfinished = "export A=1\n\(marker)\nprecmd() { :; }\nalias b=c\n"
        for contents in [unfinished, unfinished + snippet + "\n", "# see \(marker)\nalias b=c\n"] {
            let home = try makeHome()
            let file = home.appendingPathComponent(".zshrc")
            try contents.write(to: file, atomically: true, encoding: .utf8)

            for (name, script) in [
                ("install", ShellIntegrationInstaller.installCommand(rcPath: "~/.zshrc", snippet: snippet)),
                ("uninstall", ShellIntegrationInstaller.uninstallCommand(rcPath: "~/.zshrc")),
            ] {
                try XCTAssertEqual(run(script, home: home), 3, name)
            }

            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), contents)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path), [".zshrc"])
        }
    }

    func testRemovalKeepsTheModeAndWritesThroughALink() throws {
        let home = try makeHome()
        let target = home.appendingPathComponent("dotfiles-zshrc")
        let link = home.appendingPathComponent(".zshrc")
        try "export TOKEN=synthetic\n\(snippet)\n".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "dotfiles-zshrc")

        try XCTAssertEqual(run(ShellIntegrationInstaller.uninstallCommand(rcPath: "~/.zshrc"), home: home), 0)

        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "dotfiles-zshrc")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "export TOKEN=synthetic\n")
        let mode = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    // MARK: - Login shells

    func testLoginShellCommandRunsTheSameScript() throws {
        let home = try makeHome()
        let rcPath = "~/it's \\ odd.rc"
        let install = ShellIntegrationInstaller.installCommand(rcPath: rcPath, snippet: snippet)

        try XCTAssertEqual(run(ShellIntegrationInstaller.loginShellCommand(install), home: home), 0)

        let file = home.appendingPathComponent("it's \\ odd.rc")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "\n\(snippet)\n")
    }

    /// fish is not available to the tests, so this reads the command by fish's quoting rules.
    func testLoginShellCommandReadsTheSameInFish() {
        for rcPath in ["~/.config/fish/config.fish", "~/it's \\ \\\\ odd \\' .rc"] {
            for (name, script) in commands(rcPath: rcPath) {
                XCTAssertEqual(
                    fishWords(ShellIntegrationInstaller.loginShellCommand(script)),
                    ["/bin/sh", "-c", script],
                    "\(name) for \(rcPath)"
                )
            }
        }
    }

    /// A shell that a signal ended must not read as exit 0. The first call skips where no shell can be spawned.
    func testShellHelperKeepsExitsAndRejectsSignals() throws {
        let home = try makeHome()
        for expected: Int32 in [0, 2, 3] {
            let status = try run("exit \(expected)", home: home)
            XCTAssertEqual(status, expected)
        }
        XCTAssertThrowsError(try run("kill -KILL $$", home: home)) {
            XCTAssertEqual($0 as? ChildExitFailure, .signalled(SIGKILL))
        }
    }

    // MARK: - Helpers

    private let snippet = ShellIntegrationSnippet.zsh

    /// Splits a command of plain words, quotes and backslashes the way fish does: inside single quotes a
    /// backslash escapes a backslash or a single quote and is literal before anything else. Double quotes only
    /// ever hold a single quote here.
    private func fishWords(_ command: String) -> [String] {
        var words: [String] = []
        var word = String.UnicodeScalarView()
        var quote: Unicode.Scalar?
        var scalars = Array(command.unicodeScalars)[...]
        while let scalar = scalars.popFirst() {
            if scalar == "\\", let next = scalars.first, quote == nil || next == "\\" || next == "'" {
                word.append(next)
                scalars.removeFirst()
            } else if scalar == quote {
                quote = nil
            } else if quote == nil, scalar == "'" || scalar == "\"" {
                quote = scalar
            } else if scalar == " ", quote == nil {
                words.append(String(word))
                word = String.UnicodeScalarView()
            } else {
                word.append(scalar)
            }
        }
        words.append(String(word))
        return words
    }

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("rc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    /// Runs `script` under `/bin/sh` with `HOME` set and the working directory at `HOME`,
    /// as an SSH exec channel would. Skips when the platform cannot spawn a shell.
    private func run(_ script: String, home: URL) throws -> Int32 {
        let wrapped = "cd \"$HOME\" || exit 99\n" + script
        let arguments = ["/bin/sh", "-c", wrapped]
        let environment = ["HOME=\(home.path)", "PATH=/usr/bin:/bin"]
        var argv = arguments.map { strdup($0) } + [nil]
        var envp = environment.map { strdup($0) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, "/bin/sh", nil, nil, &argv, &envp)
        guard spawned == 0 else {
            throw XCTSkip("Cannot spawn /bin/sh here (errno \(spawned))")
        }
        return try childExitStatus(of: pid)
    }
}
