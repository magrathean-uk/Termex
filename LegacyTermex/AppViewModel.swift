import Foundation
import SwiftUI
import Combine

@MainActor
final class AppViewModel: ObservableObject {
    @Published var connectionState: ConnectionState = .disconnected
    @Published var activeSession: TerminalShellSession?
    @Published var activeServer: HostConfig?
    @Published var lastError: String?
    @Published var isForwardingActive: Bool = false

    private let sshClient: SSHClient
    private var forwardingSession: PortForwardingSession?

    init(sshClient: SSHClient = .shared) {
        self.sshClient = sshClient
    }

    func connect(to server: HostConfig) async {
        activeServer = server
        lastError = nil
        connectionState = .connecting

        do {
            let session = try await sshClient.startShell(on: server)
            activeSession = session
            connectionState = .connected

            if server.agentForwardingEnabled || !server.portForwardRules.isEmpty {
                try await startForwarding(for: server)
            }
        } catch {
            connectionState = .error(message: error.localizedDescription)
            lastError = error.localizedDescription
        }
    }

    func disconnect() async {
        guard let server = activeServer else { return }
        await forwardingSession?.stopAll()
        forwardingSession = nil
        isForwardingActive = false
        activeSession = nil
        connectionState = .disconnected
        await sshClient.disconnect(server: server)
    }

    private func startForwarding(for server: HostConfig) async throws {
        forwardingSession = try await sshClient.startForwarding(on: server)
        isForwardingActive = forwardingSession != nil
    }
}

