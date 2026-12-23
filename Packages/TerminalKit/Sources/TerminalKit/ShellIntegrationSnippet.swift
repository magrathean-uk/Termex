import Foundation

/// Canonical shell snippets for OSC 7 cwd reporting. Each one runs beside the user's own prompt hooks and
/// percent-encodes the folder, so any folder name reaches `OSC7Parser` unchanged.
public enum ShellIntegrationSnippet {
    public static let marker = "# termex-osc7-v1"
    public static let endMarker = "# /termex-osc7-v1"

    public static let zsh = """
    \(marker)
    __termex_osc7() {
        emulate -L zsh
        setopt extendedglob
        local LC_ALL=C
        printf '\\e]7;file://%s%s\\a' "$HOST" "${PWD//(#m)[^A-Za-z0-9\\/._~-]/%${(l:2::0:)$(([##16]#MATCH))}}"
    }
    autoload -Uz add-zsh-hook
    add-zsh-hook precmd __termex_osc7
    \(endMarker)
    """

    public static let bash = """
    \(marker)
    __termex_osc7() {
        local status=$? path= char code i LC_ALL
        LC_ALL=C
        for ((i = 0; i < ${#PWD}; i++)); do
            char=${PWD:i:1}
            case $char in
                [A-Za-z0-9/._~-]) ;;
                *) printf -v code '%d' "'$char"; printf -v char '%%%02X' $((code & 255)) ;;
            esac
            path+=$char
        done
        printf '\\e]7;file://%s%s\\a' "$HOSTNAME" "$path"
        return $status
    }
    PROMPT_COMMAND='__termex_osc7'"${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
    \(endMarker)
    """

    public static let fish = """
    \(marker)
    function __termex_osc7 --on-event fish_prompt
        printf '\\e]7;file://%s%s\\a' (hostname) (string escape --style=url -- "$PWD")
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
