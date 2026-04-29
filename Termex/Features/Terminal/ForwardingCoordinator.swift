import Foundation
import ConfigKit
import SSHCore

struct ForwardRestoreSummary: Equatable {
    var successfulCount: Int
    var skippedCount: Int
    var failedCount: Int
    var totalCount: Int
    var isRecovery: Bool

    var userMessage: String? {
        guard failedCount > 0 || skippedCount > 0 else { return nil }
        if isRecovery {
            return "Forward recovery restored \(successfulCount) of \(totalCount); skipped \(skippedCount), failed \(failedCount)."
        }
        return "Started \(successfulCount) of \(totalCount) port forward(s); skipped \(skippedCount), failed \(failedCount)."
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
