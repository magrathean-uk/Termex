import Foundation

@MainActor
final class SessionManager {
    static let shared = SessionManager()

    // In-memory registry of active sessions; this allows multiple terminals in future iPad/Stage Manager scenarios.
    private var activeShells: [UUID: TerminalShellSession] = [:]
    private var activeForwarding: [UUID: PortForwardingSession] = [:]
    private var configs: [UUID: HostConfig] = [:]

    private init() {}

    func startShell(sessionID: UUID, hostConfig: HostConfig) async throws -> TerminalShellSession {
        configs[sessionID] = hostConfig

        // Return existing session if it exists (idempotent operation)
        if let existing = activeShells[sessionID] {
            return existing
        }

        let shell = try await SSHClient.shared.startShell(on: hostConfig)
        activeShells[sessionID] = shell

        // Optionally start port forwarding per server config
        if hostConfig.agentForwardingEnabled || !hostConfig.portForwardRules.isEmpty {
            let forwardingSession = try await SSHClient.shared.startForwarding(on: hostConfig)
            activeForwarding[sessionID] = forwardingSession
        }

        return shell
    }

    func stop(sessionID: UUID) async {
        // Stop forwarding first if present
        if let forwarding = activeForwarding[sessionID] {
            await forwarding.stopAll()
        }
        activeForwarding[sessionID] = nil

        // Stop the shell session
        if let shell = activeShells[sessionID] {
            await shell.close()
        }
        activeShells[sessionID] = nil
        configs[sessionID] = nil
    }

    func session(for sessionID: UUID) -> TerminalShellSession? {
        return activeShells[sessionID]
    }

    func config(for sessionID: UUID) -> HostConfig? {
        return configs[sessionID]
    }
}
