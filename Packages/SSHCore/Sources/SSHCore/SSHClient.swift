import Crypto
import Foundation
import NIOCore
import NIOPosix
import AgentKit
import os
@preconcurrency import NIOSSH

private let log = Logger(subsystem: "com.magrathean.Termex", category: "SSHCore")

public struct SSHExecResult: Sendable, Equatable {
    public let stdout: Data
    public let stderr: Data
    public let exitStatus: Int32

    public init(stdout: Data, stderr: Data, exitStatus: Int32) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitStatus = exitStatus
    }
}

/// One holder count per connection object, so a lease outlives the
/// connection's slot in the pool and is always released on its own connection.
private struct ConnectionLease {
    let connection: SSHConnection
    var count: Int
}

/// The single in-flight connect for a route and the callers waiting on it.
private struct ConnectFlight {
    let id: UUID
    let establish: EstablishConnection
    let banners: LoginBannerRelay
    var task: Task<Void, Never>?
    var waiters: [UUID: ConnectWaiter]
}

private struct ConnectWaiter {
    let continuation: CheckedContinuation<SSHConnection, Error>
    let loginBanner: LoginBannerCallback?
}

typealias LoginBannerCallback = @Sendable (SSHLoginBanner) -> Void
/// Makes the connection of a route and reports the banners of its logins.
typealias EstablishConnection = @Sendable (@escaping LoginBannerCallback) async throws -> SSHConnection

/// Gives the banners of one connect to every caller that waits for it. A caller
/// that joins late first gets those that came before, in their order.
/// Callbacks run under the lock, so none is missed, repeated or called after
/// `remove` returns. They must not block or call the relay.
private final class LoginBannerRelay: @unchecked Sendable {
    private let lock = NSLock()
    /// AuthPromiseBox limits what one server can add here.
    private var received: [SSHLoginBanner] = []
    private var callbacks: [UUID: LoginBannerCallback] = [:]

    func add(_ callback: LoginBannerCallback?, for waiterID: UUID) {
        guard let callback else { return }
        lock.withLock {
            received.forEach(callback)
            callbacks[waiterID] = callback
        }
    }

    func remove(_ waiterID: UUID) {
        lock.withLock { _ = callbacks.removeValue(forKey: waiterID) }
    }

    /// For a connect that nobody waits for any more; it can still log in later.
    func removeAll() {
        lock.withLock { callbacks.removeAll() }
    }

    func deliver(_ banner: SSHLoginBanner) {
        lock.withLock {
            received.append(banner)
            callbacks.values.forEach { $0(banner) }
        }
    }
}

public actor SSHClient {
    public static let shared = SSHClient()

    private let group: EventLoopGroup
    private var connections: [ConnectionKey: SSHConnection] = [:]
    private var hostKeyValidator: SSHHostKeyValidating?
    /// Leases are keyed by connection identity, not route, so a holder of a
    /// replaced or invalidated connection can never release or close its successor.
    private var connectionLeases: [UUID: ConnectionLease] = [:]
    /// At most one in-flight connect per route; concurrent callers wait on it.
    private var connectFlights: [ConnectionKey: ConnectFlight] = [:]
    /// Shell and SFTP sessions that still owe one release, by holder id, with
    /// the lease each took. A session can be released from more than one path
    /// (its close, `disconnect(shell:)`, a failed open's catch); the holder id
    /// makes every release after the first a no-op, so none can steal a
    /// sibling's lease or release a connection the session never held.
    private var holders: [UUID: (key: ConnectionKey, connectionID: UUID)] = [:]
    private var forwardLeases = ForwardLeaseRegistry<ConnectionKey>()
    private var networkConnectionsAllowed = true
    private(set) var isShutdown = false
    private let reconnectBackoff: ExponentialBackoff
    private let reconnectSleep: @Sendable (TimeInterval) async throws -> Void
    private let reconnectRandomFraction: @Sendable () -> Double
    /// Awaited keepalive probe behind the #56 keep-or-reconnect decision.
    private let livenessProbe: @Sendable (SSHConnection, Channel) async -> Bool
    private let beforeShellOpen: @Sendable () async throws -> Void

    public init() {
        self.beforeShellOpen = {}
        self.livenessProbe = { await $0.checkLiveness(on: $1) }
        self.reconnectBackoff = .default
        self.reconnectSleep = { seconds in
            let nanos = UInt64(max(seconds, 0) * 1_000_000_000)
            try await Task.sleep(nanoseconds: nanos)
        }
        self.reconnectRandomFraction = {
            Double.random(in: -1...1)
        }
        // iOS requires single-threaded NIO; multi-threading causes scheduler issues on iOS.
        self.group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    }

    init(
        reconnectBackoff: ExponentialBackoff,
        reconnectSleep: @escaping @Sendable (TimeInterval) async throws -> Void,
        reconnectRandomFraction: @escaping @Sendable () -> Double,
        livenessProbe: @escaping @Sendable (SSHConnection, Channel) async -> Bool = { await $0.checkLiveness(on: $1) },
        beforeShellOpen: @escaping @Sendable () async throws -> Void = {}
    ) {
        self.beforeShellOpen = beforeShellOpen
        self.livenessProbe = livenessProbe
        self.reconnectBackoff = reconnectBackoff
        self.reconnectSleep = reconnectSleep
        self.reconnectRandomFraction = reconnectRandomFraction
        // iOS requires single-threaded NIO; multi-threading causes scheduler issues on iOS.
        self.group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    }

    deinit {
        // Do NOT call syncShutdownGracefully here — it blocks the calling
        // thread and will deadlock if deinit runs on an NIO EventLoop thread.
        // The explicit shutdown() method handles clean teardown.
        if !isShutdown {
            log.warning("SSHClient deallocated without explicit shutdown()")
        }
    }
    
    /// Explicitly shutdown the SSH client and clean up all resources.
    /// Call this during app termination to ensure proper cleanup.
    public func shutdown() async throws {
        guard !isShutdown else { return }
        isShutdown = true
        
        // Close all active connections first
        await closeAll(dropAllConnections())
        
        // Now shutdown the event loop group
        try await group.shutdownGracefully()
    }

    /// Probes every open connection with an immediate short-deadline
    /// keepalive. Call after a network path change: probes that go unanswered
    /// close their channels, which surfaces as a normal disconnect to session
    /// owners and lets reconnect/tmux-resume run right away.
    /// Returns when every probe is decided, so that the caller can then check
    /// what else ran over a connection that is gone.
    public func probeAllConnections() async {
        let probe = livenessProbe
        let candidates = openConnections
        await withTaskGroup(of: Void.self) { group in
            for connection in candidates where connection.isActive {
                guard let channel = connection.channel else { continue }
                group.addTask { _ = await probe(connection, channel) }
            }
        }
    }

    /// `command` replaces the login shell: the server runs it on a terminal of
    /// its own. It is never sent a second time, because it could take effect
    /// twice. `loginBanner` gets each banner as it arrives, before the login
    /// ends, also when another caller started that login; `bannerMessage` of the
    /// session has the text again afterwards.
    public func openShell(
        on host: SSHHost,
        auth: SSHAuthentication,
        proxyHops: [SSHProxyHop] = [],
        forwardAgent: Bool = false,
        agentProvider: AgentIdentityProvider? = nil,
        timeouts: SSHConnectionTimeouts = .default,
        keepAliveInterval: TimeInterval? = nil,
        initialColumns: Int = 80,
        initialRows: Int = 24,
        command: String? = nil,
        progress: (@Sendable (SSHConnectionProgress) -> Void)? = nil,
        loginBanner: (@Sendable (SSHLoginBanner) -> Void)? = nil
    ) async throws -> SSHShellSession {
        let key = ConnectionKey(host: host, auth: auth, proxyHops: proxyHops, forwardAgent: forwardAgent, agentProvider: agentProvider)
        let attempt = CommandAttempt()
        return try await withPooledConnection(for: key, attempt: attempt) {
            try await connect(
                host: host,
                auth: auth,
                proxyHops: proxyHops,
                forwardAgent: forwardAgent,
                agentProvider: agentProvider,
                timeouts: timeouts,
                keepAliveInterval: keepAliveInterval,
                progress: progress,
                loginBanner: loginBanner
            )
        } open: { connection in
            progress?(.openingShell)
            guard let channel = connection.channel, channel.isActive else {
                await releaseConnection(key, connectionID: connection.connectionID)
                throw SSHCoreError.connectionLost
            }
            let slot = ChildChannelSlot()
            return try await openLeasedShell(on: connection, key: key, timeout: timeouts.shellChannelOpen, slot: slot) {
                try await self.beforeShellOpen()
                return try await self.createShellSession(
                    on: channel,
                    host: host,
                    slot: slot,
                    initialColumns: initialColumns,
                    initialRows: initialRows,
                    requestAgentForwarding: connection.requestsAgentForwarding,
                    command: command,
                    attempt: attempt
                )
            }
        }
    }

    public func openSFTP(
        on host: SSHHost,
        auth: SSHAuthentication,
        proxyHops: [SSHProxyHop] = [],
        forwardAgent: Bool = false,
        agentProvider: AgentIdentityProvider? = nil,
        timeouts: SSHConnectionTimeouts = .default,
        keepAliveInterval: TimeInterval? = nil,
        progress: (@Sendable (SSHConnectionProgress) -> Void)? = nil
    ) async throws -> SFTPSession {
        let key = ConnectionKey(host: host, auth: auth, proxyHops: proxyHops, forwardAgent: forwardAgent, agentProvider: agentProvider)
        return try await withPooledConnection(for: key) {
            try await connect(
                host: host,
                auth: auth,
                proxyHops: proxyHops,
                forwardAgent: forwardAgent,
                agentProvider: agentProvider,
                timeouts: timeouts,
                keepAliveInterval: keepAliveInterval,
                progress: progress
            )
        } open: { connection in
            let holder = beginHolder(on: connection, key: key)
            do {
                progress?(.openingShell)
                return try await openSFTPSession(on: connection, holder: holder, timeout: timeouts.shellChannelOpen)
            } catch {
                await releaseHolder(holder)
                throw error
            }
        }
    }

    /// `timeout` is the time the command itself may take; opening its channel
    /// has the limit in `timeouts`. A command is started at most once: after
    /// the request went out, no failure leads to a second attempt.
    public func executeCommand(
        _ command: String,
        on host: SSHHost,
        auth: SSHAuthentication,
        proxyHops: [SSHProxyHop] = [],
        forwardAgent: Bool = false,
        agentProvider: AgentIdentityProvider? = nil,
        timeouts: SSHConnectionTimeouts = .default,
        keepAliveInterval: TimeInterval? = nil,
        timeout: TimeInterval = 15,
        progress: (@Sendable (SSHConnectionProgress) -> Void)? = nil
    ) async throws -> SSHExecResult {
        let key = ConnectionKey(host: host, auth: auth, proxyHops: proxyHops, forwardAgent: forwardAgent, agentProvider: agentProvider)
        let attempt = CommandAttempt()
        return try await withPooledConnection(for: key, attempt: attempt) {
            try await connect(
                host: host,
                auth: auth,
                proxyHops: proxyHops,
                forwardAgent: forwardAgent,
                agentProvider: agentProvider,
                timeouts: timeouts,
                keepAliveInterval: keepAliveInterval,
                progress: progress
            )
        } open: { connection in
            do {
                let result = try await executeCommand(
                    command,
                    on: connection,
                    openTimeout: timeouts.shellChannelOpen,
                    timeout: timeout,
                    attempt: attempt
                )
                await releaseConnection(key, connectionID: connection.connectionID)
                return result
            } catch {
                await releaseConnection(key, connectionID: connection.connectionID)
                throw error
            }
        }
    }

    /// Releases the connection lease `shell` took when it opened, and only
    /// that one. Closing the shell does the same; whichever comes first
    /// releases and the other is a no-op. A shell the pool already dropped
    /// (network disabled, shutdown) releases nothing.
    public func disconnect(shell: SSHShellSession) async {
        guard let holder = shell.leaseHolder else { return }
        await releaseHolder(holder)
    }

    public func setHostKeyValidator(_ validator: SSHHostKeyValidating?) {
        hostKeyValidator = validator
    }

    public func setNetworkConnectionsAllowed(_ allowed: Bool) async {
        networkConnectionsAllowed = allowed
        guard !allowed else { return }

        await closeAll(dropAllConnections())
    }

    /// Stops new use of the open connections to this server and of those that go
    /// through it as a jump host, so the next session checks its host key again.
    /// Call it when the trust in the server is withdrawn. Sessions that are open
    /// keep their connection until they end.
    public func retireConnections(hostname: String, port: Int) {
        for key in connections.keys where key.leads(to: hostname, port: port) {
            connections.removeValue(forKey: key)
        }
        // A connect in progress can have passed the check already, so it starts over.
        for (key, flight) in connectFlights where key.leads(to: hostname, port: port) {
            flight.task?.cancel()
            flight.banners.removeAll()
            startFlight(for: key, waiters: flight.waiters, establish: flight.establish)
        }
    }

    public func startForward(
        on host: SSHHost,
        auth: SSHAuthentication,
        forward: SSHForward,
        proxyHops: [SSHProxyHop] = [],
        forwardAgent: Bool = false,
        agentProvider: AgentIdentityProvider? = nil,
        timeouts: SSHConnectionTimeouts = .default,
        keepAliveInterval: TimeInterval? = nil
    ) async throws -> SSHForwardHandle {
        // Port 0 lets the listening side choose; a target needs a real port.
        if forward.bindPort != 0 {
            try SSHInvalidPortError.check(forward.bindPort)
        }
        if forward.kind != .dynamic, let targetPort = forward.targetPort {
            try SSHInvalidPortError.check(targetPort)
        }
        let key = ConnectionKey(host: host, auth: auth, proxyHops: proxyHops, forwardAgent: forwardAgent, agentProvider: agentProvider)
        return try await withPooledConnection(for: key) {
            try await connect(
                host: host,
                auth: auth,
                proxyHops: proxyHops,
                forwardAgent: forwardAgent,
                agentProvider: agentProvider,
                timeouts: timeouts,
                keepAliveInterval: keepAliveInterval
            )
        } open: { connection in
            let manager = connection.forwardManager
            do {
                let handle: SSHForwardHandle
                switch forward.kind {
                case .local:
                    handle = try await manager.startLocalForward(forward)
                case .dynamic:
                    handle = try await manager.startDynamicForward(forward)
                case .remote:
                    handle = try await manager.startRemoteForward(forward, answerWithin: timeouts.shellChannelOpen)
                }
                forwardLeases.bind(handle, owner: key, connectionID: connection.connectionID)
                return handle
            } catch {
                await releaseConnection(key, connectionID: connection.connectionID)
                throw error
            }
        }
    }

    public func stopForward(_ handle: SSHForwardHandle) async {
        guard let lease = forwardLeases.remove(handle) else {
            return
        }
        // Found by its lease: the pool can hold a newer connection for this route,
        // or none, while the listener of this forward is still open.
        if let connection = connectionLeases[lease.connectionID]?.connection {
            await connection.forwardManager.stopForward(handle)
        }
        await releaseConnection(lease.owner, connectionID: lease.connectionID)
    }

    /// Whether the forward still carries connections. False as soon as the SSH
    /// connection under it is gone, also while its listener is still open.
    public func isForwardActive(_ handle: SSHForwardHandle) async -> Bool {
        guard let lease = forwardLeases.entry(for: handle),
              let connection = connectionLeases[lease.connectionID]?.connection else {
            return false
        }
        return await connection.forwardManager.isForwardActive(handle)
    }

    /// Whether a client has a connection open through this forward.
    public func isForwardInUse(_ handle: SSHForwardHandle) async -> Bool {
        guard let lease = forwardLeases.entry(for: handle),
              let connection = connectionLeases[lease.connectionID]?.connection else {
            return false
        }
        return await connection.forwardManager.isForwardInUse(handle)
    }

    // MARK: - Connection Management

    /// Runs `open` on the pooled connection of a route, and once more after a
    /// failure that says something about the connection and not about the request.
    /// `connect` returns a connection with a lease; `open` keeps that lease for
    /// what it opened, or gives it back before it returns or throws. Nothing is
    /// repeated once `attempt` has sent its request to the server.
    private func withPooledConnection<T: Sendable>(
        for key: ConnectionKey,
        attempt: CommandAttempt? = nil,
        connect: () async throws -> SSHConnection,
        open: (SSHConnection) async throws -> T
    ) async throws -> T {
        var didRetry = false
        while true {
            let connection = try await connect()
            do {
                return try await open(connection)
            } catch {
                guard !didRetry, attempt?.requestWasSent != true, shouldRetryAfterReconnect(error) else {
                    throw error
                }
                if try await shouldInvalidateAfterOpenFailure(error, on: connection) {
                    await invalidateConnection(for: key, connectionID: connection.connectionID)
                }
                try await sleepBeforeReconnectRetry(attempt: 1)
                didRetry = true
            }
        }
    }

    private func connect(
        host: SSHHost,
        auth: SSHAuthentication,
        proxyHops: [SSHProxyHop],
        forwardAgent: Bool,
        agentProvider: AgentIdentityProvider?,
        timeouts: SSHConnectionTimeouts,
        keepAliveInterval: TimeInterval?,
        progress: (@Sendable (SSHConnectionProgress) -> Void)? = nil,
        loginBanner: (@Sendable (SSHLoginBanner) -> Void)? = nil
    ) async throws -> SSHConnection {
        // The returned connection carries a lease for the caller, who must
        // release (or invalidate) it exactly once.
        guard networkConnectionsAllowed else {
            throw SSHCoreError.connectionsDisabled
        }
        // Checked for the whole route before anything connects. A number that
        // does not fit into 16 bits would end the app further down.
        for hop in proxyHops {
            try SSHInvalidPortError.check(hop.host.port)
        }
        try SSHInvalidPortError.check(host.port)

        if proxyHops.isEmpty {
            return try await connectDirect(
                host: host,
                auth: auth,
                forwardAgent: forwardAgent,
                agentProvider: agentProvider,
                timeouts: timeouts,
                keepAliveInterval: keepAliveInterval,
                progress: progress,
                loginBanner: loginBanner
            )
        }
        return try await connectViaProxy(
            host: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            timeouts: timeouts,
            keepAliveInterval: keepAliveInterval,
            progress: progress,
            loginBanner: loginBanner
        )
    }

    private func connectDirect(
        host: SSHHost,
        auth: SSHAuthentication,
        forwardAgent: Bool,
        agentProvider: AgentIdentityProvider?,
        timeouts: SSHConnectionTimeouts,
        keepAliveInterval: TimeInterval?,
        progress: (@Sendable (SSHConnectionProgress) -> Void)? = nil,
        loginBanner: (@Sendable (SSHLoginBanner) -> Void)? = nil
    ) async throws -> SSHConnection {
        let key = ConnectionKey(host: host, auth: auth, proxyHops: [], forwardAgent: forwardAgent, agentProvider: agentProvider)
        return try await pooledConnection(
            for: key,
            keepAliveInterval: keepAliveInterval,
            loginBanner: loginBanner
        ) { reportBanner in
            try await self.connectDirectEphemeral(
                host: host,
                auth: auth,
                forwardAgent: forwardAgent,
                agentProvider: agentProvider,
                timeouts: timeouts,
                keepAliveInterval: keepAliveInterval,
                progress: progress,
                loginBanner: reportBanner
            )
        }
    }

    /// `jumpHost` names the server when it is not the destination of the route.
    private func connectDirectEphemeral(
        host: SSHHost,
        auth: SSHAuthentication,
        jumpHost: SSHJumpHost? = nil,
        forwardAgent: Bool,
        agentProvider: AgentIdentityProvider?,
        timeouts: SSHConnectionTimeouts,
        keepAliveInterval: TimeInterval?,
        progress: (@Sendable (SSHConnectionProgress) -> Void)? = nil,
        loginBanner: (@Sendable (SSHLoginBanner) -> Void)? = nil
    ) async throws -> SSHConnection {
        let connection = SSHConnection(host: host, group: group, forwardAgent: forwardAgent, agentProvider: agentProvider)
        let authBox = AuthPromiseBox(banners: loginBanner, from: host)
        do {
            connection.channel = try await openChannel(
                host: host,
                auth: auth,
                connection: connection,
                authBox: authBox,
                timeouts: timeouts,
                progress: progress
            )
        } catch {
            throw SSHConnectionFailure.describing(error, jumpHost: jumpHost, banner: authBox.bannerMessage)
        }
        connection.bannerMessage = authBox.bannerMessage
        connection.applyKeepAlive(interval: keepAliveInterval)
        return connection
    }

    private func connectViaProxy(
        host: SSHHost,
        auth: SSHAuthentication,
        proxyHops: [SSHProxyHop],
        forwardAgent: Bool,
        agentProvider: AgentIdentityProvider?,
        timeouts: SSHConnectionTimeouts,
        keepAliveInterval: TimeInterval?,
        progress: (@Sendable (SSHConnectionProgress) -> Void)? = nil,
        loginBanner: (@Sendable (SSHLoginBanner) -> Void)? = nil
    ) async throws -> SSHConnection {
        let key = ConnectionKey(host: host, auth: auth, proxyHops: proxyHops, forwardAgent: forwardAgent, agentProvider: agentProvider)
        return try await pooledConnection(
            for: key,
            keepAliveInterval: keepAliveInterval,
            loginBanner: loginBanner
        ) { reportBanner in
            try await self.establishProxiedConnection(
                host: host,
                auth: auth,
                proxyHops: proxyHops,
                forwardAgent: forwardAgent,
                agentProvider: agentProvider,
                timeouts: timeouts,
                keepAliveInterval: keepAliveInterval,
                progress: progress,
                loginBanner: reportBanner
            )
        }
    }

    private func establishProxiedConnection(
        host: SSHHost,
        auth: SSHAuthentication,
        proxyHops: [SSHProxyHop],
        forwardAgent: Bool,
        agentProvider: AgentIdentityProvider?,
        timeouts: SSHConnectionTimeouts,
        keepAliveInterval: TimeInterval?,
        progress: (@Sendable (SSHConnectionProgress) -> Void)?,
        loginBanner: (@Sendable (SSHLoginBanner) -> Void)?
    ) async throws -> SSHConnection {
        var chain = proxyHops
        chain.append(SSHProxyHop(host: host, authentication: auth, forwardAgent: forwardAgent))

        guard let first = chain.first else {
            throw SSHCoreError.connectionLost
        }

        var currentConnection: SSHConnection?
        do {
            currentConnection = try await connectDirectEphemeral(
                host: first.host,
                auth: first.authentication,
                jumpHost: SSHJumpHost(proxyHops, index: 0),
                forwardAgent: first.forwardAgent,
                agentProvider: agentProvider,
                timeouts: timeouts,
                keepAliveInterval: keepAliveInterval,
                progress: progress,
                loginBanner: loginBanner
            )

            for (index, hop) in chain.enumerated().dropFirst() {
                guard let activeConnection = currentConnection else {
                    throw SSHCoreError.connectionLost
                }
                let nextConnection = SSHConnection(
                    host: hop.host,
                    group: group,
                    parent: activeConnection,
                    forwardAgent: hop.forwardAgent,
                    agentProvider: agentProvider
                )
                let authBox = AuthPromiseBox(banners: loginBanner, from: hop.host)
                do {
                    nextConnection.channel = try await self.openChannel(
                        over: activeConnection,
                        targetHost: hop.host.hostname,
                        targetPort: hop.host.port,
                        host: hop.host,
                        jumpHosts: chain[..<index].map(\.host),
                        auth: hop.authentication,
                        connection: nextConnection,
                        authBox: authBox,
                        timeouts: timeouts,
                        progress: progress
                    )
                } catch {
                    throw SSHConnectionFailure.describing(
                        error,
                        jumpHost: SSHJumpHost(proxyHops, index: index),
                        banner: authBox.bannerMessage
                    )
                }
                nextConnection.bannerMessage = authBox.bannerMessage
                nextConnection.applyKeepAlive(interval: keepAliveInterval)
                currentConnection = nextConnection
            }

            guard let finalConnection = currentConnection else {
                throw SSHCoreError.connectionLost
            }
            return finalConnection
        } catch {
            await currentConnection?.close()
            throw error
        }
    }

    /// The algorithms for the key types that are trusted for this host, strongest first.
    private func preferredHostKeyAlgorithms(for host: SSHHost) async -> [String] {
        guard let hostKeyValidator else { return [] }
        return await hostKeyValidator.trustedKeyTypes(for: host).flatMap { keyType in
            keyType == "ssh-rsa" ? ["rsa-sha2-512", "rsa-sha2-256", "ssh-rsa"] : [keyType]
        }
    }

    private func openChannel(
        host: SSHHost,
        auth: SSHAuthentication,
        connection: SSHConnection,
        authBox: AuthPromiseBox,
        timeouts: SSHConnectionTimeouts,
        progress: (@Sendable (SSHConnectionProgress) -> Void)? = nil
    ) async throws -> Channel {
        let validator = hostKeyValidator
        // Parse and decrypt keys before touching the network, off the event
        // loop. A key that cannot be used fails here instead of degrading to
        // `none` authentication.
        let resolvedAuth = try await resolveAuthentication(for: host, auth: auth)
        let hostKeyAlgorithms = await preferredHostKeyAlgorithms(for: host)

        let clampedTransportTimeout = max(1, timeouts.transportConnect)
        let timeoutAmount = TimeAmount.nanoseconds(Int64(clampedTransportTimeout * 1_000_000_000))
        log.info("SSH: TCP connecting to \(host.hostname):\(host.port) (timeout=\(clampedTransportTimeout)s)")
        progress?(.connectingTransport)
        let bootstrap = ClientBootstrap(group: group)
            .connectTimeout(timeoutAmount)
            .channelInitializer { channel in
                let channelID = ObjectIdentifier(channel)
                let authDelegate = makeAuthDelegate(
                    for: host,
                    resolved: resolvedAuth,
                    onRejection: { authBox.noteRejection(for: channelID) }
                ) { error in
                    authBox.failIfNeeded(channelID: channelID, error)
                }
                let serverAuth = HostKeyValidationDelegate(host: host, validator: validator)

                var configuration = SSHClientConfiguration(userAuthDelegate: authDelegate, serverAuthDelegate: serverAuth)
                configuration.preferredHostKeyAlgorithms = hostKeyAlgorithms
                let handler = NIOSSHHandler(
                    role: .client(configuration),
                    allocator: channel.allocator,
                    inboundChildChannelInitializer: connection.inboundChildChannelInitializer
                )

                // Create a promise to wait for auth completion
                let authPromise = channel.eventLoop.makePromise(of: Void.self)
                authBox.register(authPromise, validation: serverAuth, for: channelID)
                let authHandler = AuthCompletionHandler(channelID: channelID, authBox: authBox)

                do {
                    try channel.pipeline.syncOperations.addHandler(InboundActivityHandler(connection: connection))
                    try channel.pipeline.syncOperations.addHandler(handler)
                    try channel.pipeline.syncOperations.addHandler(authHandler)
                    return channel.eventLoop.makeSucceededFuture(())
                } catch {
                    authBox.failIfNeeded(channelID: channelID, error)
                    return channel.eventLoop.makeFailedFuture(error)
                }
            }

        // TCP connect — NIO handles the connect timeout via .connectTimeout() above.
        // Using .get() avoids the withCheckedThrowingContinuation double-resume race that
        // occurs when the Swift task-group timeout fires at the same moment as NIO's own timer.
        let channel: Channel
        do {
            channel = try await bootstrap.connect(host: host.hostname, port: host.port).get()
        } catch {
            authBox.failAllIfNeeded(error)
            throw error
        }
        log.info("SSH: TCP connected to \(host.hostname):\(host.port), waiting for auth...")

        // SSH auth has no NIO-native timeout, so guard it with a Swift-level one.
        let channelID = ObjectIdentifier(channel)
        if let login = authBox.login(for: channelID) {
            do {
                progress?(.authenticating)
                try await withTimeout(
                    seconds: timeouts.interactiveHandshake,
                    // The time in which the user checks the host key is not the server's.
                    pausedWhile: { authBox.isCheckingHostKey(on: channelID) }
                ) {
                    try await login.get()
                }
            } catch {
                authBox.failIfNeeded(channelID: channelID, error)
                try? await channel.close(mode: .all).get()
                throw error
            }
        } else {
            try? await channel.close(mode: .all).get()
            throw SSHCoreError.connectionLost
        }
        log.info("SSH: Auth completed for \(host.hostname):\(host.port)")

        return channel
    }

    private func openChannel(
        over parentConnection: SSHConnection,
        targetHost: String,
        targetPort: Int,
        host: SSHHost,
        jumpHosts: [SSHHost],
        auth: SSHAuthentication,
        connection: SSHConnection,
        authBox: AuthPromiseBox,
        timeouts: SSHConnectionTimeouts,
        progress: (@Sendable (SSHConnectionProgress) -> Void)? = nil
    ) async throws -> Channel {
        let validator = hostKeyValidator
        let resolvedAuth = try await resolveAuthentication(for: host, auth: auth)
        let hostKeyAlgorithms = await preferredHostKeyAlgorithms(for: host)
        let hopSlot = ChildChannelSlot()

        let channel: Channel
        do {
            channel = try await withTimeout(
                seconds: max(1, timeouts.transportConnect),
                onAbandon: { hopSlot.abandon() },
                discardLate: { late in try? await late.close(mode: .all).get() }
            ) {
                try await parentConnection.openDirectTCPIPChannel(
                targetHost: targetHost,
                targetPort: targetPort,
                originatorAddress: parentConnection.channel?.localAddress
            ) { childChannel, channelType in
                guard case .directTCPIP = channelType else {
                    return childChannel.eventLoop.makeFailedFuture(SSHCoreError.invalidChannel)
                }
                // A hop channel opened after the timeout or cancel is closed at once.
                guard hopSlot.adopt(childChannel) else {
                    return childChannel.eventLoop.makeFailedFuture(CancellationError())
                }

                let channelID = ObjectIdentifier(childChannel)
                let authDelegate = makeAuthDelegate(
                    for: host,
                    resolved: resolvedAuth,
                    onRejection: { authBox.noteRejection(for: channelID) }
                ) { error in
                    authBox.failIfNeeded(channelID: channelID, error)
                }
                let serverAuth = HostKeyValidationDelegate(host: host, jumpHosts: jumpHosts, validator: validator)
                var configuration = SSHClientConfiguration(userAuthDelegate: authDelegate, serverAuthDelegate: serverAuth)
                configuration.preferredHostKeyAlgorithms = hostKeyAlgorithms
                let handler = NIOSSHHandler(
                    role: .client(configuration),
                    allocator: childChannel.allocator,
                    inboundChildChannelInitializer: connection.inboundChildChannelInitializer
                )
                let authPromise = childChannel.eventLoop.makePromise(of: Void.self)
                authBox.register(authPromise, validation: serverAuth, for: channelID)
                let authHandler = AuthCompletionHandler(channelID: channelID, authBox: authBox)

                do {
                    try childChannel.pipeline.syncOperations.addHandler(SSHWrapperHandler())
                    try childChannel.pipeline.syncOperations.addHandler(InboundActivityHandler(connection: connection))
                    try childChannel.pipeline.syncOperations.addHandler(handler)
                    try childChannel.pipeline.syncOperations.addHandler(authHandler)
                    return childChannel.eventLoop.makeSucceededFuture(())
                } catch {
                    authBox.failIfNeeded(channelID: channelID, error)
                    return childChannel.eventLoop.makeFailedFuture(error)
                }
            }.get()
            }
        } catch {
            authBox.failAllIfNeeded(error)
            throw error
        }

        // Guard proxy-hop auth with timeout — the promise may never resolve if
        // the tunnel breaks or the remote server is unresponsive.
        let channelID = ObjectIdentifier(channel)
        if let login = authBox.login(for: channelID) {
            do {
                progress?(.authenticating)
                try await withTimeout(
                    seconds: timeouts.interactiveHandshake,
                    // The time in which the user checks the host key is not the server's.
                    pausedWhile: { authBox.isCheckingHostKey(on: channelID) }
                ) {
                    try await login.get()
                }
            } catch {
                authBox.failIfNeeded(channelID: channelID, error)
                // Not awaited: this close completes only when the jump host answers it.
                channel.close(mode: .all, promise: nil)
                throw error
            }
        } else {
            channel.close(mode: .all, promise: nil)
            throw SSHCoreError.connectionLost
        }
        return channel
    }

    /// Opens a shell on `connection`, whose pool lease the caller already
    /// took, and registers it with the pool. On any failure the lease is
    /// released here, so the caller must not release it again.
    /// A shell that finishes opening after the timeout or the caller's cancel
    /// is closed at once and never registered; `slot` closes its child
    /// channel even if no session was built yet.
    func openLeasedShell(
        on connection: SSHConnection,
        key: ConnectionKey,
        timeout: TimeInterval,
        slot: ChildChannelSlot,
        open: @escaping @Sendable () async throws -> SSHShellSession
    ) async throws -> SSHShellSession {
        do {
            let session = try await withTimeout(
                seconds: timeout,
                onAbandon: { slot.abandon() },
                discardLate: { await $0.close() },
                operation: open
            )
            // Won the race, but the caller was cancelled before it could
            // take the shell: close it rather than hand a lease to nobody.
            // The close is fired, not awaited: a peer that delays its
            // CHANNEL_CLOSE reply must not hold the lease, which the catch
            // below releases at once.
            if Task.isCancelled {
                Task { await session.close() }
                throw CancellationError()
            }
            session.bannerMessage = connection.bannerMessage
            registerShell(session, on: connection, key: key)
            return session
        } catch {
            await releaseConnection(key, connectionID: connection.connectionID)
            throw error
        }
    }

    func createShellSession(
        on channel: Channel,
        host: SSHHost,
        slot: ChildChannelSlot,
        initialColumns: Int,
        initialRows: Int,
        requestAgentForwarding: Bool,
        command: String? = nil,
        attempt: CommandAttempt? = nil
    ) async throws -> SSHShellSession {
            try await withCheckedThrowingContinuation { continuation in
                let resumeLock = NSLock()
                nonisolated(unsafe) var didResume = false

                @Sendable func resumeOnce(_ result: Result<SSHShellSession, Error>) {
                    resumeLock.lock()
                    defer { resumeLock.unlock() }
                    guard !didResume else { return }
                    didResume = true
                    continuation.resume(with: result)
                }

                channel.pipeline.handler(type: NIOSSHHandler.self).flatMap { sshHandler in
                    let promise = channel.eventLoop.makePromise(of: Channel.self)
                    
                    // Built by the initializer, handed out only once the server
                    // has started the shell. Both run on the parent's event loop.
                    nonisolated(unsafe) var built: SSHShellSession?

                    sshHandler.createChannel(promise, channelType: .session) { childChannel, channelType in
                        guard case .session = channelType else {
                            return childChannel.eventLoop.makeFailedFuture(SSHCoreError.invalidChannel)
                        }
                        guard slot.adopt(childChannel) else {
                            return childChannel.eventLoop.makeFailedFuture(CancellationError())
                        }

                        let output = ShellOutputQueue()
                        let handler = ShellChannelHandler(
                            output: output,
                            terminal: host.terminal,
                            initialColumns: initialColumns,
                            initialRows: initialRows,
                            requestAgentForwarding: requestAgentForwarding,
                            command: command,
                            attempt: attempt
                        ) { opened in
                            let session = built
                            built = nil
                            switch opened {
                            case .success:
                                guard let session else {
                                    resumeOnce(.failure(SSHCoreError.invalidChannel))
                                    return
                                }
                                resumeOnce(.success(session))
                            case .failure(let error):
                                resumeOnce(.failure(error))
                            }
                        }

                        return childChannel.pipeline.addHandler(handler).map {
                            built = SSHShellSession(channel: childChannel, output: output)
                        }
                    }
                    // Only a failed open ends here. Success is the handler's
                    // report, so a late or missing confirmation or shell reply
                    // stays inside the open's timeout.
                    return promise.futureResult
                }.whenFailure { error in
                    resumeOnce(.failure(error))
                }
            }
    }

    private func openSFTPSession(on connection: SSHConnection, holder: UUID, timeout: TimeInterval) async throws -> SFTPSession {
        guard let channel = connection.channel, channel.isActive else {
            throw SSHCoreError.connectionLost
        }

        let slot = ChildChannelSlot()
        return try await withTimeout(
            seconds: timeout,
            onAbandon: { slot.abandon() },
            discardLate: { await $0.close() }
        ) {
            try await withCheckedThrowingContinuation { continuation in
                let resumeLock = NSLock()
                nonisolated(unsafe) var didResume = false

                @Sendable func resumeOnce(_ result: Result<SFTPSession, Error>) {
                    resumeLock.lock()
                    defer { resumeLock.unlock() }
                    guard !didResume else { return }
                    didResume = true
                    continuation.resume(with: result)
                }

                channel.pipeline.handler(type: NIOSSHHandler.self).flatMap { sshHandler in
                    let promise = channel.eventLoop.makePromise(of: Channel.self)

                    sshHandler.createChannel(promise, channelType: .session) { childChannel, channelType in
                        guard case .session = channelType else {
                            return childChannel.eventLoop.makeFailedFuture(SSHCoreError.invalidChannel)
                        }
                        guard slot.adopt(childChannel) else {
                            return childChannel.eventLoop.makeFailedFuture(CancellationError())
                        }

                        let writer = SFTPChannelWriter(channel: childChannel)
                        let session = SFTPSession(writer: writer, channel: childChannel) {
                            await self.releaseHolder(holder)
                        }
                        let handler = SFTPChannelHandler(session: session) { result in
                            resumeOnce(result)
                        }
                        self.releaseHolder(holder, whenClosed: childChannel.closeFuture)

                        return childChannel.pipeline.addHandler(handler)
                    }

                    return promise.futureResult
                }.whenFailure { error in
                    resumeOnce(.failure(error))
                }
            }
        }
    }

    private func executeCommand(
        _ command: String,
        on connection: SSHConnection,
        openTimeout: TimeInterval,
        timeout: TimeInterval,
        attempt: CommandAttempt
    ) async throws -> SSHExecResult {
        guard let channel = connection.channel, channel.isActive else {
            throw SSHCoreError.connectionLost
        }
        let slot = ChildChannelSlot()
        let started = channel.eventLoop.makePromise(of: Void.self)
        let finished = channel.eventLoop.makePromise(of: SSHExecResult.self)
        openCommandChannel(on: channel, slot: slot, started: started, finished: finished) {
            ExecCollectingHandler(
                command: command,
                requestAgentForwarding: connection.requestsAgentForwarding,
                attempt: attempt,
                started: started
            ) { result in
                finished.completeWith(result)
            }
        }

        try await withTimeout(seconds: openTimeout, onAbandon: { slot.abandon() }) {
            try await started.futureResult.get()
        }
        return try await withTimeout(seconds: timeout, onAbandon: { slot.abandon() }) {
            try await finished.futureResult.get()
        }
    }

    /// Both promises are always completed: here when no channel opens, by the
    /// handler otherwise.
    private nonisolated func openCommandChannel(
        on channel: Channel,
        slot: ChildChannelSlot,
        started: EventLoopPromise<Void>,
        finished: EventLoopPromise<SSHExecResult>,
        makeHandler: @escaping @Sendable () -> ExecCollectingHandler
    ) {
        channel.pipeline.handler(type: NIOSSHHandler.self).flatMap { sshHandler in
            let promise = channel.eventLoop.makePromise(of: Channel.self)

            sshHandler.createChannel(promise, channelType: .session) { childChannel, channelType in
                guard case .session = channelType else {
                    return childChannel.eventLoop.makeFailedFuture(SSHCoreError.invalidChannel)
                }
                guard slot.adopt(childChannel) else {
                    return childChannel.eventLoop.makeFailedFuture(CancellationError())
                }

                return childChannel.pipeline.addHandler(makeHandler())
            }

            return promise.futureResult
        }.whenFailure { error in
            started.fail(error)
            finished.fail(error)
        }
    }

    private func retainConnection(_ connection: SSHConnection) {
        connectionLeases[connection.connectionID, default: ConnectionLease(connection: connection, count: 0)].count += 1
    }

    /// Returns a connection for `key` with a lease already held for the caller:
    /// the tracked one if it is reusable, else the result of the single
    /// in-flight connect for the route, which this call joins or starts. A
    /// connection is tracked only once established, so no caller sees or evicts
    /// a half-open entry and a failed connect never touches another caller's
    /// connection. A cancelled caller leaves at once; the connect is abandoned
    /// only when no caller is left waiting, and its late result is closed.
    func pooledConnection(
        for key: ConnectionKey,
        keepAliveInterval: TimeInterval?,
        loginBanner: LoginBannerCallback?,
        establish: @escaping EstablishConnection
    ) async throws -> SSHConnection {
        if let existing = await reusableConnection(for: key, keepAliveInterval: keepAliveInterval) {
            retainConnection(existing)
            return existing
        }
        try Task.checkCancellation()
        let waiterID = UUID()
        let connection: SSHConnection = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let waiter = ConnectWaiter(continuation: continuation, loginBanner: loginBanner)
                joinConnect(for: key, waiterID: waiterID, waiter: waiter, establish: establish)
            }
        } onCancel: {
            Task { await self.leaveConnect(for: key, waiterID: waiterID) }
        }
        // The caller that started the connect can have asked for another interval.
        connection.shortenKeepAlive(to: keepAliveInterval)
        return connection
    }

    private func joinConnect(
        for key: ConnectionKey,
        waiterID: UUID,
        waiter: ConnectWaiter,
        establish: @escaping EstablishConnection
    ) {
        // A connect for this route may have finished while the caller was
        // suspended in reusableConnection.
        if let current = connections[key], current.isActive {
            retainConnection(current)
            waiter.continuation.resume(returning: current)
            return
        }
        if let flight = connectFlights[key] {
            connectFlights[key]?.waiters[waiterID] = waiter
            flight.banners.add(waiter.loginBanner, for: waiterID)
            return
        }
        startFlight(for: key, waiters: [waiterID: waiter], establish: establish)
    }

    /// Takes the place of a connect that is already in progress for the route; the
    /// result of that one is then closed by finishConnect.
    private func startFlight(
        for key: ConnectionKey,
        waiters: [UUID: ConnectWaiter],
        establish: @escaping EstablishConnection
    ) {
        let flightID = UUID()
        let banners = LoginBannerRelay()
        for (waiterID, waiter) in waiters {
            banners.add(waiter.loginBanner, for: waiterID)
        }
        var flight = ConnectFlight(id: flightID, establish: establish, banners: banners, waiters: waiters)
        flight.task = Task {
            let result: Result<SSHConnection, Error>
            do {
                result = .success(try await establish { banners.deliver($0) })
            } catch {
                result = .failure(error)
            }
            await self.finishConnect(for: key, flightID: flightID, result: result)
        }
        connectFlights[key] = flight
    }

    private func finishConnect(for key: ConnectionKey, flightID: UUID, result: Result<SSHConnection, Error>) async {
        guard let flight = connectFlights[key], flight.id == flightID else {
            // Abandoned by every caller, dropped with all connections (network
            // disabled, shutdown) or started over. Nobody owns the result.
            if case .success(let connection) = result {
                await connection.close()
            }
            return
        }
        connectFlights.removeValue(forKey: key)
        flight.banners.removeAll()
        switch result {
        case .success(let connection):
            connections[key] = connection
            for waiter in flight.waiters.values {
                retainConnection(connection)
                waiter.continuation.resume(returning: connection)
            }
        case .failure(let error):
            for waiter in flight.waiters.values {
                waiter.continuation.resume(throwing: error)
            }
        }
    }

    private func leaveConnect(for key: ConnectionKey, waiterID: UUID) {
        guard var flight = connectFlights[key],
              let waiter = flight.waiters.removeValue(forKey: waiterID)
        else { return }
        flight.banners.remove(waiterID)
        waiter.continuation.resume(throwing: CancellationError())
        guard flight.waiters.isEmpty else {
            connectFlights[key] = flight
            return
        }
        // Abandoned: forget it, so a retry runs its own handshake with its own
        // credentials (a joiner would inherit the cancelled caller's auth, and
        // a stalled proxy hop would block every retry). NIO's TCP connect ignores
        // cancellation, so the old handshake may still overlap the retry until
        // it ends; its late result is then closed by finishConnect.
        flight.task?.cancel()
        connectFlights.removeValue(forKey: key)
    }

    /// Forgets every tracked and leased connection, fails in-flight connects,
    /// and returns the connections for the caller to close.
    private func dropAllConnections() -> [SSHConnection] {
        let all = openConnections
        connections.removeAll()
        connectionLeases.removeAll()
        forwardLeases.removeAll()
        holders.removeAll()
        let flights = connectFlights.values
        connectFlights.removeAll()
        for flight in flights {
            flight.task?.cancel()
            flight.banners.removeAll()
            for waiter in flight.waiters.values {
                waiter.continuation.resume(throwing: SSHCoreError.connectionsDisabled)
            }
        }
        return all
    }

    /// The tracked connections and those that only their sessions still hold.
    private var openConnections: [SSHConnection] {
        var all: [UUID: SSHConnection] = [:]
        for connection in connections.values {
            all[connection.connectionID] = connection
        }
        for lease in connectionLeases.values {
            all[lease.connection.connectionID] = lease.connection
        }
        return Array(all.values)
    }

    /// All at once, so that one that is slow to close does not keep the others open.
    private func closeAll(_ connections: [SSHConnection]) async {
        await withTaskGroup(of: Void.self) { group in
            for connection in connections {
                group.addTask { await connection.close() }
            }
        }
    }

    /// Records a session's claim on the lease the pool already took for it.
    func beginHolder(on connection: SSHConnection, key: ConnectionKey) -> UUID {
        let holder = UUID()
        holders[holder] = (key, connection.connectionID)
        return holder
    }

    func releaseHolder(_ holder: UUID) async {
        guard let lease = holders.removeValue(forKey: holder) else { return }
        await releaseConnection(lease.key, connectionID: lease.connectionID)
    }

    /// A session whose channel closes without an explicit close (remote exit,
    /// EOF, channel error, parent closing) must still give its lease back. The
    /// holder is one-shot, so this and close()/disconnect release once in total.
    nonisolated func releaseHolder(_ holder: UUID, whenClosed closeFuture: EventLoopFuture<Void>) {
        closeFuture.whenComplete { _ in
            Task { await self.releaseHolder(holder) }
        }
    }

    func registerShell(_ shell: SSHShellSession, on connection: SSHConnection, key: ConnectionKey) {
        let holder = beginHolder(on: connection, key: key)
        shell.leaseHolder = holder
        shell.onClose = { await self.releaseHolder(holder) }
        let probe = livenessProbe
        shell.livenessCheck = { [weak connection] in
            guard let connection, let channel = connection.channel, channel.isActive else { return false }
            return await probe(connection, channel)
        }
        releaseHolder(holder, whenClosed: shell.closeFuture)
    }

    func isTracked(_ connection: SSHConnection, for key: ConnectionKey) -> Bool {
        connections[key]?.connectionID == connection.connectionID
    }

    func leaseCount(for connection: SSHConnection) -> Int {
        connectionLeases[connection.connectionID]?.count ?? 0
    }

    func connectWaiterCount(for key: ConnectionKey) -> Int {
        connectFlights[key]?.waiters.count ?? 0
    }

    private func reusableConnection(
        for key: ConnectionKey,
        keepAliveInterval: TimeInterval?
    ) async -> SSHConnection? {
        guard let existing = connections[key] else {
            return nil
        }

        guard existing.isActive else {
            connections.removeValue(forKey: key)
            return nil
        }

        let staleThreshold: TimeInterval
        if let interval = keepAliveInterval {
            staleThreshold = max(interval * 2.5, 10.0) // Allow 2 missed keep-alives + ping latency
        } else {
            staleThreshold = 60
        }

        if Date().timeIntervalSince(existing.lastActivity) > staleThreshold {
            if leaseCount(for: existing) > 0 {
                // Leased by an active shell/SFTP/forward. Channel traffic does
                // not bump lastActivity, so age alone is a false staleness
                // signal here — closing would kill the connection underneath
                // its lease holders. Treat reuse as activity instead.
                existing.lastActivity = Date()
                existing.shortenKeepAlive(to: keepAliveInterval)
                return existing
            }
            connections.removeValue(forKey: key)
            await existing.close()
            return nil
        }

        existing.lastActivity = Date()
        existing.shortenKeepAlive(to: keepAliveInterval)
        return existing
    }

    /// Releases one lease on the connection it was taken on. The last lease
    /// closes that connection, and untracks it only if it is still the one
    /// tracked for `key`, so a replacement is never touched.
    func releaseConnection(_ key: ConnectionKey, connectionID: UUID) async {
        guard var lease = connectionLeases[connectionID] else {
            // Invalidated or dropped already; that closed the connection.
            log.info("Release of an already invalidated connection for key: \(key.route)")
            return
        }
        lease.count -= 1
        if lease.count > 0 {
            connectionLeases[connectionID] = lease
            return
        }
        connectionLeases.removeValue(forKey: connectionID)
        if connections[key]?.connectionID == connectionID {
            connections.removeValue(forKey: key)
        }
        await lease.connection.close()
    }

    /// Drops every lease on one connection and closes it, leaving any
    /// replacement connection for the same route (and its holders) alone.
    func invalidateConnection(for key: ConnectionKey, connectionID: UUID) async {
        var connection = connectionLeases.removeValue(forKey: connectionID)?.connection
        forwardLeases.removeAll { $0.connectionID == connectionID }
        holders = holders.filter { $0.value.connectionID != connectionID }
        if let tracked = connections[key], tracked.connectionID == connectionID {
            connections.removeValue(forKey: key)
            connection = tracked
        }
        await connection?.close()
    }

    /// #56: whether a failed operation on `connection` should drop it before
    /// the retry. A child open's timeout on a transport that is still up and
    /// still leased by other sessions says nothing certain about the
    /// transport, so it is probed first: it stays
    /// only when the keepalive is answered, and the retry reuses it. An
    /// unanswered probe closes it (its other holders see a normal disconnect)
    /// and the retry reconnects. Any other retryable failure, a dead channel,
    /// or no other holder still reconnects. Call after the caller's own lease
    /// is released. A caller cancelled during the probe throws without
    /// dropping the transport.
    private func shouldInvalidateAfterOpenFailure(_ error: Error, on connection: SSHConnection) async throws -> Bool {
        // The channel is read here, on the actor, before awaiting.
        guard case SSHCoreError.timeout = error, let channel = connection.channel, channel.isActive,
              leaseCount(for: connection) > 0 else {
            return true
        }
        let alive = await livenessProbe(connection, channel)
        try Task.checkCancellation()
        if alive {
            log.info("SSH: operation timed out on a shared connection to \(connection.host.hostname) that answered a probe; keeping it for its other holders")
            return false
        }
        // Whatever made it false (the stalled-loop backstop included), close now
        // so the invalidate below never waits on a black-holed transport.
        // Keepalive state stays loop-owned.
        connection.closeRoute()
        log.info("SSH: operation timed out on a shared connection to \(connection.host.hostname) that did not answer a probe; reconnecting")
        return true
    }

    private func shouldRetryAfterReconnect(_ error: Error) -> Bool {
        if let sshError = error as? SSHCoreError {
            switch sshError {
            case .connectionLost, .invalidChannel, .timeout:
                return true
            default:
                break
            }
        }

        if let channelError = error as? ChannelError {
            switch channelError {
            case .eof, .ioOnClosedChannel, .outputClosed, .inputClosed:
                return true
            default:
                break
            }
        }

        if let nioError = error as? NIOSSHError, nioError.type == .tcpShutdown {
            return true
        }

        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            switch Int32(nsError.code) {
            case ECONNRESET, ENOTCONN, ETIMEDOUT, ENETDOWN, ENETUNREACH, EHOSTUNREACH, ECONNABORTED:
                return true
            default:
                break
            }
        }

        return false
    }

    func reconnectDelay(forAttempt attempt: Int, randomFraction: Double) -> TimeInterval {
        reconnectBackoff.delay(forAttempt: attempt, randomFraction: randomFraction)
    }

    func sleepBeforeReconnectRetry(attempt: Int) async throws {
        let delay = reconnectDelay(forAttempt: attempt, randomFraction: reconnectRandomFraction())
        guard delay > 0 else { return }
        try await reconnectSleep(delay)
    }

    /// Runs `operation` until it ends, `seconds` pass or the calling task is
    /// cancelled, whichever comes first. When the timeout or the cancel wins,
    /// `onAbandon` runs once and a value the operation still produces later
    /// goes to `discardLate`, so nothing a late open made outlives the call.
    /// `pausedWhile` says when the time does not count.
    private func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        pausedWhile: (@Sendable () -> Bool)? = nil,
        onAbandon: (@Sendable () -> Void)? = nil,
        discardLate: (@Sendable (T) async -> Void)? = nil,
        operation: @Sendable @escaping () async throws -> T
    ) async throws -> T {
        let state = TimeoutRaceState<T>(onAbandon: onAbandon, discardLate: discardLate)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard state.install(continuation) else { return }
                let operationTask = Task {
                    do {
                        state.succeed(try await operation())
                    } catch {
                        state.fail(error)
                    }
                }
                state.storeOperationTask(operationTask)

                let timeoutTask = Task {
                    var remaining = max(seconds, 0)
                    do {
                        while remaining > 0 {
                            let step = pausedWhile == nil ? remaining : min(remaining, 1)
                            try await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
                            if pausedWhile?() != true { remaining -= step }
                        }
                        state.abandon(SSHCoreError.timeout)
                    } catch {}
                }
                state.storeTimeoutTask(timeoutTask)
            }
        } onCancel: {
            state.abandon(CancellationError())
        }
    }
}

// MARK: - Private Types

/// One open's race between its operation, its timeout and its caller's
/// cancel. The first to finish decides; a success that loses is handed to
/// `discardLate` instead of being dropped with whatever it holds open.
private final class TimeoutRaceState<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    /// Set once decided; kept only until a continuation installed later takes it.
    private var decided: Result<T, Error>?
    private var isDecided = false
    private var operationTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private let onAbandon: (@Sendable () -> Void)?
    private let discardLate: (@Sendable (T) async -> Void)?

    init(onAbandon: (@Sendable () -> Void)?, discardLate: (@Sendable (T) async -> Void)?) {
        self.onAbandon = onAbandon
        self.discardLate = discardLate
    }

    /// Returns false, having resumed `continuation`, when the race was
    /// already decided (the caller was cancelled before it started).
    func install(_ continuation: CheckedContinuation<T, Error>) -> Bool {
        lock.lock()
        guard isDecided else {
            self.continuation = continuation
            lock.unlock()
            return true
        }
        let result = decided
        decided = nil
        lock.unlock()
        continuation.resume(with: result ?? .failure(CancellationError()))
        return false
    }

    func storeOperationTask(_ task: Task<Void, Never>) {
        lock.lock()
        if isDecided {
            lock.unlock()
            task.cancel()
            return
        }
        operationTask = task
        lock.unlock()
    }

    func storeTimeoutTask(_ task: Task<Void, Never>) {
        lock.lock()
        if isDecided {
            lock.unlock()
            task.cancel()
            return
        }
        timeoutTask = task
        lock.unlock()
    }

    func succeed(_ value: T) {
        guard decide(.success(value), cancelOperation: false) else {
            if let discardLate {
                Task { await discardLate(value) }
            }
            return
        }
    }

    func fail(_ error: Error) {
        decide(.failure(error), cancelOperation: false)
    }

    /// The timeout or the caller's cancel won: stop the operation and run
    /// `onAbandon` so a child channel it opened or opens later is closed.
    func abandon(_ error: Error) {
        guard decide(.failure(error), cancelOperation: true) else { return }
        onAbandon?()
    }

    @discardableResult
    private func decide(_ result: Result<T, Error>, cancelOperation: Bool) -> Bool {
        lock.lock()
        guard !isDecided else {
            lock.unlock()
            return false
        }
        isDecided = true
        let continuation = self.continuation
        self.continuation = nil
        if continuation == nil {
            decided = result
        }
        let operationTask = self.operationTask
        let timeoutTask = self.timeoutTask
        self.operationTask = nil
        self.timeoutTask = nil
        lock.unlock()

        if cancelOperation {
            operationTask?.cancel()
        }
        timeoutTask?.cancel()
        continuation?.resume(with: result)
        return true
    }
}

/// The wait for the answer to a forwarding request. Answer, time limit and cancellation can all end it; the
/// first one counts.
private final class ForwardAnswerWait: @unchecked Sendable {
    let promise: EventLoopPromise<Int?>
    private let lock = NSLock()
    private var isOver = false

    init(_ promise: EventLoopPromise<Int?>) {
        self.promise = promise
    }

    /// False when the wait was over already.
    func finish(_ result: Result<Int?, Error>) -> Bool {
        let isFirst = lock.withLock {
            defer { isOver = true }
            return !isOver
        }
        if isFirst { promise.completeWith(result) }
        return isFirst
    }
}

/// One awaited liveness probe's result, delivered to its continuation once
/// whichever of answer, failure, deadline or cancel comes first.
private final class LivenessOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var result: Bool?
    private var startedAt: ContinuousClock.Instant?

    /// Called first thing in the loop closure: from here the NIO deadline
    /// owns the result and the backstop only covers a loop that stalls.
    func markStarted() {
        lock.withLock { if startedAt == nil { startedAt = .now } }
    }

    /// The Swift-side backstop's check at `now`. Not started yet: the loop
    /// never ran the probe, so false. Started: false only once `afterStart`
    /// has passed since the start; before that it returns the instant to
    /// check again. Nil once the outcome is decided.
    func expireIfStalled(now: ContinuousClock.Instant, afterStart: Duration) -> ContinuousClock.Instant? {
        let (next, continuation) = lock.withLock { () -> (ContinuousClock.Instant?, CheckedContinuation<Bool, Never>?) in
            guard result == nil else { return (nil, nil) }
            if let startedAt, now < startedAt + afterStart { return (startedAt + afterStart, nil) }
            result = false
            defer { self.continuation = nil }
            return (nil, self.continuation)
        }
        continuation?.resume(returning: false)
        return next
    }

    func install(_ continuation: CheckedContinuation<Bool, Never>) {
        let decided = lock.withLock { () -> Bool? in
            if let result { return result }
            self.continuation = continuation
            return nil
        }
        if let decided { continuation.resume(returning: decided) }
    }

    func resolve(_ alive: Bool) {
        let continuation = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            guard result == nil else { return nil }
            result = alive
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(returning: alive)
    }
}

/// The child channel of one in-flight open. Once the open is abandoned
/// (timeout or caller cancel) its channel is closed, whether it was created
/// before or after, so a late open never stays up on the shared connection.
final class ChildChannelSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var channel: Channel?
    private var abandoned = false

    /// Records the channel the open created. Returns false, having closed
    /// it, when the open was already abandoned.
    func adopt(_ channel: Channel) -> Bool {
        let kept = lock.withLock { () -> Bool in
            guard !abandoned else { return false }
            self.channel = channel
            return true
        }
        if !kept {
            channel.close(mode: .all, promise: nil)
        }
        return kept
    }

    func abandon() {
        let channel = lock.withLock { () -> Channel? in
            abandoned = true
            defer { self.channel = nil }
            return self.channel
        }
        channel?.close(mode: .all, promise: nil)
    }
}

struct RouteHop: Hashable {
    let hostname: String
    let port: Int
    let username: String
    let forwardAgent: Bool
    /// A connection that was made without the DNS check does not serve a caller who asks for it.
    let sshfpCheck: Bool

    init(host: SSHHost, forwardAgent: Bool) {
        self.hostname = host.hostname
        self.port = host.port
        self.username = host.username
        self.forwardAgent = forwardAgent
        self.sshfpCheck = host.sshfpCheck
    }
}

/// Which agent a pooled connection forwards (#55 review). Callers share a
/// connection only when they would forward the same provider instance, so a
/// shell, exec or SFTP session never forwards an agent its own caller did not
/// supply. Class (actor) providers compare by instance; the pooled connection
/// keeps its provider alive, so the identifier is not reused while the entry
/// exists. Value-type providers have no identity and are never shared.
enum AgentProviderIdentity: Hashable {
    case object(ObjectIdentifier)
    case unshared(UUID)

    init?(_ provider: AgentIdentityProvider?, forwarding: Bool) {
        guard forwarding, let provider else { return nil }
        if type(of: provider) is AnyObject.Type {
            self = .object(ObjectIdentifier(provider as AnyObject))
        } else {
            self = .unshared(UUID())
        }
    }
}

/// Which login a pooled connection was made with, so that a caller with other
/// credentials gets a connection, and an answer, of its own. A keyed hash with
/// a key that exists only in this process: the secret is not in it and cannot
/// be guessed from it.
struct CredentialIdentity: Hashable {
    private static let launchKey = SymmetricKey(size: .bits256)

    private let digest: Data

    init(_ authentication: SSHAuthentication) {
        var code = HMAC<SHA256>(key: Self.launchKey)
        // Length and presence go first, so that no two logins give the same input.
        func add(_ data: Data?) {
            guard let data else {
                code.update(data: Data([0]))
                return
            }
            code.update(data: Data([1]))
            code.update(data: withUnsafeBytes(of: UInt64(data.count).bigEndian) { Data($0) })
            code.update(data: data)
        }
        func addKeys(_ keys: [SSHKeyMaterial]) {
            for key in keys {
                add(key.privateKey.map { Data(String(openSSHPublicKey: $0.publicKey).utf8) })
                add(key.certifiedKey.map { Data(String(openSSHPublicKey: NIOSSHPublicKey($0)).utf8) })
                // The key that is used is the parsed one; the file counts only without it.
                add(key.privateKey == nil ? key.keyData : nil)
                add(key.privateKey == nil ? key.passphrase.map { Data($0.utf8) } : nil)
            }
        }
        switch authentication {
        case .none:
            code.update(data: Data("none".utf8))
        case .password(let password):
            code.update(data: Data("password".utf8))
            add(Data(password.utf8))
        case .keys(let keys):
            code.update(data: Data("keys".utf8))
            addKeys(keys)
        case .keysThenPassword(let keys, let password):
            code.update(data: Data("both".utf8))
            add(Data(password.utf8))
            addKeys(keys)
        }
        digest = Data(code.finalize())
    }
}

struct ConnectionKey: Hashable {
    let route: [RouteHop]
    /// One per entry of `route`. Kept apart from it, because the route is logged.
    let credentials: [CredentialIdentity]
    /// nil when no hop forwards (the provider is then never used) or there is no provider.
    let agent: AgentProviderIdentity?

    init(
        host: SSHHost,
        auth: SSHAuthentication,
        proxyHops: [SSHProxyHop],
        forwardAgent: Bool,
        agentProvider: AgentIdentityProvider?
    ) {
        var hops = proxyHops.map { RouteHop(host: $0.host, forwardAgent: $0.forwardAgent) }
        hops.append(RouteHop(host: host, forwardAgent: forwardAgent))
        self.route = hops
        self.credentials = (proxyHops.map(\.authentication) + [auth]).map(CredentialIdentity.init)
        self.agent = AgentProviderIdentity(agentProvider, forwarding: hops.contains { $0.forwardAgent })
    }

    /// Whether the route ends at this server or goes through it.
    func leads(to hostname: String, port: Int) -> Bool {
        route.contains { $0.port == port && $0.hostname.caseInsensitiveCompare(hostname) == .orderedSame }
    }
}

// Managed exclusively by SSHClient actor; NIO EventLoop guarantees single-threaded callback access
final class SSHConnection: @unchecked Sendable {
    let connectionID = UUID()
    let host: SSHHost
    let group: EventLoopGroup
    private let channelLock = NSLock()
    private var lockedChannel: Channel?
    private var routeIsDead = false
    /// Locked: close() clears it off the SSHClient actor while the actor reads it.
    var channel: Channel? {
        get { channelLock.withLock { lockedChannel } }
        set { channelLock.withLock { lockedChannel = newValue } }
    }
    /// SSH server banner received during authentication (if any)
    var bannerMessage: String?
    private let activityLock = NSLock()
    private var lockedLastActivity = Date()
    /// Timestamp of last known activity on this connection. Locked: the event
    /// loop sets it for an answered keepalive, the SSHClient actor for a reuse.
    var lastActivity: Date {
        get { activityLock.withLock { lockedLastActivity } }
        set { activityLock.withLock { lockedLastActivity = newValue } }
    }
    lazy var forwardManager: SSHForwardManager = SSHForwardManager(connection: self)
    private weak var parent: SSHConnection?  // Use weak to prevent retain cycle
    private var remoteForwardTargets: [RemoteForwardKey: RemoteForwardTarget] = [:]
    /// The connections that the server opened for the remote forwards.
    let remoteConnections = OpenConnectionCount()
    private let agentProvider: AgentIdentityProvider?
    private let forwardAgent: Bool
    /// Whether session channels on this connection send auth-agent-req@openssh.com
    /// (#55): only with forwarding on and a provider to answer the agent channels.
    var requestsAgentForwarding: Bool { forwardAgent && agentProvider != nil }
    /// Nil when no keepalives are sent. Event loop only.
    private var keepAlive: KeepAliveSchedule?
    /// Reads seen on this connection's own channel. Event loop only.
    var inboundReads: UInt64 = 0
    /// Agent channels that the server holds open. Event loop only.
    private var openAgentChannels = 0
    /// Each one may hold several requests in memory, and a server needs only a few at a time.
    static let maximumAgentChannels = 16

    init(
        host: SSHHost,
        group: EventLoopGroup,
        parent: SSHConnection? = nil,
        forwardAgent: Bool = false,
        agentProvider: AgentIdentityProvider? = nil
    ) {
        self.host = host
        self.group = group
        self.parent = parent
        self.forwardAgent = forwardAgent
        self.agentProvider = agentProvider
    }

    deinit {
        keepAlive?.task?.cancel()
        if channel?.isActive == true {
            log.warning("SSHConnection deallocated with active channel to \(self.host.hostname):\(self.host.port) — possible leak")
        }
    }

    var isActive: Bool {
        channelLock.withLock { !routeIsDead && lockedChannel?.isActive ?? false }
    }

    /// Ends a connection whose path no longer answers. Behind a jump host this
    /// connection's own channel closes only when that host replies, which a dead
    /// path never delivers, so the socket that carries the whole route closes
    /// too. Everything above it then ends at once, and until that has happened
    /// the pool no longer hands this connection out.
    func closeRoute() {
        let channel = channelLock.withLock { () -> Channel? in
            routeIsDead = true
            return lockedChannel
        }
        channel?.close(mode: .all, promise: nil)
        parent?.closeRoute()
    }

    func close() async {
        stopKeepAlive()
        await forwardManager.stopAll()
        guard let parent else {
            try? await channel?.close(mode: .all).get()
            channel = nil
            return
        }
        // Behind a jump host the close completes only when that host answers it.
        // Closing the jump connection ends both, so it does not wait for that.
        channel?.close(mode: .all, promise: nil)
        channel = nil
        await parent.close()
    }

    /// Replaces the schedule there is; nil ends it. Like every change of the
    /// schedule it takes effect on the event loop, in the order of the calls.
    func applyKeepAlive(interval: TimeInterval?, minimumInterval: TimeInterval = 1) {
        guard let interval else {
            stopKeepAlive()
            return
        }
        guard let channel else { return }
        channel.eventLoop.execute { self.startKeepAlive(interval: max(minimumInterval, interval), on: channel) }
    }

    /// For a connection that others use already. The shortest interval that any of
    /// them asked for stays, so a caller without one does not end the keep-alive.
    func shortenKeepAlive(to interval: TimeInterval?) {
        guard let interval, let channel else { return }
        let shorter = max(1, interval)
        channel.eventLoop.execute {
            guard shorter < self.keepAlive?.interval ?? .infinity else { return }
            self.startKeepAlive(interval: shorter, on: channel)
        }
    }

    /// Runs on the connection's event loop. The new schedule counts its own
    /// misses, so a deadline that the old one left behind has no effect on it.
    private func startKeepAlive(interval: TimeInterval, on channel: Channel) {
        keepAlive?.task?.cancel()
        keepAlive = nil
        guard channel.isActive else { return }
        let schedule = KeepAliveSchedule(interval: interval)
        keepAlive = schedule
        let delay = TimeAmount.nanoseconds(Int64(interval * 1_000_000_000))
        schedule.task = channel.eventLoop.scheduleRepeatedTask(initialDelay: delay, delay: delay) { [weak self, weak schedule] task in
            guard let self, let schedule, channel.isActive else {
                task.cancel()
                return
            }

            let probe = KeepAliveProbe(inboundReads: self.inboundReads)

            // A black-holed path (NAT timeout, dead Wi-Fi) never fails the
            // keepalive promise — it just stays pending. The deadline is what
            // turns silence into a counted miss, like OpenSSH ServerAlive.
            // Any data since the probe counts as an answer: behind a slow
            // upload the reply itself can take longer than the deadline.
            let responseDeadline = TimeAmount.nanoseconds(Int64(min(interval, 10) * 1_000_000_000))
            channel.eventLoop.scheduleTask(in: responseDeadline) { [weak self] in
                guard let self, !probe.isDecided, self.keepAlive === schedule else { return }
                probe.isDecided = true
                guard self.inboundReads == probe.inboundReads else {
                    self.recordProofOfLife()
                    return
                }
                self.registerKeepAliveMiss(detail: "no response within \(Int(min(interval, 10)))s", in: schedule)
            }

            channel.pipeline.handler(type: NIOSSHHandler.self).whenSuccess { handler in
                handler.sendKeepAlive().whenComplete { result in
                    switch result {
                    case .success:
                        // Proof of life even when it comes after the deadline.
                        probe.isDecided = true
                        self.recordProofOfLife()
                    case .failure(let error):
                        guard !probe.isDecided, self.keepAlive === schedule else { return }
                        probe.isDecided = true
                        self.registerKeepAliveMiss(detail: "\(error)", in: schedule)
                    }
                }
            }
        }
    }

    /// Fires one immediate keepalive probe with a short deadline. A connection
    /// whose underlying path just changed (Wi-Fi → cellular) cannot migrate a
    /// BSD socket, so silence after the probe means the path is dead — close the channel
    /// now so session-level reconnect/tmux-resume runs instead of waiting for
    /// the OS TCP timeout.
    func probeLiveness(deadline seconds: TimeInterval = 5) {
        guard let channel else { return }
        probeLiveness(on: channel, deadline: seconds, outcome: nil)
    }

    /// The same probe on `channel` (read by the caller on the SSHClient
    /// actor), awaited: true when the keepalive is answered or other data
    /// arrives within `seconds`; false on failure, timeout, no live channel
    /// or the caller's cancel.
    /// Failure and timeout still close the channel. A Swift-side backstop
    /// resolves false when the loop has not started the probe `seconds + 1`
    /// after the call (loop shut down or dropped the closure), or when a
    /// started probe is still undecided `2 * seconds` (at least
    /// `seconds + 2`) after it started (loop stalled). Dispatch delay never
    /// shortens the probe's own `seconds` window.
    func checkLiveness(on channel: Channel, deadline seconds: TimeInterval = 5) async -> Bool {
        let outcome = LivenessOutcome()
        let budget = max(seconds, 0)
        let afterStart = Duration.seconds(budget + max(budget, 2))
        let backstop = Task {
            let clock = ContinuousClock()
            var wake: ContinuousClock.Instant? = clock.now + .seconds(budget + 1)
            do {
                while let next = wake {
                    try await clock.sleep(until: next, tolerance: nil)
                    wake = outcome.expireIfStalled(now: clock.now, afterStart: afterStart)
                }
            } catch {}
        }
        defer { backstop.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                outcome.install(continuation)
                probeLiveness(on: channel, deadline: seconds, outcome: outcome)
            }
        } onCancel: {
            outcome.resolve(false)
        }
    }

    /// `outcome` is resolved once whichever way the probe ends. Each probe
    /// decides for itself, whatever other probes run at the same time.
    private func probeLiveness(on channel: Channel, deadline seconds: TimeInterval, outcome: LivenessOutcome?) {
        guard channel.isActive else {
            outcome?.resolve(false)
            return
        }
        channel.eventLoop.execute { [weak self] in
            outcome?.markStarted()
            guard let self else {
                outcome?.resolve(false)
                return
            }
            let probe = KeepAliveProbe(inboundReads: self.inboundReads)
            // Data that reached the socket before the path died is read in the
            // first moments of the probe, so it does not count as an answer.
            channel.eventLoop.scheduleTask(in: .nanoseconds(Int64(seconds * 100_000_000))) { [weak self] in
                guard let self else { return }
                probe.inboundReads = self.inboundReads
            }

            let deadline = channel.eventLoop.scheduleTask(in: .nanoseconds(Int64(seconds * 1_000_000_000))) { [weak self] in
                guard !probe.isDecided else { return }
                probe.isDecided = true
                guard let self else {
                    outcome?.resolve(false)
                    return
                }
                guard self.inboundReads == probe.inboundReads else {
                    self.recordProofOfLife()
                    outcome?.resolve(true)
                    return
                }
                self.closeRoute()
                outcome?.resolve(false)
                log.error("SSH: Liveness probe to \(self.host.hostname) timed out after \(Int(seconds))s; closing connection.")
            }
            // Event loop shutting down: the deadline will never run.
            deadline.futureResult.whenFailure { _ in outcome?.resolve(false) }

            channel.pipeline.handler(type: NIOSSHHandler.self).whenSuccess { handler in
                handler.sendKeepAlive().whenComplete { result in
                    switch result {
                    case .success:
                        probe.isDecided = true
                        self.recordProofOfLife()
                        outcome?.resolve(true)
                    case .failure(let error):
                        guard !probe.isDecided else { return }
                        probe.isDecided = true
                        self.closeRoute()
                        outcome?.resolve(false)
                        log.error("SSH: Liveness probe to \(self.host.hostname) failed: \(error); closing connection.")
                    }
                }
            }
        }
    }

    /// Runs on the connection's event loop, like every probe callback.
    private func recordProofOfLife() {
        keepAlive?.missCount = 0
        lastActivity = Date()
    }

    /// Runs on the connection's event loop (both call sites are loop-scheduled).
    private func registerKeepAliveMiss(detail: String, in schedule: KeepAliveSchedule) {
        schedule.missCount += 1
        log.warning("SSH: Keep-alive missed (\(schedule.missCount)/3) for \(self.host.hostname): \(detail)")
        if schedule.missCount >= 3 {
            log.error("SSH: Connection to \(self.host.hostname) declared dead after 3 missed keep-alives.")
            schedule.task?.cancel()
            closeRoute()
        }
    }

    private func stopKeepAlive() {
        channel?.eventLoop.execute {
            self.keepAlive?.task?.cancel()
            self.keepAlive = nil
        }
    }

    func openDirectTCPIPChannel(
        targetHost: String,
        targetPort: Int,
        originatorAddress: SocketAddress?,
        childChannelInitializer: (@Sendable (Channel, SSHChannelType) -> EventLoopFuture<Void>)? = nil
    ) -> EventLoopFuture<Channel> {
        guard let channel else {
            return group.next().makeFailedFuture(SSHCoreError.connectionLost)
        }
        // SSHChannelType traps on a number that does not fit into 16 bits.
        guard SSHInvalidPortError.accepts(targetPort) else {
            return channel.eventLoop.makeFailedFuture(SSHInvalidPortError(port: targetPort))
        }

        return channel.pipeline.handler(type: NIOSSHHandler.self).flatMap { sshHandler in
            let promise = channel.eventLoop.makePromise(of: Channel.self)
            guard let originator = originatorAddress
                ?? channel.localAddress
                ?? (try? SocketAddress(ipAddress: "127.0.0.1", port: 0)) else {
                promise.fail(SSHCoreError.connectionLost)
                return promise.futureResult
            }
            let directTCPIP = SSHChannelType.DirectTCPIP(
                targetHost: targetHost,
                targetPort: targetPort,
                originatorAddress: originator
            )
            sshHandler.createChannel(promise, channelType: .directTCPIP(directTCPIP)) { childChannel, channelType in
                guard case .directTCPIP = channelType else {
                    return channel.eventLoop.makeFailedFuture(SSHCoreError.invalidChannel)
                }
                if let childChannelInitializer {
                    return childChannelInitializer(childChannel, channelType)
                }
                return childChannel.eventLoop.makeSucceededFuture(())
            }
            return promise.futureResult
        }
    }

    /// Asks the server to listen, and returns the port that it chose itself. When the wait ends without an
    /// answer, a listener that the server still opens later belongs to nobody, so it is cancelled then.
    func sendTCPForwardRequest(host: String, port: Int, answerWithin seconds: TimeInterval) async throws -> Int? {
        guard let channel else { throw SSHCoreError.connectionLost }
        return try await answer(to: .listen(host: host, port: port), on: channel, within: seconds) { late in
            guard case .success(let boundPort) = late else { return }
            _ = Self.send(.cancel(host: host, port: boundPort ?? port), on: channel)
        }
    }

    func cancelTCPForwardRequest(host: String, port: Int, answerWithin seconds: TimeInterval) async throws {
        guard let channel else { throw SSHCoreError.connectionLost }
        _ = try await answer(to: .cancel(host: host, port: port), on: channel, within: seconds)
    }

    /// The answer holds the port that the server chose, if it had to choose one.
    private static func send(
        _ request: GlobalRequest.TCPForwardingRequest,
        on channel: Channel
    ) -> EventLoopFuture<Int?> {
        channel.pipeline.handler(type: NIOSSHHandler.self).flatMap { handler in
            let promise = channel.eventLoop.makePromise(of: GlobalRequest.TCPForwardingResponse?.self)
            handler.sendTCPForwardingRequest(request, promise: promise)
            return promise.futureResult.map { $0?.boundPort }
        }
    }

    /// Waits for the answer of the server, at most `seconds` or until the task is cancelled. Answers carry no
    /// name and only their order tells them apart, so a request that was given up stays in the queue of the
    /// connection, and other requests still get their own answers. `late` gets what comes after the wait.
    private func answer(
        to request: GlobalRequest.TCPForwardingRequest,
        on channel: Channel,
        within seconds: TimeInterval,
        late: @escaping @Sendable (Result<Int?, Error>) -> Void = { _ in }
    ) async throws -> Int? {
        let wait = ForwardAnswerWait(channel.eventLoop.makePromise())
        let timer = channel.eventLoop.scheduleTask(in: .milliseconds(Int64(max(seconds, 0) * 1_000))) {
            _ = wait.finish(.failure(SSHForwardError.noAnswer))
        }
        Self.send(request, on: channel).whenComplete { result in
            timer.cancel()
            if !wait.finish(result) { late(result) }
        }
        return try await withTaskCancellationHandler {
            try await wait.promise.futureResult.get()
        } onCancel: {
            _ = wait.finish(.failure(CancellationError()))
        }
    }

    func registerRemoteForward(
        listeningHost: String,
        listeningPort: Int,
        targetHost: String,
        targetPort: Int
    ) async throws -> RemoteForwardKey {
        guard let channel else { throw SSHCoreError.connectionLost }
        let key = RemoteForwardKey(host: listeningHost, port: listeningPort)
        let target = RemoteForwardTarget(host: targetHost, port: targetPort)
        return try await channel.eventLoop.submit {
            self.remoteForwardTargets[key] = target
            return key
        }.get()
    }

    func removeRemoteForward(_ key: RemoteForwardKey) async {
        guard let channel else { return }
        _ = try? await channel.eventLoop.submit {
            self.remoteForwardTargets.removeValue(forKey: key)
        }.get()
    }

    func inboundChildChannelInitializer(_ child: Channel, channelType: SSHChannelType) -> EventLoopFuture<Void> {
        switch channelType {
        case .forwardedTCPIP(let forwarded):
            let key = RemoteForwardKey(host: forwarded.listeningHost, port: forwarded.listeningPort)
            guard let target = remoteForwardTargets[key] else {
                return child.eventLoop.makeFailedFuture(SSHCoreError.invalidChannel)
            }
            remoteConnections.track(child)
            return ClientBootstrap(group: child.eventLoop)
                .connect(host: target.host, port: target.port)
                .flatMap { local in
                    let (sshSide, localSide) = GlueHandler.matchedPair()
                    return child.pipeline.addHandlers([SSHWrapperHandler(), sshSide]).flatMap {
                        local.pipeline.addHandler(localSide)
                    }
                }
        case .authAgent:
            guard requestsAgentForwarding, let agentProvider, openAgentChannels < Self.maximumAgentChannels else {
                return child.eventLoop.makeFailedFuture(SSHCoreError.invalidChannel)
            }
            do {
                try child.pipeline.syncOperations.addHandler(SSHWrapperHandler())
                try child.pipeline.syncOperations.addHandler(AgentServerHandler(provider: agentProvider))
                openAgentChannels += 1
                child.closeFuture.whenComplete { _ in self.openAgentChannels -= 1 }
                return child.eventLoop.makeSucceededFuture(())
            } catch {
                return child.eventLoop.makeFailedFuture(error)
            }
        case .session, .directTCPIP:
            // Only a client opens these (RFC 4254, sections 6.1 and 7.2).
            return child.eventLoop.makeFailedFuture(SSHCoreError.invalidChannel)
        }
    }
}

/// Periodic keepalives at one interval. Another interval needs a new schedule,
/// so what an old one still has pending cannot touch it. Event loop only.
private final class KeepAliveSchedule: @unchecked Sendable {
    let interval: TimeInterval
    var task: RepeatedTask?
    var missCount = 0

    init(interval: TimeInterval) {
        self.interval = interval
    }
}

/// One keepalive request's own state. Event loop only.
private final class KeepAliveProbe: @unchecked Sendable {
    var isDecided = false
    /// The connection's read count when this probe began to listen.
    var inboundReads: UInt64

    init(inboundReads: UInt64) {
        self.inboundReads = inboundReads
    }
}

/// Sits in front of NIOSSHHandler and counts what arrives, so that the liveness
/// checks also see data other than the replies to their own requests.
final class InboundActivityHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer

    private let connection: SSHConnection

    init(connection: SSHConnection) {
        self.connection = connection
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        connection.inboundReads &+= 1
        context.fireChannelRead(data)
    }
}

/// The server answered, but refused what was asked of it. The connection is
/// healthy, so this never leads to a retry or a reconnect.
public enum SSHRequestRefusedError: LocalizedError, Equatable {
    case command
    case shell

    public var errorDescription: String? {
        switch self {
        case .command:
            return "The server does not allow commands to be run for this account."
        case .shell:
            return "The server refused to start a shell for this account."
        }
    }
}

/// A command printed more than Termex keeps in memory for its result.
public struct SSHCommandOutputTooLargeError: LocalizedError, Equatable {
    public init() {}

    public var errorDescription: String? {
        "The command printed more output than Termex accepts, so it was stopped."
    }
}

/// The server offered another host key in a later key exchange of a connection
/// than the one it was trusted with.
struct SSHHostKeyChangedInSessionError: LocalizedError {
    var errorDescription: String? {
        "The server changed its host key during the connection, so Termex closed it."
    }
}

public enum SSHCoreError: LocalizedError {
    case timeout
    case invalidChannel
    case connectionLost
    case authenticationFailed
    case hostKeyValidationUnavailable
    case connectionsDisabled
    case invalidKey(String)

    public var errorDescription: String? {
        switch self {
        case .timeout:
            return "SSH operation timed out."
        case .invalidChannel:
            return "SSH channel type mismatch."
        case .connectionLost:
            return "SSH connection lost."
        case .authenticationFailed:
            return "Authentication failed. The server rejected all offered credentials."
        case .hostKeyValidationUnavailable:
            return "Host key validator unavailable. Retry after app initialization."
        case .connectionsDisabled:
            return "Live SSH is disabled in Demo Mode."
        case .invalidKey(let reason):
            return "The configured SSH key could not be used, so Termex did not try to sign in: \(reason)"
        }
    }
}

// NIO EventLoop guarantees single-threaded callback access for auth delegates.
// Internal (not private) so @testable can reach it from
// HostKeyValidationDelegateTests; nothing outside the package consumes it.
final class HostKeyValidationDelegate: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let host: SSHHost
    private let jumpHosts: [SSHHost]
    private let validator: SSHHostKeyValidating?
    /// Guards the state below: a login is given up on another thread than the
    /// event loop that asks for the check.
    private let lock = NSLock()
    /// The check that is running, typically a prompt that waits for the user.
    private var validationTask: Task<Void, Never>?
    private var isCancelled = false
    private var offeredKey: NIOSSHPublicKey?
    /// The key this connection was trusted with.
    private var acceptedKey: NIOSSHPublicKey?

    /// `jumpHosts` are the hosts that the connection goes through, in order.
    init(host: SSHHost, jumpHosts: [SSHHost] = [], validator: SSHHostKeyValidating?) {
        self.host = host
        self.jumpHosts = jumpHosts
        self.validator = validator
        #if DEBUG
        log.debug("HostKeyValidationDelegate initialized")
        #endif
    }

    deinit {
        validationTask?.cancel()
    }

    /// Ends a check whose connection is gone, so that no prompt outlives it.
    /// Releasing the delegate is not enough: the promise of the check holds the
    /// NIOSSHHandler, which holds this delegate. No later key is accepted.
    func cancelValidation() {
        let task = lock.withLock { () -> Task<Void, Never>? in
            isCancelled = true
            defer { validationTask = nil }
            return validationTask
        }
        task?.cancel()
    }

    /// The check runs, typically because the user is comparing the key.
    var isChecking: Bool { lock.withLock { validationTask != nil && !isCancelled } }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let hostname = host.hostname
        let port = host.port
        log.info("SSH: validateHostKey called for \(hostname):\(port)")
        let eventLoop = validationCompletePromise.futureResult.eventLoop
        guard let validator else {
            log.warning("SSH: No host key validator available")
            eventLoop.execute {
                validationCompletePromise.fail(SSHCoreError.hostKeyValidationUnavailable)
            }
            return
        }

        // A server repeats the key exchange during a session. The key was
        // checked at the start, so only a different one matters now.
        let (cancelled, known) = lock.withLock { () -> (Bool, NIOSSHPublicKey?) in
            offeredKey = hostKey
            return (isCancelled, acceptedKey)
        }
        guard !cancelled else {
            validationCompletePromise.fail(CancellationError())
            return
        }
        if let known {
            if known == hostKey {
                validationCompletePromise.succeed(())
            } else {
                log.error("SSH: \(hostname) offered another host key during the connection")
                validationCompletePromise.fail(SSHHostKeyChangedInSessionError())
            }
            return
        }

        log.info("SSH: Asking validator to validate host key")
        // The Task closure must not retain `self`, or it would keep the
        // delegate alive for as long as the validator runs.
        let host = self.host
        let jumpHosts = self.jumpHosts
        let task = Task { [weak self, hostKey, eventLoop, validationCompletePromise] in
            do {
                try await validator.validate(host: host, jumpHosts: jumpHosts, key: hostKey)
                log.info("SSH: Host key validation succeeded for \(hostname)")
                eventLoop.execute { [weak self] in
                    // An answer that comes after the login was given up trusts nothing.
                    guard let self, self.keepOfferedKey() else {
                        validationCompletePromise.fail(CancellationError())
                        return
                    }
                    validationCompletePromise.succeed(())
                }
            } catch {
                log.error("SSH: Host key validation failed: \(String(describing: error))")
                eventLoop.execute {
                    validationCompletePromise.fail(error)
                }
            }
        }
        let isLate = lock.withLock { () -> Bool in
            guard !isCancelled else { return true }
            validationTask = task
            return false
        }
        if isLate {
            task.cancel()
        }
    }

    /// Returns false when the login was given up in the meantime.
    private func keepOfferedKey() -> Bool {
        lock.withLock {
            guard !isCancelled else { return false }
            acceptedKey = offeredKey
            validationTask = nil
            return true
        }
    }
}

/// The server only lets the login go on with a method that Termex does not have.
public struct SSHLoginMethodUnavailableError: LocalizedError, Equatable, Sendable {
    public let hostname: String
    /// The method names that the server still accepts, as it sent them.
    public let serverMethods: [String]
    /// The server accepted a first step, such as a key, and asks for a second one.
    public let isSecondStep: Bool

    public init(hostname: String, serverMethods: [String], isSecondStep: Bool) {
        self.hostname = hostname
        self.serverMethods = serverMethods
        self.isSecondStep = isSecondStep
    }

    public var errorDescription: String? {
        let request = "asks for keyboard-interactive login, for example a one-time code. Termex does not support that yet."
        return isSecondStep
            ? "\(hostname) accepted the first step and now \(request)"
            : "\(hostname) \(request)"
    }
}

/// The key could not sign, for example because the user cancelled Face ID. The server refused nothing.
public struct SSHKeySigningError: LocalizedError, Equatable, Sendable {
    public let reason: String

    public init(reason: String) {
        self.reason = reason
    }

    public var errorDescription: String? {
        "The SSH key was not used, so the login did not finish: \(reason)"
    }
}

/// Offers the configured credentials one after another and says why the login failed when none is left.
// NIO EventLoop guarantees single-threaded callback access
private final class LoginAuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private let hostname: String
    /// Offered first, whatever the server says. Only used to log in without credentials.
    private var noneOffer: NIOSSHUserAuthenticationOffer?
    private let keyOffers: [NIOSSHUserAuthenticationOffer]
    /// How many of `keyOffers` go before the password; the rest follow it.
    private let firstVariants: Int
    private var passwordOffer: NIOSSHUserAuthenticationOffer?
    private let onRejection: @Sendable () -> Void
    private let onExhausted: @Sendable (Error) -> Void
    private var keyIndex = 0
    private var wasRejected = false
    private var isSecondStep = false
    private var acceptedSteps = 0
    private var signingError: Error?

    init(
        hostname: String,
        kind: ResolvedAuthentication.Kind,
        onRejection: @escaping @Sendable () -> Void,
        onExhausted: @escaping @Sendable (Error) -> Void
    ) {
        self.hostname = hostname
        self.onRejection = onRejection
        self.onExhausted = onExhausted
        switch kind {
        case .password(let offer):
            keyOffers = []
            firstVariants = 0
            passwordOffer = offer
        case .keys(let offers):
            keyOffers = offers
            firstVariants = offers.count
        case .keysThenPassword(let offers, let firstVariants, let password):
            keyOffers = offers
            self.firstVariants = firstVariants
            passwordOffer = password
        case .none(let username):
            keyOffers = []
            firstVariants = 0
            noneOffer = NIOSSHUserAuthenticationOffer(username: username, serviceName: "ssh-connection", offer: .none)
        }
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        let progress = NIOSSHUserAuthenticationProgress(lastStep: .started, availableMethods: availableMethods, serverMethodNames: [])
        nextAuthenticationType(after: progress, nextChallengePromise: nextChallengePromise)
    }

    func nextAuthenticationType(
        after progress: NIOSSHUserAuthenticationProgress,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        nextChallengePromise.futureResult.eventLoop.execute {
            self.note(progress.lastStep)
            if let offer = self.nextOffer(for: progress.availableMethods) {
                nextChallengePromise.succeed(offer)
            } else {
                self.onExhausted(self.failure(serverMethods: progress.serverMethodNames))
                nextChallengePromise.succeed(nil)
            }
        }
    }

    private func note(_ step: NIOSSHUserAuthenticationProgress.LastStep) {
        switch step {
        case .started:
            break
        case .rejected:
            wasRejected = true
            onRejection()
        case .partialSuccess:
            // A key that was refused as the first step can be the right second step.
            isSecondStep = true
            acceptedSteps += 1
            // A server that never has enough steps must not keep the login going with the same keys.
            if acceptedSteps <= 4 { keyIndex = 0 }
        case .signingFailed(let error):
            signingError = error
        }
    }

    private func nextOffer(for methods: NIOSSHAvailableUserAuthenticationMethods) -> NIOSSHUserAuthenticationOffer? {
        if let offer = noneOffer {
            noneOffer = nil
            return offer
        }
        let canOfferPassword = methods.contains(.password) && passwordOffer != nil
        if methods.contains(.publicKey), keyIndex < keyOffers.count, keyIndex < firstVariants || !canOfferPassword {
            keyIndex += 1
            return keyOffers[keyIndex - 1]
        }
        guard canOfferPassword else { return nil }
        defer { passwordOffer = nil }
        return passwordOffer
    }

    private func failure(serverMethods: [String]) -> Error {
        // A server that turned down the keys and would take another one names its other methods too.
        let onlyKeysFailed = passwordOffer == nil && keyIndex > 0 && !isSecondStep && serverMethods.contains("publickey")
        // A password would not help here, so do not blame the credentials.
        if serverMethods.contains("keyboard-interactive"), !serverMethods.contains("password"), !onlyKeysFailed {
            return SSHLoginMethodUnavailableError(hostname: hostname, serverMethods: serverMethods, isSecondStep: isSecondStep)
        }
        if let signingError, !wasRejected {
            return SSHKeySigningError(reason: signingError.localizedDescription)
        }
        return SSHCoreError.authenticationFailed
    }
}

/// Credentials with every key already parsed and decrypted, so building the
/// delegate on the event loop does no CPU-bound work and cannot fail.
struct ResolvedAuthentication: @unchecked Sendable {
    enum Kind {
        case password(NIOSSHUserAuthenticationOffer)
        case keys([NIOSSHUserAuthenticationOffer])
        case keysThenPassword([NIOSSHUserAuthenticationOffer], firstVariants: Int, NIOSSHUserAuthenticationOffer)
        case none(username: String)
    }

    let kind: Kind
    /// Reasons for keys that were dropped because they could not be used.
    var skippedKeys: [String] = []
}

/// Parses and decrypts the configured keys on a background thread, off the
/// NIO event loop (bcrypt can take seconds). Keys that cannot be parsed or
/// decrypted are dropped and recorded in `skippedKeys`. If none is usable,
/// `.keys` throws `SSHCoreError.invalidKey` and never falls back to `none`;
/// `.keysThenPassword` falls back to its configured password. An empty
/// `.keys([])` list is an explicit request for `none`.
func resolveAuthentication(for host: SSHHost, auth: SSHAuthentication) async throws -> ResolvedAuthentication {
    log.info("SSH: resolving auth for \(host.username)@\(host.hostname) authType=\(authLogLabel(auth), privacy: .public)")
    func passwordOffer(_ password: String) -> NIOSSHUserAuthenticationOffer {
        NIOSSHUserAuthenticationOffer(
            username: host.username,
            serviceName: "ssh-connection",
            offer: .password(.init(password: password))
        )
    }

    switch auth {
    case .password(let password):
        return ResolvedAuthentication(kind: .password(passwordOffer(password)))
    case .none:
        return ResolvedAuthentication(kind: .none(username: host.username))
    case .keys(let materials):
        if materials.isEmpty {
            return ResolvedAuthentication(kind: .none(username: host.username))
        }
        let result = try await runOffEventLoop { try keyOffers(for: materials, username: host.username) }
        logSkippedKeys(result.skipped, host: host)
        guard !result.offers.isEmpty else {
            throw SSHCoreError.invalidKey(result.skipped.joined(separator: " "))
        }
        return ResolvedAuthentication(kind: .keys(result.offers), skippedKeys: result.skipped)
    case .keysThenPassword(let materials, let password):
        if materials.isEmpty {
            return ResolvedAuthentication(kind: .password(passwordOffer(password)))
        }
        let result = try await runOffEventLoop { try keyOffers(for: materials, username: host.username) }
        logSkippedKeys(result.skipped, host: host)
        guard !result.offers.isEmpty else {
            // The password is user configuration, so it is a legitimate fallback.
            return ResolvedAuthentication(kind: .password(passwordOffer(password)), skippedKeys: result.skipped)
        }
        return ResolvedAuthentication(
            kind: .keysThenPassword(result.offers, firstVariants: result.firstVariants, passwordOffer(password)),
            skippedKeys: result.skipped
        )
    }
}

private func logSkippedKeys(_ skipped: [String], host: SSHHost) {
    for reason in skipped {
        log.error("SSH: skipped unusable key for \(host.username)@\(host.hostname): \(reason, privacy: .public)")
    }
}

private struct UncheckedSendable<T>: @unchecked Sendable {
    let value: T
}

private final class OffLoopRun<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var finished = false

    func install(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        if finished {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func finish(_ result: Result<T, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        let first = !finished
        finished = true
        lock.unlock()
        if first { pending?.resume(with: result) }
    }
}

/// Runs blocking work on a utility-priority detached task. The caller's
/// cancel returns at once with `CancellationError`; the work itself cannot be
/// interrupted mid-call, and its late result is dropped.
func runOffEventLoop<T>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try Task.checkCancellation()
    let run = OffLoopRun<UncheckedSendable<T>>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UncheckedSendable<T>, Error>) in
            run.install(continuation)
            Task.detached(priority: .utility) {
                do {
                    run.finish(.success(UncheckedSendable(value: try work())))
                } catch {
                    run.finish(.failure(error))
                }
            }
        }.value
    } onCancel: {
        run.finish(.failure(CancellationError()))
    }
}

/// An RSA key has several variants and each one uses up a login attempt, so the
/// first variant of every key comes before the second variant of any.
private func keyOffers(
    for materials: [SSHKeyMaterial],
    username: String
) throws -> (offers: [NIOSSHUserAuthenticationOffer], firstVariants: Int, skipped: [String]) {
    var firstVariants: [NIOSSHUserAuthenticationOffer] = []
    var otherVariants: [NIOSSHUserAuthenticationOffer] = []
    var skipped: [String] = []
    for (index, material) in materials.enumerated() {
        try Task.checkCancellation()
        let label = "Key \(index + 1)"
        let privateKeys: [NIOSSHPrivateKey]
        if let override = material.privateKey {
            privateKeys = [override]
        } else if let keyData = material.keyData {
            do {
                privateKeys = try OpenSSHPrivateKeyParser.parseKeyVariants(keyData, passphrase: material.passphrase)
            } catch {
                skipped.append("\(label) could not be read: \(error.localizedDescription)")
                continue
            }
        } else {
            skipped.append("\(label) could not be read: no key data was supplied.")
            continue
        }
        guard !privateKeys.isEmpty else {
            skipped.append("\(label) could not be read: it produced no usable signing keys.")
            continue
        }

        for (variant, privateKey) in privateKeys.enumerated() {
            let method: NIOSSHUserAuthenticationOffer.Offer
            if let certifiedKey = material.certifiedKey {
                method = .privateKey(.init(privateKey: privateKey, certifiedKey: certifiedKey))
            } else {
                method = .privateKey(.init(privateKey: privateKey))
            }
            let offer = NIOSSHUserAuthenticationOffer(username: username, serviceName: "ssh-connection", offer: method)
            if variant == 0 {
                firstVariants.append(offer)
            } else {
                otherVariants.append(offer)
            }
        }
    }
    return (firstVariants + otherVariants, firstVariants.count, skipped)
}

func makeAuthDelegate(
    for host: SSHHost,
    resolved: ResolvedAuthentication,
    onRejection: @escaping @Sendable () -> Void,
    onExhausted: @escaping @Sendable (Error) -> Void
) -> NIOSSHClientUserAuthenticationDelegate {
    LoginAuthDelegate(hostname: host.hostname, kind: resolved.kind, onRejection: onRejection, onExhausted: onExhausted)
}

private func authLogLabel(_ auth: SSHAuthentication) -> String {
    switch auth {
    case .none:
        return "none"
    case .password:
        return "password"
    case .keys(let materials):
        return "keys[\(materials.count)]"
    case .keysThenPassword(let keys, _):
        return "keysThenPassword[\(keys.count)]"
    }
}

/// Tracks auth promises for every connection attempt NIO may start.
/// Internal (not private) so @testable can reach it from AuthPromiseBoxTests.
final class AuthPromiseBox: @unchecked Sendable {
    /// A server can send banners without end before the login, so only this much is kept.
    static let maximumBannerLength = 16 * 1024

    private let lock = NSLock()
    private var promises: [ObjectIdentifier: EventLoopPromise<Void>] = [:]
    private var logins: [ObjectIdentifier: EventLoopFuture<Void>] = [:]
    /// The host key check of each login that is still open. It ends with the login.
    private var validations: [ObjectIdentifier: HostKeyValidationDelegate] = [:]
    private var rejected: Set<ObjectIdentifier> = []
    private var _bannerMessage: String?
    private let onBanner: (@Sendable (String) -> Void)?

    init(onBanner: (@Sendable (String) -> Void)? = nil) {
        self.onBanner = onBanner
    }

    convenience init(banners: (@Sendable (SSHLoginBanner) -> Void)?, from host: SSHHost) {
        guard let banners else {
            self.init()
            return
        }
        self.init(onBanner: { message in
            let text = SSHLoginBanner.plainText(message)
            guard !text.isEmpty else { return }
            banners(SSHLoginBanner(hostname: host.hostname, port: host.port, text: text))
        })
    }

    /// All banners of the login so far, as the server sent them.
    var bannerMessage: String? {
        lock.lock()
        defer { lock.unlock() }
        return _bannerMessage
    }

    func register(
        _ promise: EventLoopPromise<Void>,
        validation: HostKeyValidationDelegate? = nil,
        for channelID: ObjectIdentifier
    ) {
        lock.lock()
        // A new channel can get the identifier of one that is gone, but not its rejection.
        rejected.remove(channelID)
        let oldPromise = promises.updateValue(promise, forKey: channelID)
        validations[channelID] = validation
        logins[channelID] = promise.futureResult
        lock.unlock()
        oldPromise?.fail(SSHCoreError.connectionLost)
    }

    /// The outcome of the login on this channel, also when it is already known:
    /// a server can refuse before the caller comes to ask.
    func login(for channelID: ObjectIdentifier) -> EventLoopFuture<Void>? {
        lock.lock()
        defer { lock.unlock() }
        return logins[channelID]
    }

    func isCheckingHostKey(on channelID: ObjectIdentifier) -> Bool {
        let validation = lock.withLock { validations[channelID] }
        return validation?.isChecking ?? false
    }

    func noteRejection(for channelID: ObjectIdentifier) {
        lock.lock()
        rejected.insert(channelID)
        lock.unlock()
    }

    func wasRejected(_ channelID: ObjectIdentifier) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return rejected.contains(channelID)
    }

    func addBanner(_ message: String) {
        let isKept = lock.withLock { () -> Bool in
            var text = _bannerMessage ?? ""
            guard text.utf8.count + message.utf8.count <= Self.maximumBannerLength else { return false }
            if !text.isEmpty, !text.hasSuffix("\n") {
                text += "\n"
            }
            _bannerMessage = text + message
            return true
        }
        if isKept {
            onBanner?(message)
        }
    }

    func succeedIfNeeded(channelID: ObjectIdentifier) {
        let (promise, _) = remove(channelID)
        promise?.succeed(())
    }

    func failIfNeeded(channelID: ObjectIdentifier, _ error: Error) {
        let (promise, validation) = remove(channelID)
        promise?.fail(error)
        validation?.cancelValidation()
    }

    func failAllIfNeeded(_ error: Error) {
        lock.lock()
        let pending = Array(promises.values)
        let checks = Array(validations.values)
        promises.removeAll()
        validations.removeAll()
        lock.unlock()
        for promise in pending {
            promise.fail(error)
        }
        for check in checks {
            check.cancelValidation()
        }
    }

    private func remove(_ channelID: ObjectIdentifier) -> (EventLoopPromise<Void>?, HostKeyValidationDelegate?) {
        lock.lock()
        defer { lock.unlock() }
        return (promises.removeValue(forKey: channelID), validations.removeValue(forKey: channelID))
    }
}

// NIO EventLoop guarantees single-threaded access for channel handlers
private final class AuthCompletionHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Any

    private let channelID: ObjectIdentifier
    private let authBox: AuthPromiseBox
    private var completed = false

    init(channelID: ObjectIdentifier, authBox: AuthPromiseBox) {
        self.channelID = channelID
        self.authBox = authBox
        #if DEBUG
        log.debug("AuthCompletionHandler initialized")
        #endif
    }

    func handlerAdded(context: ChannelHandlerContext) {
        #if DEBUG
        log.debug("AuthCompletionHandler added to pipeline")
        #endif
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        log.info("SSH: Auth handler event: \(String(describing: type(of: event)))")
        if event is UserAuthSuccessEvent {
            log.info("SSH: Auth SUCCESS")
            guard !completed else { return }
            completed = true
            authBox.succeedIfNeeded(channelID: channelID)
            _ = context.pipeline.syncOperations.removeHandler(context: context)
        } else if let banner = event as? NIOUserAuthBannerEvent {
            authBox.addBanner(banner.message)
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        log.error("SSH: Auth handler error: \(String(describing: error))")
        guard !completed else {
            context.fireErrorCaught(error)
            return
        }
        completed = true
        authBox.failIfNeeded(channelID: channelID, error)
        context.fireErrorCaught(error)
    }

    func channelInactive(context: ChannelHandlerContext) {
        log.info("SSH: Auth handler channelInactive, completed=\(self.completed)")
        guard !completed else {
            context.fireChannelInactive()
            return
        }
        failEndedLogin()
        context.fireChannelInactive()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        guard !completed else { return }
        // NIOSSHHandler does not forward channelInactive, so a server that hangs up
        // during login ends here.
        failEndedLogin()
    }

    /// Only a rejected offer makes a connection that ends during login a failed login.
    private func failEndedLogin() {
        completed = true
        let error: SSHCoreError = authBox.wasRejected(channelID) ? .authenticationFailed : .connectionLost
        authBox.failIfNeeded(channelID: channelID, error)
    }
}

// NIO EventLoop guarantees single-threaded access for channel handlers
final class ShellChannelHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

    private let output: ShellOutputQueue
    private let terminal: String
    private let initialColumns: Int
    private let initialRows: Int
    private let requestAgentForwarding: Bool
    private let command: String?
    private let attempt: CommandAttempt?
    private let onOpen: @Sendable (Result<Void, Error>) -> Void
    private var sentRequests = false
    private var answeredRequests = 0
    private var reportedOpen = false
    /// What the server said about the end of the shell, before the channel closes.
    private var reportedEnd: SSHShellEnd?

    private var refusal: SSHRequestRefusedError { command == nil ? .shell : .command }

    /// Runs `command` on the terminal, or the login shell without one.
    /// `onOpen` is called once: with success when the server has started the
    /// shell, or with the reason why there is none.
    init(
        output: ShellOutputQueue,
        terminal: String,
        initialColumns: Int,
        initialRows: Int,
        requestAgentForwarding: Bool,
        command: String? = nil,
        attempt: CommandAttempt? = nil,
        onOpen: @escaping @Sendable (Result<Void, Error>) -> Void = { _ in }
    ) {
        self.output = output
        self.terminal = terminal
        self.initialColumns = initialColumns
        self.initialRows = initialRows
        self.requestAgentForwarding = requestAgentForwarding
        self.command = command
        self.attempt = attempt
        self.onOpen = onOpen
    }

    func handlerAdded(context: ChannelHandlerContext) {
        // The terminal can be slower than the server. This handler asks for more
        // only when it keeps up, and the full window then holds the server back.
        // Other channels have their own window, and the connection reads on.
        _ = try? context.channel.syncOptions?.setOption(ChannelOptions.autoRead, value: false)
    }

    func channelActive(context: ChannelHandlerContext) {
        guard !sentRequests else { return }
        sentRequests = true

        if requestAgentForwarding {
            sendAgentForwardingRequest(context: context)
        }

        let ptyRequest = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true,
            term: terminal,
            terminalCharacterWidth: initialColumns,
            terminalRowHeight: initialRows,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: SSHTerminalModes([:])
        )
        context.triggerUserOutboundEvent(ptyRequest, promise: nil)
        if let command {
            attempt?.noteRequestSent()
            context.triggerUserOutboundEvent(
                SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true),
                promise: nil
            )
        } else {
            context.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: true), promise: nil)
        }
        context.read()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            answeredRequests += 1
            if answeredRequests == 2 {
                reportOpen(.success(()))
            }
        case is ChannelFailureEvent:
            // The replies come in the order of the requests: terminal, then shell.
            answeredRequests += 1
            if answeredRequests == 1 {
                // A shell without a terminal is still usable.
                log.warning("SSH: The server refused a terminal, continuing without one.")
                output.append(Array("The server refused to provide a terminal. The shell runs without one.\r\n".utf8))
            } else if answeredRequests == 2 {
                reportOpen(.failure(refusal))
                context.close(promise: nil)
            }
        case let status as SSHChannelRequestEvent.ExitStatus:
            // Only something that ran can report a status.
            reportOpen(.success(()))
            // The server sends 32 unsigned bits; Windows uses all of them.
            reportedEnd = .exited(status: Int32(truncatingIfNeeded: status.exitStatus))
        case let signal as SSHChannelRequestEvent.ExitSignal:
            reportOpen(.success(()))
            reportedEnd = .signalled(signal.signalName)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        // Output shows that the shell runs, even if the server never answers the request.
        reportOpen(.success(()))
        let channelData = unwrapInboundIn(data)
        switch channelData.data {
        case .byteBuffer(var buffer):
            if let bytes = buffer.readBytes(length: buffer.readableBytes) {
                output.append(bytes)
            }
        default:
            break
        }
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        let channel = context.channel
        if output.mayRead(orResumeWith: { channel.read() }) {
            context.read()
        }
        context.fireChannelReadComplete()
    }

    func channelInactive(context: ChannelHandlerContext) {
        if context.channel.parent?.isActive == true {
            reportOpen(.failure(refusal))
            // Some servers close a shell without a status. The connection is up,
            // so the server ended it on purpose.
            output.finish(reportedEnd ?? .exited(status: -1))
        } else {
            reportOpen(.failure(SSHCoreError.connectionLost))
            output.finish(reportedEnd ?? .connectionLost)
        }
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        reportOpen(.failure(error))
        output.finish(reportedEnd ?? .connectionLost)
        context.close(promise: nil)
    }

    private func reportOpen(_ result: Result<Void, Error>) {
        guard !reportedOpen else { return }
        reportedOpen = true
        onOpen(result)
    }
}

/// Whether the request that starts a command went out. From then on the server
/// may be running it, so a failure must not start it again.
final class CommandAttempt: @unchecked Sendable {
    private let lock = NSLock()
    private var sent = false

    var requestWasSent: Bool { lock.withLock { sent } }

    func noteRequestSent() {
        lock.withLock { sent = true }
    }
}

final class SFTPChannelWriter: SFTPWriter, @unchecked Sendable {
    private let channel: Channel

    init(channel: Channel) {
        self.channel = channel
    }

    func write(_ packet: SFTPPacket) async throws {
        var buffer = channel.allocator.buffer(capacity: 0)
        packet.encode(into: &buffer)
        let data = SSHChannelData(type: .channel, data: .byteBuffer(buffer))
        try Task.checkCancellation()
        try await channel.writeAndFlush(data).get()
    }
}

final class ExecCollectingHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

    /// More output than any command of the app prints, and little enough to hold in memory.
    static let maximumOutputBytes = 8 * 1024 * 1024

    private let command: String
    private let attempt: CommandAttempt?
    private let started: EventLoopPromise<Void>?
    private let completion: @Sendable (Result<SSHExecResult, Error>) -> Void
    private var stdout = ByteBufferAllocator().buffer(capacity: 256)
    private var stderr = ByteBufferAllocator().buffer(capacity: 256)
    private var exitStatus: Int32?
    private let requestAgentForwarding: Bool
    private var sentRequest = false
    private var completed = false

    /// `started` succeeds when the server has accepted the command and fails
    /// when there is none; `completion` is called once with the result.
    init(
        command: String,
        requestAgentForwarding: Bool,
        attempt: CommandAttempt? = nil,
        started: EventLoopPromise<Void>? = nil,
        completion: @escaping @Sendable (Result<SSHExecResult, Error>) -> Void
    ) {
        self.command = command
        self.attempt = attempt
        self.started = started
        self.requestAgentForwarding = requestAgentForwarding
        self.completion = completion
    }

    func channelActive(context: ChannelHandlerContext) {
        guard !sentRequest else { return }
        sentRequest = true
        if requestAgentForwarding {
            sendAgentForwardingRequest(context: context)
        }
        let request = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
        attempt?.noteRequestSent()
        context.triggerUserOutboundEvent(request, promise: nil)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            started?.succeed(())
        case is ChannelFailureEvent:
            complete(.failure(SSHRequestRefusedError.command))
            context.close(promise: nil)
        case let status as SSHChannelRequestEvent.ExitStatus:
            // The server sends 32 unsigned bits; Windows uses all of them.
            exitStatus = Int32(truncatingIfNeeded: status.exitStatus)
            started?.succeed(())
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = unwrapInboundIn(data)
        guard !completed, case .byteBuffer(var buffer) = channelData.data else {
            return
        }
        // Output shows that the command runs, even if the server never answers the request.
        started?.succeed(())
        guard stdout.readableBytes + stderr.readableBytes + buffer.readableBytes <= Self.maximumOutputBytes else {
            complete(.failure(SSHCommandOutputTooLargeError()))
            context.close(promise: nil)
            return
        }

        switch channelData.type {
        case .channel:
            stdout.writeBuffer(&buffer)
        case .stdErr:
            stderr.writeBuffer(&buffer)
        default:
            break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        // After a failure nobody reads the output, and copying it can take 8 MiB.
        if !completed {
            complete(.success(SSHExecResult(
                stdout: Data(stdout.readableBytesView),
                stderr: Data(stderr.readableBytesView),
                exitStatus: exitStatus ?? -1
            )))
        }
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        complete(.failure(error))
        context.close(promise: nil)
    }

    private func complete(_ result: Result<SSHExecResult, Error>) {
        guard !completed else { return }
        completed = true
        // Without effect if the command was accepted before.
        started?.completeWith(result.map { _ in () })
        completion(result)
    }
}

/// Sends auth-agent-req@openssh.com (want-reply false, no payload) on a session
/// channel, ahead of its shell or exec request (#55). A failure is logged and the
/// session carries on without agent forwarding.
private func sendAgentForwardingRequest(context: ChannelHandlerContext) {
    let promise = context.eventLoop.makePromise(of: Void.self)
    promise.futureResult.whenFailure { error in
        log.error("SSH: auth-agent-req failed, continuing without agent forwarding: \(String(describing: error), privacy: .public)")
    }
    context.triggerUserOutboundEvent(SSHChannelRequestEvent.AgentForwardingRequest(wantReply: false), promise: promise)
}

/// Accumulates SFTP channel bytes and yields complete packets. Consumed bytes
/// are discarded after every pass, so the buffer only ever holds the frame
/// that is still arriving instead of every byte received on the channel.
struct SFTPInboundFramer {
    private(set) var buffer = ByteBufferAllocator().buffer(capacity: 0)

    mutating func append(_ incoming: inout ByteBuffer) throws -> [SFTPPacket] {
        buffer.writeBuffer(&incoming)
        var packets: [SFTPPacket] = []
        while let packet = try SFTPPacket.decode(framed: &buffer) {
            packets.append(packet)
        }
        buffer.discardReadBytes()
        return packets
    }
}

final class SFTPChannelHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

    private let session: SFTPSession
    private let completion: @Sendable (Result<SFTPSession, Error>) -> Void
    private var framer = SFTPInboundFramer()
    private var startedSubsystem = false
    /// Read and set by the event loop (teardown) and by the initialise task,
    /// so it is guarded by `completionLock`.
    private var completed = false
    private let completionLock = NSLock()
    private var initializeTask: Task<Void, Never>?

    init(
        session: SFTPSession,
        completion: @escaping @Sendable (Result<SFTPSession, Error>) -> Void
    ) {
        self.session = session
        self.completion = completion
    }

    func channelActive(context: ChannelHandlerContext) {
        guard !startedSubsystem else { return }
        startedSubsystem = true
        let request = SSHChannelRequestEvent.SubsystemRequest(subsystem: "sftp", wantReply: true)
        context.triggerUserOutboundEvent(request, promise: nil)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            initializeTask?.cancel()
            initializeTask = Task {
                do {
                    try await self.session.initialize()
                    self.complete(.success(self.session))
                } catch {
                    self.complete(.failure(error))
                    await self.session.close()
                }
            }
        case is ChannelFailureEvent:
            complete(.failure(SFTPError.subsystemUnavailable))
            context.close(promise: nil)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = unwrapInboundIn(data)
        guard case .byteBuffer(var incoming) = channelData.data else {
            return
        }
        guard channelData.type == .channel else {
            log.warning("SSH: SFTP server wrote to stderr: \(String(buffer: incoming), privacy: .private)")
            return
        }

        do {
            let packets = try framer.append(&incoming)
            if !packets.isEmpty {
                Task {
                    for packet in packets {
                        await self.session.receive(packet)
                    }
                }
            }
        } catch {
            // NIO handlers are synchronous; hop to the SFTPSession actor to
            // deliver terminal failure without blocking the event loop.
            Task {
                await self.session.fail(error)
            }
            complete(.failure(error))
            context.close(promise: nil)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        initializeTask?.cancel()
        initializeTask = nil
        // NIO handlers are synchronous; hop to the SFTPSession actor to
        // deliver terminal failure without blocking the event loop.
        Task {
            await self.session.fail(SFTPError.channelClosed)
        }
        complete(.failure(SFTPError.channelClosed))
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        initializeTask?.cancel()
        initializeTask = nil
        // NIO handlers are synchronous; hop to the SFTPSession actor to
        // deliver terminal failure without blocking the event loop.
        Task {
            await self.session.fail(error)
        }
        complete(.failure(error))
        context.close(promise: nil)
    }

    private func complete(_ result: Result<SFTPSession, Error>) {
        let first = completionLock.withLock { () -> Bool in
            guard !completed else { return false }
            completed = true
            return true
        }
        guard first else { return }
        completion(result)
    }
}
