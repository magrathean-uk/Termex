import Foundation
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH

actor SSHClient {
    static let shared = SSHClient()
    
    private init() {}
    
    private struct ServerID: Hashable {
        let host: String
        let port: Int
        let username: String
        
        init(_ config: HostConfig) {
            host = config.hostname
            port = config.port
            username = config.username
        }
    }
    
    final class ActiveConnection: @unchecked Sendable {
        let hostConfig: HostConfig
        let group: MultiThreadedEventLoopGroup
        let agent: SSHAgent?
        var channel: Channel?
        var connectionTask: Task<Channel, Error>?
        var forwardingRules: [PortForwardRule] = []
        
        init(hostConfig: HostConfig) {
            self.hostConfig = hostConfig
            self.group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
            self.agent = makeAgent(for: hostConfig)
        }
        
        func close() async {
            if let channel {
                await withCheckedContinuation { continuation in
                    channel.close().whenComplete { _ in
                        continuation.resume()
                    }
                }
                self.channel = nil
            }

            await withCheckedContinuation { continuation in
                group.shutdownGracefully { _ in
                    continuation.resume()
                }
            }
        }
    }
    
    private var connections: [ServerID: ActiveConnection] = [:]
    
    // MARK: - Public API
    
    func execute(
        on server: HostConfig,
        command: SSHCommand,
        timeout: TimeInterval = 10
    ) async throws -> String {
        return try await execute(on: server, rawCommand: command.raw, timeout: timeout)
    }
    
    func execute(
        on server: HostConfig,
        rawCommand: String,
        timeout: TimeInterval = 10
    ) async throws -> String {
        let connection = try await resolveConnection(for: server)
        return try await run(command: rawCommand, using: connection, timeout: timeout)
    }
    
    func startShell(on server: HostConfig) async throws -> TerminalShellSession {
        let connection = try await resolveConnection(for: server)
        return try await openShellSession(using: connection, host: server)
    }

    func testConnection(on server: HostConfig, timeout: TimeInterval = 10) async throws {
        do {
            try await withTimeout(seconds: timeout) {
                let connection = try await self.resolveConnection(for: server)
                let session = try await self.openShellSession(using: connection, host: server)
                await session.close()
            }
        } catch {
            await disconnect(server: server)
            throw error
        }
        await disconnect(server: server)
    }

    func startForwarding(on server: HostConfig) async throws -> PortForwardingSession {
        let connection = try await resolveConnection(for: server)
        connection.forwardingRules = server.portForwardRules
        let session = PortForwardingSession(server: server, connection: connection)
        try await session.start()
        return session
    }
    
    func disconnect(server: HostConfig) async {
        let id = ServerID(server)
        if let connection = connections.removeValue(forKey: id) {
            await connection.close()
        }
    }
    
    // MARK: - Connection Management

    private func withTimeout<T>(
        seconds: TimeInterval,
        operation: @escaping () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                let delay = UInt64(max(seconds, 0) * 1_000_000_000)
                try await Task.sleep(nanoseconds: delay)
                throw SSHError.timeout
            }
            guard let result = try await group.next() else {
                throw SSHError.timeout
            }
            group.cancelAll()
            return result
        }
    }
    
    private func resolveConnection(for server: HostConfig) async throws -> ActiveConnection {
        let id = ServerID(server)
        let connection: ActiveConnection
        
        if let existing = connections[id] {
            connection = existing
        } else {
            connection = ActiveConnection(hostConfig: server)
            connections[id] = connection
        }
        
        // Return existing channel if active
        if let channel = connection.channel, channel.isActive {
            return connection
        }
        
        // If a connection attempt is already in progress, await it
        if let task = connection.connectionTask {
            do {
                let _ = try await task.value
                return connection
            } catch {
                // If previous attempt failed, clear task and retry below
                connection.connectionTask = nil
            }
        }
        
        // Start new connection task
        let task = Task<Channel, Error> {
            return try await performConnect(to: server, connection: connection)
        }
        
        connection.connectionTask = task
        
        do {
            let channel = try await task.value
            connection.channel = channel
            connection.connectionTask = nil
            return connection
        } catch {
            connection.connectionTask = nil
            await connection.close()
            connections.removeValue(forKey: id)
            throw error
        }
    }
    
    @preconcurrency
    private func performConnect(to server: HostConfig, connection: ActiveConnection) async throws -> Channel {
        return try await withCheckedThrowingContinuation { continuation in
            let bootstrap = ClientBootstrap(group: connection.group)
                .connectTimeout(.seconds(30))
                .channelInitializer { channel in
                    let authDelegate: NIOSSHClientUserAuthenticationDelegate
                    do {
                        authDelegate = try Self.createAuthDelegate(for: server)
                    } catch {
                        return channel.eventLoop.makeFailedFuture(error)
                    }
                    
                    let serverAuth = HostKeyVerificationDelegate(
                        hostname: server.hostname,
                        port: server.port
                    )
                    
                    let handler = NIOSSHHandler(
                        role: .client(.init(userAuthDelegate: authDelegate, serverAuthDelegate: serverAuth)),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: { childChannel, channelType in
                            self.configureInboundChildChannel(
                                childChannel,
                                channelType: channelType,
                                connection: connection
                            )
                        }
                    )
                    do {
                        try channel.pipeline.syncOperations.addHandler(handler)
                        return channel.eventLoop.makeSucceededFuture(())
                    } catch {
                        return channel.eventLoop.makeFailedFuture(error)
                    }
                }
            
            bootstrap.connect(host: server.hostname, port: server.port).whenComplete { result in
                switch result {
                case .success(let channel):
                    continuation.resume(returning: channel)
                case .failure(let error):
                    continuation.resume(throwing: SSHError.connectionFailed(describeConnectionError(error)))
                }
            }
        }
    }
    
    // MARK: - Command Execution
    
    private func run(command: String, using connection: ActiveConnection, timeout: TimeInterval) async throws -> String {
        guard let channel = connection.channel, channel.isActive else {
            throw SSHError.connectionFailed("Connection lost")
        }
        
        return try await withCheckedThrowingContinuation { continuation in
            let promise = channel.eventLoop.makePromise(of: String.self)
            
            // Timeout handling
            let timeoutTask = channel.eventLoop.scheduleTask(in: .seconds(Int64(timeout))) {
                promise.fail(SSHError.timeout)
            }
            
            promise.futureResult.whenComplete { result in
                timeoutTask.cancel()
                switch result {
                case .success(let output):
                    continuation.resume(returning: output)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
            
            channel.pipeline.handler(type: NIOSSHHandler.self).flatMap { sshHandler in
                let childPromise = channel.eventLoop.makePromise(of: Channel.self)
                sshHandler.createChannel(childPromise, channelType: .session) { childChannel, channelType in
                    guard case .session = channelType else {
                        return childChannel.eventLoop.makeFailedFuture(SSHError.commandFailed("Invalid channel type"))
                    }
                    return childChannel.pipeline.addHandlers([
                        SSHSessionCommandHandler(
                            command: command,
                            resultPromise: promise,
                            shouldRequestAgentForwarding: connection.agent != nil
                        ),
                        SSHSessionErrorHandler(resultPromise: promise)
                    ])
                }
                return childPromise.futureResult
            }.whenFailure { error in
                promise.fail(error)
            }
        }
    }
    
    private func openShellSession(using connection: ActiveConnection, host: HostConfig) async throws -> TerminalShellSession {
        guard let rootChannel = connection.channel, rootChannel.isActive else {
            throw SSHError.connectionFailed("No active connection")
        }
        
        return try await withCheckedThrowingContinuation { continuation in
            let (stream, cont) = AsyncStream<[UInt8]>.makeStream()
            
            rootChannel.pipeline.handler(type: NIOSSHHandler.self).whenComplete { handlerResult in
                switch handlerResult {
                case .failure(let error):
                    cont.finish()
                    continuation.resume(throwing: error)
                case .success(let sshHandler):
                    let childPromise = rootChannel.eventLoop.makePromise(of: Channel.self)
                    sshHandler.createChannel(childPromise, channelType: .session) { childChannel, channelType in
                        guard case .session = channelType else {
                            return childChannel.eventLoop.makeFailedFuture(SSHError.commandFailed("Invalid channel type"))
                        }
                        
                        let ptyReq = SSHChannelRequestEvent.PseudoTerminalRequest(
                            wantReply: false,
                            term: "xterm-256color",
                            terminalCharacterWidth: 80,
                            terminalRowHeight: 24,
                            terminalPixelWidth: 0,
                            terminalPixelHeight: 0,
                            terminalModes: SSHTerminalModes([:])
                        )
                        
                        childChannel.triggerUserOutboundEvent(ptyReq, promise: nil)
                        if connection.agent != nil {
                            childChannel.triggerUserOutboundEvent(
                                SSHChannelRequestEvent.AgentForwardingRequest(wantReply: false),
                                promise: nil
                            )
                        }
                        childChannel.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: false), promise: nil)
                        
                        return childChannel.pipeline.addHandler(TerminalInboundHandler(continuation: cont))
                    }
                    
                    childPromise.futureResult.whenComplete { result in
                        switch result {
                        case .success(let child):
                            let session = TerminalShellSession(channel: child, output: stream, continuation: cont)
                            continuation.resume(returning: session)
                        case .failure(let error):
                            cont.finish()
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
        }
    }

    nonisolated private func configureInboundChildChannel(
        _ channel: Channel,
        channelType: SSHChannelType,
        connection: ActiveConnection
    ) -> EventLoopFuture<Void> {
        switch channelType {
        case .forwardedTCPIP(let forwarded):
            guard let rule = connection.forwardingRules.first(where: { rule in
                guard rule.kind == .remote else { return false }
                if rule.bindPort != forwarded.listeningPort { return false }
                if rule.bindAddress == "0.0.0.0" || rule.bindAddress == "::" { return true }
                return rule.bindAddress == forwarded.listeningHost
            }) else {
                return channel.eventLoop.makeFailedFuture(SSHError.commandFailed("No matching remote forwarding rule"))
            }

            let bootstrap = ClientBootstrap(group: channel.eventLoop)
                .channelInitializer { localChannel in
                    localChannel.eventLoop.makeCompletedFuture {
                        let (ours, theirs) = GlueHandler.matchedPair()
                        let localSync = localChannel.pipeline.syncOperations
                        try localSync.addHandler(theirs)
                        try localSync.addHandler(ErrorHandler())

                        let sshSync = channel.pipeline.syncOperations
                        try sshSync.addHandler(SSHWrapperHandler())
                        try sshSync.addHandler(ours)
                        try sshSync.addHandler(ErrorHandler())
                    }
                }

            return bootstrap.connect(host: rule.targetHost, port: rule.targetPort).map { _ in }
        case .authAgent:
            guard connection.hostConfig.agentForwardingEnabled,
                  let agent = connection.agent else {
                return channel.close(mode: .all)
            }
            do {
                try channel.pipeline.syncOperations.addHandler(SSHAgentForwardingHandler(agent: agent))
                return channel.eventLoop.makeSucceededFuture(())
            } catch {
                return channel.eventLoop.makeFailedFuture(error)
            }
        default:
            return channel.eventLoop.makeSucceededFuture(())
        }
    }
    // MARK: - Auth Helpers
    
    private static func createAuthDelegate(for host: HostConfig) throws -> NIOSSHClientUserAuthenticationDelegate {
        switch host.authMethod {
        case .password(let id):
            guard let pwdData = KeychainHelper.read(id: id),
                  let pwd = String(data: pwdData, encoding: .utf8) else {
                throw SSHError.connectionFailed("Password not found in Keychain")
            }
            return SSHAuthDelegate(
                offer: NIOSSHUserAuthenticationOffer(
                    username: host.username,
                    serviceName: "ssh-connection",
                    offer: .password(.init(password: pwd))
                )
            )
        case .keyFile(let path, let passphraseID):
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let passphrase = try readPassphrase(id: passphraseID)
            return try delegateForKeyData(data, username: host.username, passphrase: passphrase)
        case .keyData(let id, let passphraseID):
            guard let keyData = KeychainHelper.read(id: id) else {
                 throw SSHError.connectionFailed("SSH Key not found in Keychain")
            }
            let passphrase = try readPassphrase(id: passphraseID)
            return try delegateForKeyData(keyData, username: host.username, passphrase: passphrase)
        case .agent(let ids):
            guard let first = ids.first, let keyData = KeychainHelper.read(id: first) else {
                throw SSHError.connectionFailed("Agent key not found in Keychain")
            }
            return try delegateForKeyData(keyData, username: host.username, passphrase: nil)
        case .none:
            throw SSHError.connectionFailed("No authentication configured")
        }
    }
    
    private static func delegateForKeyData(
        _ data: Data,
        username: String,
        passphrase: String?
    ) throws -> NIOSSHClientUserAuthenticationDelegate {
        guard let pem = String(data: data, encoding: .utf8) else {
            throw SSHError.connectionFailed("SSH key must be UTF-8 PEM data.")
        }
        let privateKey = try parsePrivateKey(from: pem, passphrase: passphrase)
        let privateOffer = NIOSSHUserAuthenticationOffer.Offer.PrivateKey(privateKey: privateKey)
        let offer = NIOSSHUserAuthenticationOffer(
            username: username,
            serviceName: "ssh-connection",
            offer: .privateKey(privateOffer)
        )
        return SSHAuthDelegate(offer: offer)
    }

    private static func readPassphrase(id: String?) throws -> String? {
        guard let id else { return nil }
        guard let data = KeychainHelper.read(id: id),
              let passphrase = String(data: data, encoding: .utf8) else {
            throw SSHError.connectionFailed("Passphrase not found in Keychain")
        }
        return passphrase
    }
}

// MARK: - Private Helpers

private func describeConnectionError(_ error: Error) -> String {
    if let sshError = error as? SSHError {
        return sshError.localizedDescription
    }
    if let nioError = error as? NIOSSHError {
        return String(describing: nioError)
    }
    if let channelError = error as? ChannelError {
        return String(describing: channelError)
    }
    if let ioError = error as? IOError {
        return ioError.localizedDescription
    }
    if let posixError = error as? POSIXError {
        return posixError.localizedDescription
    }
    return error.localizedDescription
}

private func makeAgent(for host: HostConfig) -> SSHAgent? {
    guard host.agentForwardingEnabled else { return nil }
    let configuredIDs = SettingsDefaults.agentForwardingKeyIDs.filter { !$0.isEmpty }
    if !configuredIDs.isEmpty {
        let agent = SSHAgent(keychainIDs: configuredIDs)
        return agent.identities().isEmpty ? nil : agent
    }

    let fallbackIDs = agentKeyIDs(for: host)
    if !fallbackIDs.isEmpty {
        let agent = SSHAgent(keychainIDs: fallbackIDs)
        if !agent.identities().isEmpty {
            return agent
        }
    }

    let fallbackKeyData = agentKeyData(for: host)
    guard !fallbackKeyData.isEmpty else { return nil }
    let agent = SSHAgent(keyData: fallbackKeyData)
    return agent.identities().isEmpty ? nil : agent
}

private func agentKeyIDs(for host: HostConfig) -> [String] {
    switch host.authMethod {
    case .agent(let ids):
        return ids
    case .keyData(let id, let passphraseID):
        guard passphraseID == nil else { return [] }
        return [id]
    default:
        return []
    }
}

private func agentKeyData(for host: HostConfig) -> [Data] {
    switch host.authMethod {
    case .keyFile(let path, let passphraseID):
        guard passphraseID == nil else { return [] }
        return (try? Data(contentsOf: URL(fileURLWithPath: path))).map { [$0] } ?? []
    default:
        return []
    }
}

// MARK: - Delegates & Handlers (Private to File)

private final class HostKeyVerificationDelegate: NIOSSHClientServerAuthenticationDelegate {
    private let hostname: String
    private let port: Int

    init(hostname: String, port: Int) {
        self.hostname = hostname
        self.port = port
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let eventLoop = validationCompletePromise.futureResult.eventLoop
        Task {
            do {
                try await KnownHostsStore.shared.validate(
                    hostname: hostname,
                    port: port,
                    publicKey: hostKey
                )
                eventLoop.execute {
                    validationCompletePromise.succeed(())
                }
            } catch {
                eventLoop.execute {
                    validationCompletePromise.fail(error)
                }
            }
        }
    }
}

private final class SSHAuthDelegate: NIOSSHClientUserAuthenticationDelegate {
    let offer: NIOSSHUserAuthenticationOffer

    init(offer: NIOSSHUserAuthenticationOffer) {
        self.offer = offer
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods, nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        nextChallengePromise.futureResult.eventLoop.execute { [offer] in
            nextChallengePromise.succeed(offer)
        }
    }
}

private final class SSHSessionCommandHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let command: String
    private let resultPromise: EventLoopPromise<String>
    private let shouldRequestAgentForwarding: Bool
    private var output = ""
    private var exitStatus: Int?
    private var completed = false

    init(command: String, resultPromise: EventLoopPromise<String>, shouldRequestAgentForwarding: Bool) {
        self.command = command
        self.resultPromise = resultPromise
        self.shouldRequestAgentForwarding = shouldRequestAgentForwarding
    }

    func channelActive(context: ChannelHandlerContext) {
        if shouldRequestAgentForwarding {
            context.triggerUserOutboundEvent(
                SSHChannelRequestEvent.AgentForwardingRequest(wantReply: false),
                promise: nil
            )
        }
        let exec = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
        context.triggerUserOutboundEvent(exec, promise: nil)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let exit = event as? SSHChannelRequestEvent.ExitStatus {
            exitStatus = Int(exit.exitStatus)
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = self.unwrapInboundIn(data)
        switch channelData.data {
        case .byteBuffer(var buffer):
            if let string = buffer.readString(length: buffer.readableBytes) {
                output += string
            }
        default:
            break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        guard let status = exitStatus else {
            complete(.failure(SSHError.connectionFailed("Session closed before receiving exit status")))
            context.fireChannelInactive()
            return
        }

        if status == 0 {
            complete(.success(output))
        } else {
            complete(.failure(SSHError.commandFailed("Exit \(status): \(output)")))
        }
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        complete(.failure(error))
        context.close(promise: nil)
    }

    private func complete(_ result: Result<String, Error>) {
        guard !completed else { return }
        completed = true
        switch result {
        case .success(let value):
            resultPromise.succeed(value)
        case .failure(let error):
            if let sshError = error as? SSHError {
                resultPromise.fail(sshError)
            } else {
                resultPromise.fail(SSHError.connectionFailed(describeConnectionError(error)))
            }
        }
    }
}

private final class SSHSessionErrorHandler: ChannelInboundHandler {
    typealias InboundIn = NIOAny
    private let promise: EventLoopPromise<String>

    init(resultPromise: EventLoopPromise<String>) {
        self.promise = resultPromise
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if let sshError = error as? SSHError {
            promise.fail(sshError)
        } else {
            promise.fail(SSHError.connectionFailed(describeConnectionError(error)))
        }
        context.close(promise: nil)
    }
}
