import Foundation
import AgentKit
import SSHCore

struct ShellIntegrationInstaller {
    let client: SSHClient
    let host: SSHHost
    let auth: SSHAuthentication
    var proxyHops: [SSHProxyHop] = []
    var forwardAgent = false
    var agentProvider: AgentIdentityProvider?
    var keepAliveInterval: TimeInterval?

    func installIdempotent(rcPath: String, snippet: String) async throws -> String {
        let command = """
        set -e
        TARGET=\(shellEscape(rcPath))
        TARGET_EXPANDED=$(eval echo "$TARGET")
        mkdir -p "$(dirname "$TARGET_EXPANDED")"
        touch "$TARGET_EXPANDED"
        if grep -q '# termex-osc7-v1' "$TARGET_EXPANDED" 2>/dev/null; then
          echo "Already installed"
          exit 0
        fi
        printf '\\n%s\\n' \(shellEscape(snippet)) >> "$TARGET_EXPANDED"
        echo "Installed"
        """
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
        let command = """
        set -e
        TARGET=\(shellEscape(rcPath))
        TARGET_EXPANDED=$(eval echo "$TARGET")
        if [ ! -f "$TARGET_EXPANDED" ]; then
          echo "Not installed"
          exit 0
        fi
        TMP="$TARGET_EXPANDED.termex.$$"
        awk '
          /# termex-osc7-v1/ { skip=1; next }
          skip && NF==0 { skip=0; next }
          !skip { print }
        ' "$TARGET_EXPANDED" > "$TMP"
        mv "$TMP" "$TARGET_EXPANDED"
        echo "Removed"
        """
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

    private func shellEscape(_ value: String) -> String {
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
