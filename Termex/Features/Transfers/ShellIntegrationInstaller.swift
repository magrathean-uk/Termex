import Foundation
import AgentKit
import SSHCore
import TerminalKit

struct ShellIntegrationInstaller {
    let client: SSHClient
    let host: SSHHost
    let auth: SSHAuthentication
    var proxyHops: [SSHProxyHop] = []
    var forwardAgent = false
    var agentProvider: AgentIdentityProvider?
    var keepAliveInterval: TimeInterval?

    func installIdempotent(rcPath: String, snippet: String) async throws -> String {
        let command = Self.loginShellCommand(Self.installCommand(rcPath: rcPath, snippet: snippet))
        let result = try await client.executeCommand(
            command,
            on: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            keepAliveInterval: keepAliveInterval
        )
        guard result.exitStatus == 0 else {
            let stderr = String(data: result.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ShellIntegrationInstallerError.installFailed((stderr?.isEmpty == false ? stderr : nil) ?? "Install failed")
        }
        return String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "Installed"
    }

    func uninstall(rcPath: String) async throws -> String {
        let command = Self.loginShellCommand(Self.uninstallCommand(rcPath: rcPath))
        let result = try await client.executeCommand(
            command,
            on: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            keepAliveInterval: keepAliveInterval
        )
        guard result.exitStatus == 0 else {
            let stderr = String(data: result.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ShellIntegrationInstallerError.installFailed((stderr?.isEmpty == false ? stderr : nil) ?? "Uninstall failed")
        }
        return String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "Removed"
    }

    /// Adds the block, or puts it in the place of one that an earlier version of the app installed.
    static func installCommand(rcPath: String, snippet: String) -> String {
        """
        set -e
        \(resolveTarget(rcPath))
        START_MARKER=\(ShellQuoting.quote(ShellIntegrationSnippet.marker))
        TERMEX_BLOCK=\(ShellQuoting.quote(snippet))
        mkdir -p "$(dirname "$TARGET_EXPANDED")"
        touch "$TARGET_EXPANDED"
        if ! grep -Fq "$START_MARKER" "$TARGET_EXPANDED" 2>/dev/null; then
          printf '\\n%s\\n' "$TERMEX_BLOCK" >> "$TARGET_EXPANDED"
          echo "Installed"
          exit 0
        fi
        \(defineNewContents)
        if [ "$(new_contents)" = "$(cat "$TARGET_EXPANDED")" ]; then
          echo "Already installed"
          exit 0
        fi
        \(writeNewContents)
        echo "Replaced an older version."
        """
    }

    /// The result is written into the existing file, which keeps its mode and any symbolic link that leads to it.
    static func uninstallCommand(rcPath: String) -> String {
        """
        set -e
        \(resolveTarget(rcPath))
        START_MARKER=\(ShellQuoting.quote(ShellIntegrationSnippet.marker))
        TERMEX_BLOCK=
        if [ ! -f "$TARGET_EXPANDED" ]; then
          echo "Not installed"
          exit 0
        fi
        grep -Fq "$START_MARKER" "$TARGET_EXPANDED" || {
          [ $? -eq 1 ] || exit 2
          echo "Not installed"
          exit 0
        }
        \(defineNewContents)
        \(writeNewContents)
        echo "Removed"
        """
    }

    /// Defines `new_contents`, which prints the file with `TERMEX_BLOCK` in the place of the first Termex block and
    /// without any other. Stops when a block is not complete: the first versions wrote no end marker, and without one
    /// the rest of the file can't be told from the block.
    private static var defineNewContents: String {
        """
        END_MARKER=\(ShellQuoting.quote(ShellIntegrationSnippet.endMarker))
        export TERMEX_BLOCK
        new_contents() {
          LC_ALL=C awk -v start="$START_MARKER" -v end="$END_MARKER" '
            $0 == start {
              if (skip) broken = 1
              if (!found && ENVIRON["TERMEX_BLOCK"] != "") print ENVIRON["TERMEX_BLOCK"]
              skip = 1; found = 1; next
            }
            skip { if ($0 == end) skip = 0; next }
            { print }
            END { if (skip || broken || !found) exit 3 }
          ' "$TARGET_EXPANDED"
        }
        if ! new_contents > /dev/null; then
          echo "Nothing was changed. The end marker of the Termex block is missing, so Termex can't tell where the block ends. Delete the block that starts with $START_MARKER by hand." >&2
          exit 3
        fi
        """
    }

    private static let writeNewContents = """
        if [ ! -w "$TARGET_EXPANDED" ]; then
          echo "Nothing was changed. The file is read-only." >&2
          exit 1
        fi
        umask 077
        TMP="$TARGET_EXPANDED.termex.$$"
        if ! new_contents > "$TMP" || [ $(new_contents | wc -c) -ne $(wc -c < "$TMP") ]; then
          rm -f "$TMP"
          echo "Nothing was changed. The server could not write a copy beside the file." >&2
          exit 1
        fi
        if ! cat "$TMP" > "$TARGET_EXPANDED"; then
          echo "The file could not be written in full. Its complete new contents are in $TMP." >&2
          exit 1
        fi
        rm -f "$TMP"
        """

    /// Hands a script to `/bin/sh` whatever the account's login shell is.
    static func loginShellCommand(_ script: String) -> String {
        "/bin/sh -c \(ShellQuoting.quote(script))"
    }

    /// Assigns the user-typed rc path to `TARGET` as one single-quoted literal and
    /// resolves it to `TARGET_EXPANDED` without ever evaluating it as shell code.
    /// A leading `~/`, `$HOME/` or `${HOME}/` becomes the remote `$HOME/`. A leading
    /// variable reference the user plainly meant as one (`~`, `~user`, `$NAME`, `${...}`)
    /// is refused rather than written as a literal directory. Every other path, including
    /// ones containing `$(...)`, backticks or `;`, is a literal file name; a relative one
    /// is anchored with `./` so it cannot be read as a command option.
    private static func resolveTarget(_ rcPath: String) -> String {
        """
        TARGET=\(ShellQuoting.quote(rcPath))
        case "$TARGET" in
          '~/'*) TARGET_EXPANDED="$HOME/${TARGET#??}" ;;
          '$HOME/'*) TARGET_EXPANDED="$HOME/${TARGET#??????}" ;;
          '${HOME}/'*) TARGET_EXPANDED="$HOME/${TARGET#????????}" ;;
          '~'|'~'[!/]*|'$'[A-Za-z_]*|'${'*) echo 'Unsupported rc path: only ~/ and $HOME/ are expanded' >&2; exit 2 ;;
          /*) TARGET_EXPANDED="$TARGET" ;;
          *) TARGET_EXPANDED="./$TARGET" ;;
        esac
        """
    }
}

enum ShellIntegrationInstallerError: LocalizedError {
    case missingAuthentication
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingAuthentication:
            return "Shell integration install needs saved server credentials."
        case .installFailed(let message):
            return message
        }
    }
}
