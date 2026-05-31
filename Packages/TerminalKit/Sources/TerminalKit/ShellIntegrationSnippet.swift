import Foundation

/// Canonical shell snippets for OSC 7 cwd reporting.
public enum ShellIntegrationSnippet {
    public static let marker = "# termex-osc7-v1"
    public static let endMarker = "# /termex-osc7-v1"

    public static let zsh = """
    \(marker)
    precmd() { printf '\\e]7;file://%s%s\\a' "$HOST" "$PWD" }
    \(endMarker)
    """

    public static let bash = """
    \(marker)
    PROMPT_COMMAND='printf "\\e]7;file://%s%s\\a" "$HOSTNAME" "$PWD"'"${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
    \(endMarker)
    """

    public static let fish = """
    \(marker)
    function __termex_osc7 --on-event fish_prompt
        printf '\\e]7;file://%s%s\\a' (hostname) "$PWD"
    end
    \(endMarker)
    """

    public static func snippet(forShellName shell: String) -> String? {
        switch shellBasename(shell) {
        case "zsh":
            return zsh
        case "bash":
            return bash
        case "fish":
            return fish
        default:
            return nil
        }
    }

    public static func defaultRCPath(forShellName shell: String) -> String? {
        switch shellBasename(shell) {
        case "zsh":
            return "~/.zshrc"
        case "bash":
            return "~/.bashrc"
        case "fish":
            return "~/.config/fish/config.fish"
        default:
            return nil
        }
    }

    private static func shellBasename(_ shell: String) -> String {
        URL(fileURLWithPath: shell).lastPathComponent
    }

    public static func removingManagedBlock(from contents: String) -> String {
        var kept: [String] = []
        var skipping = false

        for line in contents.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line == marker {
                skipping = true
                continue
            }
            if skipping {
                if line == endMarker {
                    skipping = false
                }
                continue
            }
            kept.append(line)
        }

        return kept.joined(separator: "\n")
    }
}
