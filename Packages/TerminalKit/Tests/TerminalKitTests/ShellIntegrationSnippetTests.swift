import XCTest
@testable import TerminalKit

final class ShellIntegrationSnippetTests: XCTestCase {
    func testZshSnippetContainsMarker() {
        XCTAssertTrue(ShellIntegrationSnippet.zsh.contains("# termex-osc7-v1"))
        XCTAssertTrue(ShellIntegrationSnippet.zsh.contains("# /termex-osc7-v1"))
        XCTAssertTrue(ShellIntegrationSnippet.zsh.contains("precmd"))
    }

    func testBashSnippetContainsMarker() {
        XCTAssertTrue(ShellIntegrationSnippet.bash.contains("# termex-osc7-v1"))
        XCTAssertTrue(ShellIntegrationSnippet.bash.contains("# /termex-osc7-v1"))
        XCTAssertTrue(ShellIntegrationSnippet.bash.contains("PROMPT_COMMAND"))
    }

    func testFishSnippetContainsMarker() {
        XCTAssertTrue(ShellIntegrationSnippet.fish.contains("# termex-osc7-v1"))
        XCTAssertTrue(ShellIntegrationSnippet.fish.contains("# /termex-osc7-v1"))
        XCTAssertTrue(ShellIntegrationSnippet.fish.contains("fish_prompt"))
    }

    func testSnippetForShellName() {
        XCTAssertEqual(ShellIntegrationSnippet.snippet(forShellName: "/usr/bin/zsh"), ShellIntegrationSnippet.zsh)
        XCTAssertEqual(ShellIntegrationSnippet.snippet(forShellName: "/bin/bash"), ShellIntegrationSnippet.bash)
        XCTAssertEqual(ShellIntegrationSnippet.snippet(forShellName: "/usr/local/bin/fish"), ShellIntegrationSnippet.fish)
        XCTAssertNil(ShellIntegrationSnippet.snippet(forShellName: "/bin/csh"))
    }

    func testRCPathForShell() {
        XCTAssertEqual(ShellIntegrationSnippet.defaultRCPath(forShellName: "/usr/bin/zsh"), "~/.zshrc")
        XCTAssertEqual(ShellIntegrationSnippet.defaultRCPath(forShellName: "/bin/bash"), "~/.bashrc")
        XCTAssertEqual(ShellIntegrationSnippet.defaultRCPath(forShellName: "/usr/bin/fish"), "~/.config/fish/config.fish")
    }

    #if os(macOS)
    func testZshSnippetKeepsTheUsersPrecmdAndReportsTheExactFolder() throws {
        try assertReportsExactFolder(shell: "/bin/zsh", options: ["-f"], script: """
        precmd() { printf own-prompt }
        \(ShellIntegrationSnippet.zsh)
        cd -- "$1"
        precmd
        for hook in $precmd_functions; do $hook; done
        """)
    }

    func testBashSnippetKeepsTheUsersPromptCommandAndReportsTheExactFolder() throws {
        try assertReportsExactFolder(shell: "/bin/bash", options: ["--norc", "--noprofile"], script: """
        PROMPT_COMMAND='printf own-prompt'
        \(ShellIntegrationSnippet.bash)
        cd -- "$1"
        eval "$PROMPT_COMMAND"
        """)
    }

    private func assertReportsExactFolder(shell: String, options: [String], script: String) throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = parent.path + "/100%20 done #1 é"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = options + ["-c", script, "test", folder]
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("own-prompt"))
        var parser = OSC7Parser()
        parser.feed(output)
        XCTAssertEqual(parser.latestCWD, folder)
    }
    #endif
}
