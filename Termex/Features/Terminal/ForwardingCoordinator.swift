import Foundation
import ConfigKit
import SSHCore

enum ForwardWebPreviewPlanner {
    static func previewURL(for session: ForwardSession, scheme: String = "http") -> URL? {
        guard session.status == .active else { return nil }
        guard session.forward.kind == .local else { return nil }
        let port = session.handle.boundPort ?? session.forward.bindPort
        guard port > 0, port < 65_536 else { return nil }

        let host = browserHost(for: session.handle.boundAddress ?? session.forward.bindAddress)
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        components.path = "/"
        return components.url
    }

    private static func browserHost(for bindAddress: String) -> String {
        let trimmed = bindAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed {
        case "", "0.0.0.0", "::":
            return "127.0.0.1"
        default:
            return trimmed
        }
    }
}

struct ForwardRestoreSummary: Equatable {
    var successfulCount: Int
    var skippedCount: Int
    var failedCount: Int
    var totalCount: Int
    var isRecovery: Bool
    var primaryIssue: String?

    var userMessage: String? {
        guard failedCount > 0 || skippedCount > 0 else { return nil }
        let summary: String
        if isRecovery {
            summary = "Forward recovery restored \(successfulCount) of \(totalCount); skipped \(skippedCount), failed \(failedCount)."
        } else {
            summary = "Started \(successfulCount) of \(totalCount) port forward(s); skipped \(skippedCount), failed \(failedCount)."
        }
        guard let primaryIssue, !primaryIssue.isEmpty else { return summary }
        return "\(summary) First issue: \(primaryIssue)"
    }
}

enum ForwardingCoordinator {
    static func configuredForwards(config: ResolvedHostConfig?, server: ServerSnapshot) -> [SSHForward] {
        var forwards = configForwards(from: config)
        forwards.append(contentsOf: server.portForwards.map(makeForward))
        return forwards
    }

    static func recoveryDecision(for forward: SSHForward) -> ForwardRecoveryDecision {
        ForwardRecoveryPlanner.decision(for: forward)
    }

    private static func makeForward(_ config: PortForwardConfig) -> SSHForward {
        let kind: SSHForwardKind
        switch config.type {
        case .local: kind = .local
        case .remote: kind = .remote
        case .dynamic: kind = .dynamic
        }
        return SSHForward(
            kind: kind,
            bindAddress: config.bindAddress,
            bindPort: config.bindPort,
            targetHost: config.targetAddress,
            targetPort: config.targetPort
        )
    }
}
