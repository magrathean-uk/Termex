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

    func testRemovingManagedBlockDropsOnlyTermexSection() {
        let original = """
        export PATH="$HOME/bin:$PATH"
        \(ShellIntegrationSnippet.marker)
        precmd() { printf '\\e]7;file://%s%s\\a' "$HOST" "$PWD" }
        \(ShellIntegrationSnippet.endMarker)
        alias gs='git status'
        """

        let stripped = ShellIntegrationSnippet.removingManagedBlock(from: original)

        XCTAssertEqual(
            stripped,
            """
            export PATH="$HOME/bin:$PATH"
            alias gs='git status'
            """
        )
    }

    func testRemovingManagedBlockLeavesUnmarkedContentAlone() {
        let original = """
        export PATH="$HOME/bin:$PATH"
        alias gs='git status'
        """

        XCTAssertEqual(ShellIntegrationSnippet.removingManagedBlock(from: original), original)
    }
}
