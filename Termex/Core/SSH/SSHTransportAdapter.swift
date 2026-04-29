import AgentKit
import Foundation
import SSHCore

struct SSHTransportAdapter: Sendable {
    var openShell: @Sendable (
        SSHHost,
        SSHAuthentication,
        [SSHProxyHop],
        Bool,
        AgentIdentityProvider?,
        SSHConnectionTimeouts,
        TimeInterval?,
        Int,
        Int,
        (@Sendable (SSHConnectionProgress) -> Void)?
    ) async throws -> SSHShellSession
    var disconnect: @Sendable (SSHHost, [SSHProxyHop], Bool) async -> Void
    var startForward: @Sendable (
        SSHHost,
        SSHAuthentication,
        SSHForward,
        [SSHProxyHop],
        Bool,
        AgentIdentityProvider?,
        TimeInterval?
    ) async throws -> SSHForwardHandle
    var stopForward: @Sendable (SSHHost, SSHForwardHandle) async -> Void
    var checkForward: @Sendable (SSHHost, SSHForwardHandle) async -> Bool
    var setNetworkPolicy: @Sendable (Bool) async -> Void

    static let live = Self(
        openShell: { host, auth, proxyHops, forwardAgent, agentProvider, timeouts, keepAlive, columns, rows, progress in
            try await SSHClient.shared.openShell(
                on: host,
                auth: auth,
                proxyHops: proxyHops,
                forwardAgent: forwardAgent,
                agentProvider: agentProvider,
                timeouts: timeouts,
                keepAliveInterval: keepAlive,
                initialColumns: columns,
                initialRows: rows,
                progress: progress
            )
        },
        disconnect: { host, proxyHops, forwardAgent in
            await SSHClient.shared.disconnect(host: host, proxyHops: proxyHops, forwardAgent: forwardAgent)
        },
        startForward: { host, auth, forward, proxyHops, forwardAgent, agentProvider, keepAlive in
            try await SSHClient.shared.startForward(
                on: host,
                auth: auth,
                forward: forward,
                proxyHops: proxyHops,
                forwardAgent: forwardAgent,
                agentProvider: agentProvider,
                keepAliveInterval: keepAlive
            )
        },
        stopForward: { host, handle in
            await SSHClient.shared.stopForward(on: host, handle: handle)
        },
        checkForward: { host, handle in
            await SSHClient.shared.isForwardActive(on: host, handle: handle)
        },
        setNetworkPolicy: { allowed in
            await SSHClient.shared.setNetworkConnectionsAllowed(allowed)
        }
    )
}

