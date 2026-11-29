import ConfigKit
import Foundation

enum SSHConfigImportSupport {
    static func portForwards(from host: ResolvedHostConfig) -> [PortForwardConfig] {
        (host.localForwards + host.remoteForwards + host.dynamicForwards)
            .compactMap(mapPortForward)
    }

    /// What an imported ProxyJump means for the form's jump host selection.
    enum JumpHostResolution: Equatable, Sendable {
        /// The config names no jump host.
        case noProxyJump
        /// The first hop matches this saved profile.
        case resolved(UUID)
        /// The config names a first hop that matches no saved profile; the token is kept for the message.
        case unresolved(String)

        /// Shown when an imported ProxyJump cannot be linked, so the old selection is never kept silently.
        var unresolvedMessage: String? {
            guard case .unresolved(let token) = self else { return nil }
            return "ProxyJump \(token) does not match a saved server, so the jump host was cleared. Choose one before saving."
        }
    }

    static func jumpHostResolution(from proxyJump: [String], availableServers: [ServerProfile]) -> JumpHostResolution {
        guard let firstHop = proxyJump.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !firstHop.isEmpty else {
            return .noProxyJump
        }
        if let id = resolveJumpHostID(from: proxyJump, availableServers: availableServers) {
            return .resolved(id)
        }
        return .unresolved(firstHop)
    }

    static func resolveJumpHostID(from proxyJump: [String], availableServers: [ServerProfile]) -> UUID? {
        guard let firstHop = proxyJump.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !firstHop.isEmpty else {
            return nil
        }

        let parsed = parseProxyJumpToken(firstHop)
        let normalizedHost = parsed.host.lowercased()
        // Usernames are case-sensitive (the runtime ProxyJump path uses them verbatim); hostnames
        // and profile names are not.
        func userAndPortAgree(_ server: ServerProfile) -> Bool {
            (parsed.user == nil || server.username == parsed.user)
                && (parsed.port == nil || server.port == parsed.port)
        }

        // An endpoint match (hostname plus the ProxyJump user and port when given) wins; a
        // name-only match is the fallback. Equal candidates keep the first-match order.
        if let endpointMatch = availableServers.first(where: { server in
            server.hostname.lowercased() == normalizedHost && userAndPortAgree(server)
        }) {
            return endpointMatch.id
        }
        // Fallback by explicit profile name only (never displayName, which is the hostname for a
        // nameless profile), and only when every user and port the token states agrees with the
        // profile: a contradicting profile is never linked by guess.
        return availableServers.first(where: { server in
            !server.name.isEmpty
                && server.name.lowercased() == normalizedHost
                && userAndPortAgree(server)
        })?.id
    }

    static func exportConfig(servers: [ServerProfile]) -> String {
        let serverByID = Dictionary(servers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return servers
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            .map { server in
                var lines = [
                    "Host \(hostAlias(for: server))",
                    "  HostName \(server.hostname)",
                    "  User \(server.username)",
                    "  Port \(server.port)",
                ]
                if server.agentForwardingOverride == true {
                    lines.append("  ForwardAgent yes")
                }
                if server.identitiesOnly {
                    lines.append("  IdentitiesOnly yes")
                }
                if let jumpHostID = server.jumpHostID,
                   let jump = serverByID[jumpHostID] {
                    lines.append("  ProxyJump \(jump.username)@\(jump.hostname):\(jump.port)")
                }
                for forward in server.portForwards {
                    lines.append("  \(exportForward(forward))")
                }
                return lines.joined(separator: "\n")
            }
            .joined(separator: "\n\n")
    }

    private static func mapPortForward(_ forward: SSHForwardSpec) -> PortForwardConfig? {
        switch forward.kind {
        case .local:
            guard let targetHost = forward.targetHost, let targetPort = forward.targetPort else {
                return nil
            }
            return PortForwardConfig(
                type: .local,
                bindAddress: forward.bindAddress,
                bindPort: forward.bindPort,
                targetAddress: targetHost,
                targetPort: targetPort
            )
        case .remote:
            guard let targetHost = forward.targetHost, let targetPort = forward.targetPort else {
                return nil
            }
            return PortForwardConfig(
                type: .remote,
                bindAddress: forward.bindAddress,
                bindPort: forward.bindPort,
                targetAddress: targetHost,
                targetPort: targetPort
            )
        case .dynamic:
            return PortForwardConfig(
                type: .dynamic,
                bindAddress: forward.bindAddress,
                bindPort: forward.bindPort
            )
        }
    }

    private static func hostAlias(for server: ServerProfile) -> String {
        let source = server.displayName.isEmpty ? server.hostname : server.displayName
        let alias = source
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
        return alias.isEmpty ? server.hostname : alias
    }

    private static func exportForward(_ forward: PortForwardConfig) -> String {
        switch forward.type {
        case .local:
            return "LocalForward \(forward.bindAddress):\(forward.bindPort) \(forward.targetAddress):\(forward.targetPort)"
        case .remote:
            return "RemoteForward \(forward.bindAddress):\(forward.bindPort) \(forward.targetAddress):\(forward.targetPort)"
        case .dynamic:
            return "DynamicForward \(forward.bindAddress):\(forward.bindPort)"
        }
    }
}
