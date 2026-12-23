import AgentKit
import Foundation
import SSHCore
import TerminalKit

protocol TerminalTransportSession: Sendable {
    var output: AsyncStream<[UInt8]> { get }
    var bannerMessage: String? { get }
    /// How the remote side ended, known once `output` has finished. nil: this transport cannot tell.
    var end: SSHShellEnd? { get }
    /// The server would not run the command of the context, so this is a login shell
    /// and the command has to be typed.
    var needsTypedCommand: Bool { get }

    func send(_ data: Data) async throws
    func send(_ text: String) async throws
    func resize(columns: Int, rows: Int, pixelWidth: Int, pixelHeight: Int)
    func close() async
    /// Asks the transport whether the peer still answers, without needing any
    /// terminal output. nil: this transport has no probe of its own (local
    /// shells cannot be interrupted; Mosh keeps its own state).
    func checkConnectionLiveness() async -> Bool?
}

extension TerminalTransportSession {
    var end: SSHShellEnd? { nil }
    var needsTypedCommand: Bool { false }

    func checkConnectionLiveness() async -> Bool? { nil }

    func send(_ text: String) async throws {
        try await send(Data(text.utf8))
    }
}

struct TerminalTransportSize: Equatable, Sendable {
    var columns: Int
    var rows: Int
}

struct TerminalRuntimeSettings: Equatable, Sendable {
    var terminalType: String
    var textEncoding: TerminalTextEncoding
    var mouseReporting: Bool
    var optionAsMeta: Bool
    var deleteSendsBackspace: Bool
    var forceLineMode: Bool
    var allowClipboardWriting: Bool
    var closeOnDisconnect: Bool
    var sshfpCheck: Bool
    var agentForwarding: Bool
    var keepAliveInterval: TimeInterval?

    init(
        terminalType: String = "xterm-256color",
        textEncoding: TerminalTextEncoding = .utf8,
        mouseReporting: Bool = true,
        optionAsMeta: Bool = true,
        deleteSendsBackspace: Bool = false,
        forceLineMode: Bool = false,
        allowClipboardWriting: Bool = true,
        closeOnDisconnect: Bool = false,
        sshfpCheck: Bool = false,
        agentForwarding: Bool = false,
        keepAliveInterval: TimeInterval? = nil
    ) {
        self.terminalType = terminalType
        self.textEncoding = textEncoding
        self.mouseReporting = mouseReporting
        self.optionAsMeta = optionAsMeta
        self.deleteSendsBackspace = deleteSendsBackspace
        self.forceLineMode = forceLineMode
        self.allowClipboardWriting = allowClipboardWriting
        self.closeOnDisconnect = closeOnDisconnect
        self.sshfpCheck = sshfpCheck
        self.agentForwarding = agentForwarding
        self.keepAliveInterval = keepAliveInterval
    }
}

enum TerminalRuntimeSettingsResolver {
    static func resolve(
        server: ServerSnapshot,
        settings: AppSettingsValues?,
        keepAliveInterval: TimeInterval?
    ) -> TerminalRuntimeSettings {
        let defaults = settings ?? .defaults
        let terminalType = server.terminalTypeOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultTerminalType = defaults.defaultTerminalType.trimmingCharacters(in: .whitespacesAndNewlines)

        return TerminalRuntimeSettings(
            terminalType: terminalType?.isEmpty == false
                ? terminalType!
                : (defaultTerminalType.isEmpty ? "xterm-256color" : defaultTerminalType),
            textEncoding: server.textEncoding ?? defaults.defaultTerminalTextEncoding,
            mouseReporting: server.mouseReportingOverride ?? defaults.defaultMouseReporting,
            optionAsMeta: server.optionAsMetaOverride ?? defaults.defaultOptionAsMeta,
            deleteSendsBackspace: server.deleteSendsBackspaceOverride ?? defaults.defaultDeleteSendsBackspace,
            forceLineMode: server.forceLineModeOverride ?? defaults.defaultForceLineMode,
            allowClipboardWriting: server.allowClipboardWritingOverride ?? defaults.defaultAllowClipboardWriting,
            closeOnDisconnect: server.closeOnDisconnectOverride ?? defaults.defaultCloseOnDisconnect,
            sshfpCheck: server.sshfpCheckOverride ?? defaults.defaultSSHFPCheck,
            agentForwarding: server.agentForwardingOverride ?? defaults.defaultAgentForwarding,
            keepAliveInterval: keepAliveInterval
        )
    }
}

struct TerminalTransportContext: Sendable {
    var server: ServerSnapshot
    var connectionPlan: ConnectionPlan?
    var terminalSize: TerminalTransportSize
    var timeouts: SSHConnectionTimeouts
    var runtimeSettings: TerminalRuntimeSettings
    /// Runs on the terminal in place of the login shell. One line, valid in every login shell.
    var command: String?

    init(
        server: ServerSnapshot,
        connectionPlan: ConnectionPlan?,
        terminalSize: TerminalTransportSize,
        timeouts: SSHConnectionTimeouts = .default,
        runtimeSettings: TerminalRuntimeSettings = TerminalRuntimeSettings(),
        command: String? = nil
    ) {
        self.server = server
        self.connectionPlan = connectionPlan
        self.terminalSize = terminalSize
        self.timeouts = timeouts
        self.runtimeSettings = runtimeSettings
        self.command = command
    }
}

protocol TerminalTransportDriver: Sendable {
    var kind: ConnectionTransport { get }

    func open(
        context: TerminalTransportContext,
        progress: (@Sendable (SSHConnectionProgress) -> Void)?
    ) async throws -> TerminalTransportSession
}

struct AnyTerminalTransportDriver: TerminalTransportDriver {
    let kind: ConnectionTransport
    private let openBody: @Sendable (
        TerminalTransportContext,
        (@Sendable (SSHConnectionProgress) -> Void)?
    ) async throws -> TerminalTransportSession

    init<D: TerminalTransportDriver>(_ driver: D) {
        kind = driver.kind
        openBody = driver.open
    }

    func open(
        context: TerminalTransportContext,
        progress: (@Sendable (SSHConnectionProgress) -> Void)?
    ) async throws -> TerminalTransportSession {
        try await openBody(context, progress)
    }
}

struct TerminalTransportRegistry: Sendable {
    private let sshDriver: AnyTerminalTransportDriver
    private let localDriver: AnyTerminalTransportDriver
    private let moshDriver: AnyTerminalTransportDriver
    private let eternalTerminalDriver: AnyTerminalTransportDriver

    init(
        sshTransport: SSHTransportAdapter,
        localRootURL: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    ) {
        sshDriver = AnyTerminalTransportDriver(SSHTerminalTransportDriver(transport: sshTransport))
        localDriver = AnyTerminalTransportDriver(LocalTerminalTransportDriver(rootURL: localRootURL))
        moshDriver = AnyTerminalTransportDriver(
            MoshTerminalTransportDriver(clientCoreFactory: MoshClientCoreProviderFactory.makeFactory())
        )
        eternalTerminalDriver = AnyTerminalTransportDriver(EternalTerminalTransportDriver())
    }

    init(
        sshDriver: AnyTerminalTransportDriver,
        localDriver: AnyTerminalTransportDriver? = nil,
        moshDriver: AnyTerminalTransportDriver? = nil,
        eternalTerminalDriver: AnyTerminalTransportDriver? = nil,
        localRootURL: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    ) {
        self.sshDriver = sshDriver
        self.localDriver = localDriver ?? AnyTerminalTransportDriver(LocalTerminalTransportDriver(rootURL: localRootURL))
        self.moshDriver = moshDriver ?? AnyTerminalTransportDriver(
            MoshTerminalTransportDriver(clientCoreFactory: MoshClientCoreProviderFactory.makeFactory())
        )
        self.eternalTerminalDriver = eternalTerminalDriver ?? AnyTerminalTransportDriver(EternalTerminalTransportDriver())
    }

    func transport(for server: ServerProfile) -> AnyTerminalTransportDriver {
        switch server.connectionTransport {
        case .ssh:
            return sshDriver
        case .local:
            return localDriver
        case .mosh:
            return moshDriver
        case .eternalTerminal:
            return eternalTerminalDriver
        }
    }
}

enum TerminalTransportError: LocalizedError {
    case missingConnectionPlan(ConnectionTransport)

    var errorDescription: String? {
        switch self {
        case .missingConnectionPlan(let transport):
            return "\(transport.displayName) needs a resolved SSH connection plan before opening."
        }
    }
}

struct SSHTerminalTransportDriver: TerminalTransportDriver {
    let kind: ConnectionTransport = .ssh
    var transport: SSHTransportAdapter

    func open(
        context: TerminalTransportContext,
        progress: (@Sendable (SSHConnectionProgress) -> Void)?
    ) async throws -> TerminalTransportSession {
        guard let plan = context.connectionPlan else {
            throw TerminalTransportError.missingConnectionPlan(kind)
        }

        guard let command = context.command else {
            return SSHTerminalTransportSession(
                try await openShell(plan: plan, context: context, command: nil, progress: progress)
            )
        }
        do {
            return SSHTerminalTransportSession(
                try await openShell(plan: plan, context: context, command: command, progress: progress)
            )
        } catch let refusal as SSHRequestRefusedError {
            Log.sshInfo(
                "The server did not run a command on the terminal (\(refusal.localizedDescription)) Opening a shell to type it into.",
                serverID: context.server.id
            )
            return SSHTerminalTransportSession(
                try await openShell(plan: plan, context: context, command: nil, progress: progress),
                needsTypedCommand: true
            )
        }
    }

    private func openShell(
        plan: ConnectionPlan,
        context: TerminalTransportContext,
        command: String?,
        progress: (@Sendable (SSHConnectionProgress) -> Void)?
    ) async throws -> SSHShellSession {
        try await transport.openShell(
            plan.host,
            plan.auth,
            plan.proxyHops,
            plan.forwardAgent,
            plan.agentProvider,
            context.timeouts,
            plan.keepAliveInterval,
            context.terminalSize.columns,
            context.terminalSize.rows,
            command,
            progress
        )
    }
}

final class SSHTerminalTransportSession: TerminalTransportSession, @unchecked Sendable {
    /// The pooled SSH shell; disconnect hands it back so only its own lease is released.
    let shell: SSHShellSession
    let needsTypedCommand: Bool

    init(_ shell: SSHShellSession, needsTypedCommand: Bool = false) {
        self.shell = shell
        self.needsTypedCommand = needsTypedCommand
    }

    var end: SSHShellEnd? {
        shell.end
    }

    var output: AsyncStream<[UInt8]> {
        shell.output
    }

    var bannerMessage: String? {
        shell.bannerMessage
    }

    func send(_ data: Data) async throws {
        try await shell.send(data)
    }

    func send(_ text: String) async throws {
        try await shell.send(text)
    }

    func resize(columns: Int, rows: Int, pixelWidth: Int, pixelHeight: Int) {
        shell.resize(columns: columns, rows: rows, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
    }

    func close() async {
        await shell.close()
    }

    func checkConnectionLiveness() async -> Bool? {
        await shell.checkConnectionLiveness()
    }
}

struct LocalTerminalTransportDriver: TerminalTransportDriver {
    let kind: ConnectionTransport = .local
    var rootURL: URL

    func open(
        context: TerminalTransportContext,
        progress: (@Sendable (SSHConnectionProgress) -> Void)?
    ) async throws -> TerminalTransportSession {
        _ = progress
        return LocalTerminalTransportSession(
            rootURL: rootURL,
            username: context.server.username.isEmpty ? "local" : context.server.username
        )
    }
}

enum LocalTerminalCommandResult {
    case output(String)
    /// Prints the output, then ends the session like `exit` in a real shell.
    case exit(String)
}

final class LocalTerminalTransportSession: TerminalTransportSession, @unchecked Sendable {
    let output: AsyncStream<[UInt8]>
    var bannerMessage: String? { nil }

    private let continuation: AsyncStream<[UInt8]>.Continuation
    private let shell: LocalTerminalSession
    private let promptBuilder: (LocalTerminalSession) -> String
    private let commandHandler: (LocalTerminalSession, String) -> LocalTerminalCommandResult
    private let lock = NSLock()
    private let inputDecoder = UTF8StreamDecoder()
    private var commandBuffer = ""
    private var escapeSequenceBuffer: [UInt8] = []
    private var isClosed = false

    convenience init(
        rootURL: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        username: String = NSUserName()
    ) {
        self.init(
            shell: LocalTerminalSession(rootURL: rootURL, username: username),
            banner: "Termex local terminal\r\n",
            prompt: { "\($0.currentDirectoryPath)$ " },
            commandHandler: { .output($0.execute($1)) }
        )
    }

    /// Runs a line-oriented shell over `shell`. The demo server uses this
    /// with its own banner, prompt and extra commands.
    init(
        shell: LocalTerminalSession,
        banner: String,
        prompt: @escaping (LocalTerminalSession) -> String,
        commandHandler: @escaping (LocalTerminalSession, String) -> LocalTerminalCommandResult
    ) {
        var continuation: AsyncStream<[UInt8]>.Continuation!
        output = AsyncStream { streamContinuation in
            continuation = streamContinuation
        }
        self.continuation = continuation
        self.shell = shell
        self.promptBuilder = prompt
        self.commandHandler = commandHandler
        emit(banner + prompt(shell))
    }

    func send(_ data: Data) async throws {
        lock.withLock {
            guard !isClosed else { return }
            let decoded = inputDecoder.decode(Array(data)[...])
            for scalar in String(decoding: decoded, as: UTF8.self).unicodeScalars {
                handle(scalar)
            }
        }
    }

    func send(_ text: String) async throws {
        try await send(Data(text.utf8))
    }

    func resize(columns: Int, rows: Int, pixelWidth: Int, pixelHeight: Int) {
        _ = (columns, rows, pixelWidth, pixelHeight)
    }

    func close() async {
        lock.withLock {
            guard !isClosed else { return }
            isClosed = true
            continuation.finish()
        }
    }

    private func handle(_ scalar: Unicode.Scalar) {
        if scalar.value < 0x80,
           scalar.value == 0x1B || !escapeSequenceBuffer.isEmpty {
            let byte = UInt8(scalar.value)
            handleEscapeSequenceByte(byte)
            return
        }
        // Escape sequences contain ASCII bytes. A Unicode scalar ends an
        // incomplete sequence and must not leave later input trapped in it.
        escapeSequenceBuffer.removeAll(keepingCapacity: true)

        switch scalar.value {
        case 0x0D, 0x0A:
            let command = commandBuffer
            commandBuffer = ""
            emit("\r\n")
            switch commandHandler(shell, command) {
            case .output(let output):
                emit(output.replacingOccurrences(of: "\n", with: "\r\n"))
                emit(prompt())
            case .exit(let output):
                emit(output.replacingOccurrences(of: "\n", with: "\r\n"))
                isClosed = true
                continuation.finish()
            }
        case 0x03:
            commandBuffer = ""
            emit("^C\r\n\(prompt())")
        case 0x7F, 0x08:
            if !commandBuffer.isEmpty {
                commandBuffer.removeLast()
                emit("\u{8} \u{8}")
            }
        default:
            // Format scalars such as ZWJ belong to emoji and composed text.
            guard scalar.properties.generalCategory != .control else {
                return
            }
            commandBuffer.unicodeScalars.append(scalar)
            emit(String(scalar))
        }
    }

    private func handleEscapeSequenceByte(_ byte: UInt8) {
        if byte == 0x1B {
            escapeSequenceBuffer = [byte]
            return
        }

        escapeSequenceBuffer.append(byte)
        if escapeSequenceBuffer.count == 2, byte != 0x5B {
            escapeSequenceBuffer.removeAll(keepingCapacity: true)
            return
        }
        if escapeSequenceBuffer.count >= 3, (0x40...0x7E).contains(byte) {
            escapeSequenceBuffer.removeAll(keepingCapacity: true)
            return
        }
        if escapeSequenceBuffer.count > 8 {
            escapeSequenceBuffer.removeAll(keepingCapacity: true)
        }
    }

    private func prompt() -> String {
        promptBuilder(shell)
    }

    private func emit(_ text: String) {
        continuation.yield(Array(text.utf8))
    }
}

enum MoshTransportError: Equatable, LocalizedError {
    case requiresUTF8
    case clientCoreUnavailable
    case addressNotFound(String)

    var errorDescription: String? {
        switch self {
        case .requiresUTF8:
            return "Mosh requires UTF-8. Change this server encoding to UTF-8 before connecting."
        case .clientCoreUnavailable:
            return "Mosh client core is not bundled in this build. Install bundled Mosh support before using Mosh."
        case .addressNotFound(let host):
            return "No address was found for \(host). Mosh connects to the server directly, so this device must be able to look up its name."
        }
    }
}

/// The Mosh client accepts only a numeric address.
enum MoshAddressResolver {
    static func numericAddress(for host: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            // getaddrinfo blocks its thread until the name server answers.
            DispatchQueue.global(qos: .userInitiated).async {
                if let address = lookUp(host) {
                    continuation.resume(returning: address)
                } else {
                    continuation.resume(throwing: MoshTransportError.addressNotFound(host))
                }
            }
        }
    }

    /// Prefers IPv4 where the device has it, as the `mosh` command does.
    private static func lookUp(_ host: String) -> String? {
        var hints = addrinfo()
        hints.ai_flags = AI_ADDRCONFIG
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return nil }
        defer { freeaddrinfo(first) }

        let entries = Array(sequence(first: first, next: { $0.pointee.ai_next }))
        guard let entry = entries.first(where: { $0.pointee.ai_family == AF_INET }) ?? entries.first else {
            return nil
        }
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = getnameinfo(
            entry.pointee.ai_addr,
            entry.pointee.ai_addrlen,
            &name,
            socklen_t(name.count),
            nil,
            0,
            NI_NUMERICHOST
        )
        guard status == 0 else { return nil }
        return String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}

typealias MoshClientCoreFactory = @Sendable (
    MoshConnectInfo,
    TerminalTransportSize
) async throws -> any TerminalTransportSession

struct MoshTerminalTransportDriver: TerminalTransportDriver {
    let kind: ConnectionTransport = .mosh
    var clientCoreFactory: MoshClientCoreFactory?
    var commandExecutorFactory: @Sendable (ConnectionPlan) -> any RemoteCommandExecuting = { plan in
        SSHRemoteCommandExecutor(
            client: .shared,
            host: plan.host,
            auth: plan.auth,
            proxyHops: plan.proxyHops,
            forwardAgent: plan.forwardAgent,
            agentProvider: plan.agentProvider,
            keepAliveInterval: plan.keepAliveInterval
        )
    }
    var addressResolver: @Sendable (String) async throws -> String = { host in
        try await MoshAddressResolver.numericAddress(for: host)
    }

    var clientCoreAvailable: Bool {
        clientCoreFactory != nil
    }

    func open(
        context: TerminalTransportContext,
        progress: (@Sendable (SSHConnectionProgress) -> Void)?
    ) async throws -> TerminalTransportSession {
        _ = progress
        switch MoshReadiness.evaluate(
            textEncoding: context.runtimeSettings.textEncoding,
            clientCoreAvailable: clientCoreAvailable
        ) {
        case .ready:
            break
        case .blocked(.requiresUTF8):
            throw MoshTransportError.requiresUTF8
        case .blocked(.clientCoreUnavailable):
            throw MoshTransportError.clientCoreUnavailable
        }

        guard let connectionPlan = context.connectionPlan else {
            throw TerminalTransportError.missingConnectionPlan(kind)
        }
        guard let clientCoreFactory else {
            throw MoshTransportError.clientCoreUnavailable
        }

        progress?(.openingShell)
        // Never the plan's own tmux session: the engine's command attaches the one that SSH uses.
        // That command also sets the environment of the tmux session, and of nothing else.
        let bootstrapPlan = MoshBootstrapPlan.make(
            serverID: context.server.id,
            usePersistentTmux: false,
            environment: context.command == nil
                ? StartupCommandPlan.environmentDictionary(from: context.server.environmentVariables)
                : [:]
        )
        let startCommand = context.command.map { "\(bootstrapPlan.command) -- \($0)" } ?? bootstrapPlan.command
        let commandResult = try await commandExecutorFactory(connectionPlan)
            .execute(startCommand)
        let serverAddress = try await addressResolver(connectionPlan.host.hostname)
        let connectInfo = try MoshBootstrapParser.parse(
            stdout: commandResult.stdout,
            stderr: commandResult.stderr,
            exitStatus: commandResult.exitStatus,
            serverAddress: serverAddress
        )
        return try await clientCoreFactory(connectInfo, context.terminalSize)
    }
}

enum EternalTerminalTransportError: Equatable, LocalizedError {
    case clientCoreUnavailable

    var errorDescription: String? {
        "Eternal Terminal client core is not bundled in this build. Install bundled ET support before using Eternal Terminal."
    }
}

struct EternalTerminalTransportDriver: TerminalTransportDriver {
    let kind: ConnectionTransport = .eternalTerminal

    func open(
        context: TerminalTransportContext,
        progress: (@Sendable (SSHConnectionProgress) -> Void)?
    ) async throws -> TerminalTransportSession {
        _ = (context, progress)
        throw EternalTerminalTransportError.clientCoreUnavailable
    }
}
