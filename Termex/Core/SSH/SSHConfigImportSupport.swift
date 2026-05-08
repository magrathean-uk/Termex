import ConfigKit
import Foundation

enum SSHConfigImportSupport {
    static func portForwards(from host: ResolvedHostConfig) -> [PortForwardConfig] {
        (host.localForwards + host.remoteForwards + host.dynamicForwards)
            .compactMap(mapPortForward)
    }

    static func resolveJumpHostID(from proxyJump: [String], availableServers: [ServerProfile]) -> UUID? {
        guard let firstHop = proxyJump.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !firstHop.isEmpty else {
            return nil
        }

        let parsed = parseProxyJumpToken(firstHop)
        let normalizedHost = parsed.host.lowercased()

        return availableServers.first(where: { server in
            let nameMatches = server.name.lowercased() == normalizedHost
                || server.displayName.lowercased() == normalizedHost
                || server.hostname.lowercased() == normalizedHost
            let endpointMatches = server.hostname.lowercased() == normalizedHost
                && (parsed.user == nil || server.username.lowercased() == parsed.user!.lowercased())
                && (parsed.port == nil || server.port == parsed.port)
            return nameMatches || endpointMatches
        })?.id
    }

    static func exportConfig(servers: [ServerProfile]) -> String {
        let serverByID = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0) })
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
