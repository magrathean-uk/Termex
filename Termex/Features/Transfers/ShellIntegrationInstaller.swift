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
        let command = Self.installCommand(rcPath: rcPath, snippet: snippet)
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
        let command = Self.uninstallCommand(rcPath: rcPath)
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

    static func installCommand(rcPath: String, snippet: String) -> String {
        """
        set -e
        \(resolveTarget(rcPath))
        START_MARKER=\(shellEscape(ShellIntegrationSnippet.marker))
        mkdir -p "$(dirname "$TARGET_EXPANDED")"
        touch "$TARGET_EXPANDED"
        if grep -Fq "$START_MARKER" "$TARGET_EXPANDED" 2>/dev/null; then
          echo "Already installed"
          exit 0
        fi
        printf '\\n%s\\n' \(shellEscape(snippet)) >> "$TARGET_EXPANDED"
        echo "Installed"
        """
    }

    static func uninstallCommand(rcPath: String) -> String {
        """
        set -e
        \(resolveTarget(rcPath))
        START_MARKER=\(shellEscape(ShellIntegrationSnippet.marker))
        END_MARKER=\(shellEscape(ShellIntegrationSnippet.endMarker))
        if [ ! -f "$TARGET_EXPANDED" ]; then
          echo "Not installed"
          exit 0
        fi
        TMP="$TARGET_EXPANDED.termex.$$"
        awk -v start="$START_MARKER" -v end="$END_MARKER" '
          $0 == start { skip=1; next }
          skip && $0 == end { skip=0; next }
          !skip { print }
        ' "$TARGET_EXPANDED" > "$TMP"
        mv "$TMP" "$TARGET_EXPANDED"
        echo "Removed"
        """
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
        TARGET=\(shellEscape(rcPath))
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

    private static func shellEscape(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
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
