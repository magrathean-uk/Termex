import Foundation

// MARK: - HostConfig Mapping

extension ResolvedHostConfig {
    func asHostConfig(
        authMethod: AuthMethod = .none,
        displayName: String? = nil
    ) -> HostConfig {
        HostConfig(
            displayName: displayName ?? hostAlias,
            hostname: hostName,
            port: port ?? 22,
            username: user ?? "",
            authMethod: authMethod,
            agentForwardingEnabled: forwardAgent ?? false,
            jumpHostID: nil,
            portForwardRules: portForwardRules()
        )
    }

    private func portForwardRules() -> [PortForwardRule] {
        let locals: [PortForwardRule] = localForwards.compactMap { forward in
            guard let targetHost = forward.targetHost, let targetPort = forward.targetPort else { return nil }
            return PortForwardRule(
                kind: .local,
                bindAddress: forward.bindAddress,
                bindPort: forward.bindPort,
                targetHost: targetHost,
                targetPort: targetPort
            )
        }
        let remotes: [PortForwardRule] = remoteForwards.compactMap { forward in
            guard let targetHost = forward.targetHost, let targetPort = forward.targetPort else { return nil }
            return PortForwardRule(
                kind: .remote,
                bindAddress: forward.bindAddress,
                bindPort: forward.bindPort,
                targetHost: targetHost,
                targetPort: targetPort
            )
        }
        let dynamics: [PortForwardRule] = dynamicForwards.map { forward in
            PortForwardRule(
                kind: .dynamic,
                bindAddress: forward.bindAddress,
                bindPort: forward.bindPort,
                targetHost: "",
                targetPort: 0
            )
        }
        return locals + remotes + dynamics
    }
}
