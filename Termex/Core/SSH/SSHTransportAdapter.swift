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
        // Runs on the terminal in place of the login shell; nil starts the shell.
        String?,
        (@Sendable (SSHConnectionProgress) -> Void)?,
        // Gets each login banner while the login is still running.
        (@Sendable (SSHLoginBanner) -> Void)?
    ) async throws -> SSHShellSession
    /// Releases the pool lease the given shell took when it opened. Closing
    /// the shell already does this, so after close() it is a no-op.
    var disconnect: @Sendable (SSHShellSession) async -> Void
    var startForward: @Sendable (
        SSHHost,
        SSHAuthentication,
        SSHForward,
        [SSHProxyHop],
        Bool,
        AgentIdentityProvider?,
        SSHConnectionTimeouts,
        TimeInterval?
    ) async throws -> SSHForwardHandle
    var stopForward: @Sendable (SSHHost, SSHForwardHandle) async -> Void
    var checkForward: @Sendable (SSHHost, SSHForwardHandle) async -> Bool
    var setNetworkPolicy: @Sendable (Bool) async -> Void
    /// Whether a client has a connection open through this forward.
    var forwardIsInUse: @Sendable (SSHForwardHandle) async -> Bool = { _ in false }
    /// Closes the connections that no longer answer, and returns when that is known.
    var probeConnections: @Sendable () async -> Void = {}

    static let live = Self(
        openShell: { host, auth, proxyHops, forwardAgent, agentProvider, timeouts, keepAlive, columns, rows, command, progress, loginBanner in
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
                command: command,
                progress: progress,
                loginBanner: loginBanner
            )
        },
        disconnect: { shell in
            await SSHClient.shared.disconnect(shell: shell)
        },
        startForward: { host, auth, forward, proxyHops, forwardAgent, agentProvider, timeouts, keepAlive in
            try await SSHClient.shared.startForward(
                on: host,
                auth: auth,
                forward: forward,
                proxyHops: proxyHops,
                forwardAgent: forwardAgent,
                agentProvider: agentProvider,
                timeouts: timeouts,
                keepAliveInterval: keepAlive
            )
        },
        stopForward: { _, handle in
            await SSHClient.shared.stopForward(handle)
        },
        checkForward: { _, handle in
            await SSHClient.shared.isForwardActive(handle)
        },
        setNetworkPolicy: { allowed in
            await SSHClient.shared.setNetworkConnectionsAllowed(allowed)
        },
        forwardIsInUse: { handle in
            await SSHClient.shared.isForwardInUse(handle)
        },
        probeConnections: {
            await SSHClient.shared.probeAllConnections()
        }
    )
}

