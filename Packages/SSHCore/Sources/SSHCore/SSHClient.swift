import Foundation
import NIOCore
import NIOPosix
import AgentKit
@preconcurrency import NIOSSH

public actor SSHClient {
    public static let shared = SSHClient()

    private let group: EventLoopGroup
    private var connections: [ConnectionKey: SSHConnection] = [:]
    private var hostKeyValidator: SSHHostKeyValidating?
    private var connectionLeases: [ConnectionKey: Int] = [:]
    private var forwardLeases: [SSHForwardHandle: ConnectionKey] = [:]

    public init() {
        self.group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    }

    deinit {
        try? group.syncShutdownGracefully()
    }

    public func openShell(
        on host: SSHHost,
        auth: SSHAuthentication,
        proxyHops: [SSHProxyHop] = [],
        forwardAgent: Bool = false,
        agentProvider: AgentIdentityProvider? = nil,
        timeout: TimeInterval = 12
    ) async throws -> SSHShellSession {
        let key = ConnectionKey(host: host, proxyHops: proxyHops, forwardAgent: forwardAgent)
        let connection = try await connect(
            host: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            timeout: timeout
        )
        retainConnection(key)
        do {
            let session = try await openShellSession(on: connection, host: host, timeout: timeout)
            return session
        } catch {
            await releaseConnection(key)
            throw error
        }
    }

    public func disconnect(
        host: SSHHost,
        proxyHops: [SSHProxyHop] = [],
        forwardAgent: Bool = false
    ) async {
        let key = ConnectionKey(host: host, proxyHops: proxyHops, forwardAgent: forwardAgent)
        await releaseConnection(key)
    }

    public func setHostKeyValidator(_ validator: SSHHostKeyValidating?) {
        hostKeyValidator = validator
    }

    public func startForward(
        on host: SSHHost,
        auth: SSHAuthentication,
        forward: SSHForward,
        proxyHops: [SSHProxyHop] = [],
        forwardAgent: Bool = false,
        agentProvider: AgentIdentityProvider? = nil,
        timeout: TimeInterval = 12
    ) async throws -> SSHForwardHandle {
        let key = ConnectionKey(host: host, proxyHops: proxyHops, forwardAgent: forwardAgent)
        let connection = try await connect(
            host: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            timeout: timeout
        )
        retainConnection(key)
        let manager = connection.forwardManager
        do {
            let handle: SSHForwardHandle
            switch forward.kind {
            case .local:
                handle = try await manager.startLocalForward(forward)
            case .dynamic:
                handle = try await manager.startDynamicForward(forward)
            case .remote:
                handle = try await manager.startRemoteForward(forward)
            }
            forwardLeases[handle] = key
            return handle
        } catch {
            await releaseConnection(key)
            throw error
        }
    }

    public func stopForward(on host: SSHHost, handle: SSHForwardHandle) async {
        guard let releaseKey = forwardLeases.removeValue(forKey: handle) else {
            return
        }
        if let connection = connections[releaseKey] {
            await connection.forwardManager.stopForward(handle)
        }
        await releaseConnection(releaseKey)
    }

    // MARK: - Connection Management

    private func connect(
        host: SSHHost,
        auth: SSHAuthentication,
        proxyHops: [SSHProxyHop],
        forwardAgent: Bool,
        agentProvider: AgentIdentityProvider?,
        timeout: TimeInterval
    ) async throws -> SSHConnection {
        if proxyHops.isEmpty {
            return try await connectDirect(
                host: host,
                auth: auth,
                forwardAgent: forwardAgent,
                agentProvider: agentProvider,
                timeout: timeout
            )
        }
        return try await connectViaProxy(
            host: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            timeout: timeout
        )
    }

    private func connectDirect(
        host: SSHHost,
        auth: SSHAuthentication,
        forwardAgent: Bool,
        agentProvider: AgentIdentityProvider?,
        timeout: TimeInterval
    ) async throws -> SSHConnection {
        let key = ConnectionKey(host: host, proxyHops: [], forwardAgent: forwardAgent)
        if let existing = connections[key], existing.isActive {
            return existing
        }

        let connection = SSHConnection(host: host, group: group, forwardAgent: forwardAgent, agentProvider: agentProvider)
        connections[key] = connection

        do {
            let channel = try await withTimeout(seconds: timeout) {
                try await self.openChannel(host: host, auth: auth, connection: connection)
            }
            connection.channel = channel
            return connection
        } catch {
            connections.removeValue(forKey: key)
            throw error
        }
    }

    private func connectDirectEphemeral(
        host: SSHHost,
        auth: SSHAuthentication,
        forwardAgent: Bool,
        agentProvider: AgentIdentityProvider?,
        timeout: TimeInterval
    ) async throws -> SSHConnection {
        let connection = SSHConnection(host: host, group: group, forwardAgent: forwardAgent, agentProvider: agentProvider)
        let channel = try await withTimeout(seconds: timeout) {
            try await self.openChannel(host: host, auth: auth, connection: connection)
        }
        connection.channel = channel
        return connection
    }

    private func connectViaProxy(
        host: SSHHost,
        auth: SSHAuthentication,
        proxyHops: [SSHProxyHop],
        forwardAgent: Bool,
        agentProvider: AgentIdentityProvider?,
        timeout: TimeInterval
    ) async throws -> SSHConnection {
        let key = ConnectionKey(host: host, proxyHops: proxyHops, forwardAgent: forwardAgent)
        if let existing = connections[key], existing.isActive {
            return existing
        }
        connections.removeValue(forKey: key)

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
                forwardAgent: first.forwardAgent,
                agentProvider: agentProvider,
                timeout: timeout
            )

            for hop in chain.dropFirst() {
                guard let activeConnection = currentConnection else {
                    throw SSHCoreError.connectionLost
                }
                let tunnel = try await activeConnection.openDirectTCPIP(
                    targetHost: hop.host.hostname,
                    targetPort: hop.host.port
                )
                let nextConnection = SSHConnection(
                    host: hop.host,
                    group: group,
                    parent: activeConnection,
                    forwardAgent: hop.forwardAgent,
                    agentProvider: agentProvider
                )
                let channel = try await withTimeout(seconds: timeout) {
                    try await self.openChannel(over: tunnel, host: hop.host, auth: hop.authentication, connection: nextConnection)
                }
                nextConnection.channel = channel
                currentConnection = nextConnection
            }

            guard let finalConnection = currentConnection else {
                throw SSHCoreError.connectionLost
            }
            connections[key] = finalConnection
            return finalConnection
        } catch {
            await currentConnection?.close()
            throw error
        }
    }

    private func openChannel(host: SSHHost, auth: SSHAuthentication, connection: SSHConnection) async throws -> Channel {
        let validator = hostKeyValidator
        let authBox = AuthPromiseBox()

        let bootstrap = ClientBootstrap(group: group)
            .connectTimeout(.seconds(12))
            .channelInitializer { channel in
                let authDelegate = makeAuthDelegate(for: host, auth: auth)
                let serverAuth = HostKeyValidationDelegate(host: host, validator: validator)

                let handler = NIOSSHHandler(
                    role: .client(.init(userAuthDelegate: authDelegate, serverAuthDelegate: serverAuth)),
                    allocator: channel.allocator,
                    inboundChildChannelInitializer: connection.inboundChildChannelInitializer
                )

                // Create a promise to wait for auth completion
                let authPromise = channel.eventLoop.makePromise(of: Void.self)
                authBox.promise = authPromise
                let authHandler = AuthCompletionHandler(promise: authPromise)

                do {
                    try channel.pipeline.syncOperations.addHandler(handler)
                    try channel.pipeline.syncOperations.addHandler(authHandler)
                    return channel.eventLoop.makeSucceededFuture(())
                } catch {
                    return channel.eventLoop.makeFailedFuture(error)
                }
            }

        // First, establish TCP connection
        let channel = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Channel, Error>) in
            bootstrap.connect(host: host.hostname, port: host.port).whenComplete { result in
                switch result {
                case .success(let channel):
                    continuation.resume(returning: channel)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }

        // Now wait for SSH authentication to complete
        if let authPromise = authBox.promise {
            try await authPromise.futureResult.get()
        }

        return channel
    }

    private func openChannel(
        over channel: Channel,
        host: SSHHost,
        auth: SSHAuthentication,
        connection: SSHConnection
    ) async throws -> Channel {
        let authDelegate = makeAuthDelegate(for: host, auth: auth)
        let serverAuth = HostKeyValidationDelegate(host: host, validator: hostKeyValidator)
        let handler = NIOSSHHandler(
            role: .client(.init(userAuthDelegate: authDelegate, serverAuthDelegate: serverAuth)),
            allocator: channel.allocator,
            inboundChildChannelInitializer: connection.inboundChildChannelInitializer
        )

        // Create a promise to wait for auth completion
        let authPromise = channel.eventLoop.makePromise(of: Void.self)
        let authHandler = AuthCompletionHandler(promise: authPromise)

        do {
            try channel.pipeline.syncOperations.addHandler(SSHWrapperHandler())
            try channel.pipeline.syncOperations.addHandler(handler)
            try channel.pipeline.syncOperations.addHandler(authHandler)
        } catch {
            throw error
        }

        // Wait for SSH authentication to complete
        try await authPromise.futureResult.get()
        return channel
    }

    private func openShellSession(
        on connection: SSHConnection,
        host: SSHHost,
        timeout: TimeInterval
    ) async throws -> SSHShellSession {
        guard let channel = connection.channel, channel.isActive else {
            throw SSHCoreError.connectionLost
        }

        return try await withTimeout(seconds: timeout) {
            try await withCheckedThrowingContinuation { continuation in
                channel.pipeline.handler(type: NIOSSHHandler.self).flatMap { sshHandler in
                    let promise = channel.eventLoop.makePromise(of: Channel.self)
                    sshHandler.createChannel(promise, channelType: .session) { childChannel, channelType in
                        guard case .session = channelType else {
                            return childChannel.eventLoop.makeFailedFuture(SSHCoreError.invalidChannel)
                        }

                        var outputContinuation: AsyncStream<[UInt8]>.Continuation!
                        let outputStream = AsyncStream<[UInt8]> { continuation in
                            outputContinuation = continuation
                        }

                        let handler = ShellChannelHandler(
                            output: outputContinuation,
                            terminal: host.terminal,
                            initialColumns: 80,
                            initialRows: 24
                        )

                        return childChannel.pipeline.addHandler(handler).map {
                            let session = SSHShellSession(
                                channel: childChannel,
                                output: outputStream,
                                continuation: outputContinuation
                            )
                            continuation.resume(returning: session)
                        }
                    }
                    return promise.futureResult
                }.whenFailure { error in
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func retainConnection(_ key: ConnectionKey) {
        connectionLeases[key, default: 0] += 1
    }

    private func releaseConnection(_ key: ConnectionKey) async {
        let count = (connectionLeases[key] ?? 0) - 1
        if count > 0 {
            connectionLeases[key] = count
            return
        }
        connectionLeases.removeValue(forKey: key)
        if let connection = connections.removeValue(forKey: key) {
            await connection.close()
        }
    }

    private func withTimeout<T>(seconds: TimeInterval, operation: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                let delay = UInt64(max(seconds, 0) * 1_000_000_000)
                try await Task.sleep(nanoseconds: delay)
                throw SSHCoreError.timeout
            }
            guard let result = try await group.next() else {
                throw SSHCoreError.timeout
            }
            group.cancelAll()
            return result
        }
    }
}

// MARK: - Private Types

private struct RouteHop: Hashable {
    let hostname: String
    let port: Int
    let username: String
    let forwardAgent: Bool

    init(host: SSHHost, forwardAgent: Bool) {
        self.hostname = host.hostname
        self.port = host.port
        self.username = host.username
        self.forwardAgent = forwardAgent
    }
}

private struct ConnectionKey: Hashable {
    let route: [RouteHop]

    init(host: SSHHost, proxyHops: [SSHProxyHop], forwardAgent: Bool) {
        var hops = proxyHops.map { RouteHop(host: $0.host, forwardAgent: $0.forwardAgent) }
        hops.append(RouteHop(host: host, forwardAgent: forwardAgent))
        self.route = hops
    }
}

final class SSHConnection {
    let host: SSHHost
    let group: EventLoopGroup
    var channel: Channel?
    lazy var forwardManager: SSHForwardManager = SSHForwardManager(connection: self)
    private let parent: SSHConnection?
    private var remoteForwardTargets: [RemoteForwardKey: RemoteForwardTarget] = [:]
    private let agentProvider: AgentIdentityProvider?
    private let forwardAgent: Bool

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

    var isActive: Bool {
        channel?.isActive ?? false
    }

    func close() async {
        try? await channel?.close(mode: .all).get()
        channel = nil
        await parent?.close()
    }

    func openDirectTCPIP(targetHost: String, targetPort: Int) async throws -> Channel {
        guard let channel else { throw SSHCoreError.connectionLost }
        return try await openDirectTCPIPChannel(
            targetHost: targetHost,
            targetPort: targetPort,
            originatorAddress: channel.localAddress
        ).get()
    }

    func openDirectTCPIPChannel(
        targetHost: String,
        targetPort: Int,
        originatorAddress: SocketAddress?
    ) -> EventLoopFuture<Channel> {
        guard let channel else {
            return group.next().makeFailedFuture(SSHCoreError.connectionLost)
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
                return childChannel.eventLoop.makeSucceededFuture(())
            }
            return promise.futureResult
        }
    }

    func sendTCPForwardRequest(host: String, port: Int) async throws -> Int? {
        guard let channel else { throw SSHCoreError.connectionLost }
        let response = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int?, Error>) in
            channel.pipeline.handler(type: NIOSSHHandler.self).whenComplete { result in
                switch result {
                case .failure(let error):
                    continuation.resume(throwing: error)
                case .success(let handler):
                    let promise = channel.eventLoop.makePromise(of: GlobalRequest.TCPForwardingResponse?.self)
                    handler.sendTCPForwardingRequest(.listen(host: host, port: port), promise: promise)
                    promise.futureResult.whenComplete { result in
                        continuation.resume(with: result.map { response in
                            response?.boundPort
                        })
                    }
                }
            }
        }

        return response
    }

    func cancelTCPForwardRequest(host: String, port: Int) async throws {
        guard let channel else { throw SSHCoreError.connectionLost }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            channel.pipeline.handler(type: NIOSSHHandler.self).whenComplete { result in
                switch result {
                case .failure(let error):
                    continuation.resume(throwing: error)
                case .success(let handler):
                    let promise = channel.eventLoop.makePromise(of: GlobalRequest.TCPForwardingResponse?.self)
                    handler.sendTCPForwardingRequest(.cancel(host: host, port: port), promise: promise)
                    promise.futureResult.whenComplete { result in
                        continuation.resume(with: result.map { _ in () })
                    }
                }
            }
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
            return ClientBootstrap(group: child.eventLoop)
                .connect(host: target.host, port: target.port)
                .flatMap { local in
                    let (sshSide, localSide) = GlueHandler.matchedPair()
                    return child.pipeline.addHandlers([SSHWrapperHandler(), sshSide]).flatMap {
                        local.pipeline.addHandler(localSide)
                    }
                }
        case .authAgent:
            guard forwardAgent, let agentProvider else {
                return child.eventLoop.makeFailedFuture(SSHCoreError.invalidChannel)
            }
            do {
                try child.pipeline.syncOperations.addHandler(SSHWrapperHandler())
                try child.pipeline.syncOperations.addHandler(AgentServerHandler(provider: agentProvider))
                return child.eventLoop.makeSucceededFuture(())
            } catch {
                return child.eventLoop.makeFailedFuture(error)
            }
        default:
            return child.eventLoop.makeSucceededFuture(())
        }
    }
}

enum SSHCoreError: LocalizedError {
    case timeout
    case invalidChannel
    case connectionLost
    case unsupportedFeature

    var errorDescription: String? {
        switch self {
        case .timeout:
            return "SSH operation timed out."
        case .invalidChannel:
            return "SSH channel type mismatch."
        case .connectionLost:
            return "SSH connection lost."
        case .unsupportedFeature:
            return "This SSH feature is not supported yet."
        }
    }
}

private final class HostKeyValidationDelegate: NIOSSHClientServerAuthenticationDelegate {
    private let host: SSHHost
    private let validator: SSHHostKeyValidating?

    init(host: SSHHost, validator: SSHHostKeyValidating?) {
        self.host = host
        self.validator = validator
        NSLog("SSH: HostKeyValidationDelegate initialized")
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        NSLog("SSH: validateHostKey called")
        guard let validator else {
            NSLog("SSH: No validator, auto-accepting host key")
            validationCompletePromise.succeed(())
            return
        }

        NSLog("SSH: Asking validator to validate host key...")
        let eventLoop = validationCompletePromise.futureResult.eventLoop
        Task {
            do {
                try await validator.validate(host: host, key: hostKey)
                NSLog("SSH: Host key validation SUCCEEDED")
                eventLoop.execute {
                    validationCompletePromise.succeed(())
                }
            } catch {
                NSLog("SSH: Host key validation FAILED: \(error)")
                eventLoop.execute {
                    validationCompletePromise.fail(error)
                }
            }
        }
    }
}

private final class PasswordAuthDelegate: NIOSSHClientUserAuthenticationDelegate {
    private let offer: NIOSSHUserAuthenticationOffer

    init(offer: NIOSSHUserAuthenticationOffer) {
        self.offer = offer
        NSLog("SSH: PasswordAuthDelegate initialized for user: \(offer.username)")
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        NSLog("SSH: nextAuthenticationType called, available: \(availableMethods)")
        nextChallengePromise.futureResult.eventLoop.execute { [offer] in
            NSLog("SSH: Offering password auth for \(offer.username)")
            nextChallengePromise.succeed(offer)
        }
    }
}

private final class KeyAuthDelegate: NIOSSHClientUserAuthenticationDelegate {
    private let offers: [NIOSSHUserAuthenticationOffer]
    private var index = 0

    init(offers: [NIOSSHUserAuthenticationOffer]) {
        self.offers = offers
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        nextChallengePromise.futureResult.eventLoop.execute {
            guard availableMethods.contains(.publicKey),
                  self.index < self.offers.count else {
                nextChallengePromise.succeed(nil)
                return
            }
            let offer = self.offers[self.index]
            self.index += 1
            nextChallengePromise.succeed(offer)
        }
    }
}

private final class NoAuthDelegate: NIOSSHClientUserAuthenticationDelegate {
    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        nextChallengePromise.futureResult.eventLoop.execute {
            nextChallengePromise.succeed(nil)
        }
    }
}

private func makeAuthDelegate(for host: SSHHost, auth: SSHAuthentication) -> NIOSSHClientUserAuthenticationDelegate {
    switch auth {
    case .password(let password):
        let offer = NIOSSHUserAuthenticationOffer(
            username: host.username,
            serviceName: "ssh-connection",
            offer: .password(.init(password: password))
        )
        return PasswordAuthDelegate(offer: offer)
    case .keys(let materials):
        let offers = materials.flatMap { material -> [NIOSSHUserAuthenticationOffer] in
            let privateKeys: [NIOSSHPrivateKey]
            if let override = material.privateKey {
                privateKeys = [override]
            } else if let keyData = material.keyData {
                privateKeys = (try? OpenSSHPrivateKeyParser.parseKeyVariants(keyData, passphrase: material.passphrase)) ?? []
            } else {
                privateKeys = []
            }

            guard !privateKeys.isEmpty else {
                return []
            }

            if let certifiedKey = material.certifiedKey {
                return privateKeys.map {
                    NIOSSHUserAuthenticationOffer(
                        username: host.username,
                        serviceName: "ssh-connection",
                        offer: .privateKey(.init(privateKey: $0, certifiedKey: certifiedKey))
                    )
                }
            }

            return privateKeys.map {
                NIOSSHUserAuthenticationOffer(
                    username: host.username,
                    serviceName: "ssh-connection",
                    offer: .privateKey(.init(privateKey: $0))
                )
            }
        }
        if offers.isEmpty {
            return NoAuthDelegate()
        }
        return KeyAuthDelegate(offers: offers)
    case .none:
        return NoAuthDelegate()
    }
}

/// Simple box to pass a promise out of the channel initializer
private final class AuthPromiseBox: @unchecked Sendable {
    var promise: EventLoopPromise<Void>?
}

/// Handler that waits for UserAuthSuccessEvent to signal authentication completion
private final class AuthCompletionHandler: ChannelInboundHandler {
    typealias InboundIn = Any

    private let promise: EventLoopPromise<Void>
    private var completed = false

    init(promise: EventLoopPromise<Void>) {
        self.promise = promise
        NSLog("SSH: AuthCompletionHandler initialized")
    }

    func handlerAdded(context: ChannelHandlerContext) {
        NSLog("SSH: AuthCompletionHandler added to pipeline")
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        NSLog("SSH: AuthCompletionHandler received event: \(type(of: event))")
        if event is UserAuthSuccessEvent {
            NSLog("SSH: Got UserAuthSuccessEvent! Auth completed.")
            guard !completed else { return }
            completed = true
            promise.succeed(())
            // Remove ourselves from the pipeline - we're done
            context.pipeline.removeHandler(context: context, promise: nil)
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        NSLog("SSH: AuthCompletionHandler error: \(error)")
        guard !completed else {
            context.fireErrorCaught(error)
            return
        }
        completed = true
        promise.fail(error)
        context.fireErrorCaught(error)
    }

    func channelInactive(context: ChannelHandlerContext) {
        NSLog("SSH: AuthCompletionHandler channelInactive, completed=\(completed)")
        guard !completed else {
            context.fireChannelInactive()
            return
        }
        completed = true
        promise.fail(SSHCoreError.connectionLost)
        context.fireChannelInactive()
    }
}

private final class ShellChannelHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let output: AsyncStream<[UInt8]>.Continuation
    private let terminal: String
    private let initialColumns: Int
    private let initialRows: Int
    private var sentRequests = false

    init(output: AsyncStream<[UInt8]>.Continuation, terminal: String, initialColumns: Int, initialRows: Int) {
        self.output = output
        self.terminal = terminal
        self.initialColumns = initialColumns
        self.initialRows = initialRows
    }

    func channelActive(context: ChannelHandlerContext) {
        guard !sentRequests else { return }
        sentRequests = true

        let ptyRequest = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: false,
            term: terminal,
            terminalCharacterWidth: initialColumns,
            terminalRowHeight: initialRows,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: SSHTerminalModes([:])
        )
        context.triggerUserOutboundEvent(ptyRequest, promise: nil)
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: false), promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = unwrapInboundIn(data)
        switch channelData.data {
        case .byteBuffer(var buffer):
            if let bytes = buffer.readBytes(length: buffer.readableBytes) {
                output.yield(bytes)
            }
        default:
            break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        output.finish()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        output.finish()
        context.close(promise: nil)
    }
}
