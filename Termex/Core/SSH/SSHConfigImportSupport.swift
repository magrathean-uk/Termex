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
}
