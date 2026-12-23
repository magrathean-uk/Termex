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
            summary = "Started \(successfulCount) of \(TermexDesign.plural(totalCount, "port forward")); skipped \(skippedCount), failed \(failedCount)."
        }
        guard let primaryIssue, !primaryIssue.isEmpty else { return summary }
        return "\(summary) First issue: \(primaryIssue)"
    }
}

enum ForwardingCoordinator {
    struct ConfiguredForwards {
        var forwards: [SSHForward]
        /// Why forwards of the SSH config were left out.
        var notes: [String] = []
    }

    /// The server's own list decides, and the SSH config adds what that list does not name. A config
    /// forward that was once in the list and is gone from it was removed by the user, so the config
    /// does not bring it back.
    static func configuredForwards(
        config: ResolvedHostConfig?,
        server: ServerSnapshot,
        defaults: UserDefaults = .standard
    ) -> ConfiguredForwards {
        let own = server.portForwards.map(makeForward)
        var result = ConfiguredForwards(forwards: own)
        guard let config else { return result }

        let offered = configForwards(from: config)
        let ownListeners = Dictionary(own.map { (listener(of: $0), $0) }, uniquingKeysWith: { first, _ in first })
        let takenOver = takenOverListeners(serverID: server.id, defaults: defaults)
        for forward in offered {
            let address = listener(of: forward)
            if let replacement = ownListeners[address] {
                if !leadToSameTarget(replacement, forward) {
                    result.notes.append("The server's own forward on \(address) is used, not the one from the SSH config.")
                }
            } else if takenOver.contains(address) {
                result.notes.append("The forward on \(address) from the SSH config is not started, because it was removed from this server.")
            } else {
                result.forwards.append(forward)
            }
        }
        // Only what the config still has: a forward that returns to it later counts as new.
        let kept = Set(offered.map { listener(of: $0) }).intersection(takenOver.union(ownListeners.keys))
        if kept != takenOver {
            setTakenOverListeners(kept, serverID: server.id, defaults: defaults)
        }
        return result
    }

    /// Call when a server was saved from an SSH config entry, so that a forward that the user removed
    /// from the form before the first connection stays away too.
    static func noteForwardsTakenOver(
        _ forwards: [PortForwardConfig],
        serverID: UUID,
        defaults: UserDefaults = .standard
    ) {
        let known = takenOverListeners(serverID: serverID, defaults: defaults)
        let all = known.union(forwards.map { listener(of: makeForward($0)) })
        if all != known {
            setTakenOverListeners(all, serverID: serverID, defaults: defaults)
        }
    }

    /// Kept on this device, because the SSH config is a file on this device too.
    private static let takenOverKey = "configForwardsTakenOver"

    private static func takenOverListeners(serverID: UUID, defaults: UserDefaults) -> Set<String> {
        let all = defaults.dictionary(forKey: takenOverKey) as? [String: [String]]
        return Set(all?[serverID.uuidString] ?? [])
    }

    private static func setTakenOverListeners(_ listeners: Set<String>, serverID: UUID, defaults: UserDefaults) {
        var all = defaults.dictionary(forKey: takenOverKey) as? [String: [String]] ?? [:]
        all[serverID.uuidString] = listeners.isEmpty ? nil : listeners.sorted()
        defaults.set(all, forKey: takenOverKey)
    }

    /// A dynamic forward has no target; whatever a form left there does not count.
    static func leadToSameTarget(_ first: SSHForward, _ second: SSHForward) -> Bool {
        first.kind == .dynamic || (first.targetHost == second.targetHost && first.targetPort == second.targetPort)
    }

    /// A local and a remote forward can use the same address and port, so the kind belongs to it.
    private static func listener(of forward: SSHForward) -> String {
        "\(forward.kind.rawValue) \(forward.bindAddress):\(forward.bindPort)"
    }

    static func recoveryDecision(for forward: SSHForward, serverID: UUID) -> ForwardRecoveryDecision {
        ForwardRecoveryPlanner.decision(
            for: forward,
            otherDevicesConfirmed: ForwardExposureApproval.isApproved(forward, serverID: serverID)
        )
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
