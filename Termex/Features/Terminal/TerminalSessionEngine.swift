import AgentKit
import ConfigKit
import Crypto
@preconcurrency import NIOSSH
import Observation
import SSHCore
import SwiftData
import SwiftUI
import TerminalKit
import UIKit
import os

func shouldAutoReconnectPersistentTmux(
    appInBackground: Bool,
    usePersistentTmux: Bool,
    pendingTmuxFailure: TmuxAttachResult?
) -> Bool {
    usePersistentTmux && !appInBackground && pendingTmuxFailure == nil
}

func disconnectBannerMessage(
    appInBackground: Bool,
    shouldAttemptPersistentTmuxReconnect: Bool
) -> String? {
    if shouldAttemptPersistentTmuxReconnect {
        return nil
    }

    if appInBackground {
        return "\r\n\u{1b}[33m[Connection paused while app was in background]\u{1b}[0m\r\n"
    }

    return "\r\n\u{1b}[31m[Connection closed]\u{1b}[0m\r\n"
}

func isTerminalDeviceAttributeResponse(_ data: ArraySlice<UInt8>) -> Bool {
    guard !data.isEmpty else { return false }
    let text = String(decoding: data, as: UTF8.self)
    return text == "\u{1b}[?65;4;1;2;6;21;22;17;28c"
        || text == "\u{1b}[>0;276;0c"
}

func shouldForwardTerminalGeneratedInput(
    now: Date,
    suppressTerminalDeviceAttributesUntil: Date,
    data: ArraySlice<UInt8>
) -> Bool {
    if now < suppressTerminalDeviceAttributesUntil, isTerminalDeviceAttributeResponse(data) {
        return false
    }
    return true
}

func inactiveForwardMessage(for forward: SSHForward) -> String {
    switch forward.kind {
    case .local:
        return "Forward became inactive: L \(forward.bindAddress):\(forward.bindPort) -> \(forward.targetHost ?? "?"):\(forward.targetPort ?? 0)"
    case .remote:
        return "Forward became inactive: R \(forward.bindAddress):\(forward.bindPort) -> \(forward.targetHost ?? "?"):\(forward.targetPort ?? 0)"
    case .dynamic:
        return "Forward became inactive: D \(forward.bindAddress):\(forward.bindPort)"
    }
}

func shouldClearForwardErrorAfterRecovery(activeForwards: [ForwardSession], recoveredIndex: Int) -> Bool {
    !activeForwards.enumerated().contains { index, forward in
        index != recoveredIndex && (forward.status == .inactive || forward.status == .error)
    }
}

func forwardIssueMessage(for session: ForwardSession) -> String? {
    let lastError = session.lastError?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    switch session.status {
    case .active:
        return nil
    case .inactive:
        switch lastError {
        case "", "Forward is no longer active.", "connection closed", "connection failed":
            return inactiveForwardMessage(for: session.forward)
        default:
            return lastError
        }
    case .error:
        return lastError.isEmpty ? nil : lastError
    }
}

func remainingForwardIssueMessage(activeForwards: [ForwardSession], excluding excludedID: UUID? = nil) -> String? {
    activeForwards
        .first(where: { $0.id != excludedID && ($0.status == .inactive || $0.status == .error) })
        .flatMap(forwardIssueMessage(for:))
}

func retriedForwardFailureMessage(session: ForwardSession, forwardError: String?) -> String? {
    if let forwardError, !forwardError.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return forwardError
    }
    if let lastError = session.lastError, !lastError.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return lastError
    }
    return nil
}

func recoveredNonConfigForwards(from activeForwards: [ForwardSession]) -> [(SSHForward, ForwardSource)] {
    activeForwards.compactMap { session in
        guard session.shouldAttemptRecovery else { return nil }
        switch session.source {
        case .manual, .preview:
            return (session.forward, session.source)
        case .config:
            return nil
        }
    }
}

enum TerminalSessionSceneEvent: Equatable {
    case didEnterBackground
    case didBecomeActive
    case networkDidRestore
}

enum ConnectionTransportUnavailableError: LocalizedError {
    case unavailable(ConnectionTransport)

    var errorDescription: String? {
        switch self {
        case .unavailable(.mosh):
            return "Mosh is not available in this build. Use SSH for this server until the bundled Mosh client is installed."
        case .unavailable(.eternalTerminal):
            return "Eternal Terminal is not available in this build. Use SSH for this server until the bundled ET client is installed."
        case .unavailable(let transport):
            return "\(transport.displayName) transport is not available in this build."
        }
    }
}

@MainActor @Observable
final class TerminalSessionEngine {
    let server: ServerProfile
    let terminalController = TerminalController()

    var errorMessage: String?
    var connectionError: Error?
    private(set) var statusText: String?
    private(set) var lifecycleState: SessionLifecycleState = .idle
    private(set) var connectionPhase: ConnectionPhase = .idle
    private(set) var activeForwards: [ForwardSession] = []
    var forwardError: String?
    var passphrasePrompt: PassphrasePrompt?
    var passphraseEntry: String = ""
    private(set) var isConnected: Bool = false {
        didSet {
            SessionStore.shared.updateConnectionStatus(for: server.id, connected: isConnected)
        }
    }
    var showReconnectPrompt: Bool = false
    private(set) var connectionReport: ConnectionReport
    private(set) var sessionBadge: SessionBadge?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var userInitiatedDisconnect = false
    private var appInBackground = false
    private var shouldAutoReconnectOnResume = false
    private var autoResumeReconnectBudget = AutoResumeReconnectBudget()
    private var backgroundDisconnectMessagePending = false

    private var session: (any TerminalTransportSession)?
    private var inputContinuation: AsyncStream<PendingInputWrite>.Continuation?
    private var inputWriterTask: Task<Void, Never>?
    private var activeConnectionTransport: ConnectionTransport?
    @ObservationIgnored private var outputTask: Task<Void, Never>?
    @ObservationIgnored private var disconnectTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var stallWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private var pendingTmuxAttachTask: Task<Void, Never>?
    @ObservationIgnored private var trustPromptMonitorTask: Task<Void, Never>?
    private let persistentTmuxAttachTimeout: Duration = .seconds(20)
    private var configuredForwards: [SSHForward] = []
    private var cachedProxyHops: [SSHProxyHop] = []
    private var cachedAuth: SSHAuthentication?
    private var cachedHost: SSHHost?
    private var cachedAgentProvider: AgentIdentityProvider?
    private var forwardAgentEnabled = false
    private var keepAliveInterval: TimeInterval?
    private var passphraseContinuation: CheckedContinuation<String?, Never>?
    private var reconnectAttempt = 0
    private var lastActivityDate = Date()
    private var pendingReconnectContainer: ModelContainer?
    private var pendingReconnectWithoutPersistentTmux = false
    private var pendingTmuxAttachMode: PendingTmuxAttachMode = .none
    private var pendingTmuxAttachOutputBuffer: [UInt8] = []
    private var tmuxResumeCoordinator: TmuxResumeCoordinator?
    private var pendingTmuxStartupCommandFailure = false
    private var didPresentTmuxStartupCommandFailure = false
    private var bypassPersistentTmuxForNextConnect = false
    private var pendingTmuxRecoveryResult: TmuxAttachResult?
    private var hasConfirmedPersistentTmux = false
    private var suppressTerminalDeviceAttributesUntil: Date = .distantPast
    var transferConnectionContext: TransferConnectionContext? {
        guard let cachedHost, let cachedAuth else { return nil }
        return TransferConnectionContext(
            host: cachedHost,
            auth: cachedAuth,
            proxyHops: cachedProxyHops,
            forwardAgent: forwardAgentEnabled,
            agentProvider: cachedAgentProvider,
            keepAliveInterval: keepAliveInterval
        )
    }
    private var didSeedDemoOutput = false
    private var demoCommandBuffer = ""
    private var demoIgnoreNextLineFeed = false
    private let demoPrompt = "$ "
    private let demoSupportedCommands: Set<String> = ["help", "status", "version"]
    private let isDemoModeEnabledProvider: () -> Bool
    private let transport: SSHTransportAdapter
    private let transportRegistry: TerminalTransportRegistry
    private let secureStore: SecureStoreAdapter
    private let trustProgress: KnownHostsTrustProgressAdapter
    private let localSessionFactory: @Sendable (String) -> any TerminalTransportSession
    /// One-shot password override for retry-with-password auto-fix
    private var overridePassword: String?

    enum EnvironmentalStatus {
        case good, moderate, poor
    }

    private enum PendingTmuxAttachMode {
        case none
        case initial
        case resumed
    }

    struct AutoResumeReconnectBudget {
        static let defaultAttempts = 3
        private(set) var remainingAttempts = 0

        var isArmed: Bool {
            remainingAttempts > 0
        }

        mutating func arm(maxAttempts: Int = defaultAttempts) {
            remainingAttempts = max(0, maxAttempts)
        }

        mutating func consume() -> Bool {
            guard remainingAttempts > 0 else { return false }
            remainingAttempts -= 1
            return true
        }

        mutating func clear() {
            remainingAttempts = 0
        }
    }

    var environmentalStatus: EnvironmentalStatus {
        let thermal = ProcessInfo.processInfo.thermalState
        let net = NetworkMonitor.shared.isExpensive

        if thermal == .critical || !NetworkMonitor.shared.isConnected {
            return .poor
        }
        if thermal == .serious || net {
            return .moderate
        }
        return .good
    }

    init(
        server: ServerProfile,
        isDemoModeEnabled: @escaping () -> Bool = { SubscriptionManager.isDemoModeEnabled() },
        transport: SSHTransportAdapter = .live,
        transportRegistry: TerminalTransportRegistry? = nil,
        secureStore: SecureStoreAdapter = .live,
        trustProgress: KnownHostsTrustProgressAdapter = .live,
        localSessionFactory: @escaping @Sendable (String) -> any TerminalTransportSession = { username in
            LocalTerminalTransportSession(username: username)
        }
    ) {
        self.server = server
        self.isDemoModeEnabledProvider = isDemoModeEnabled
        self.transport = transport
        self.transportRegistry = transportRegistry ?? TerminalTransportRegistry(sshTransport: transport)
        self.secureStore = secureStore
        self.trustProgress = trustProgress
        self.localSessionFactory = localSessionFactory
        self.connectionReport = ConnectionReport(serverName: server.displayName)
    }
    
    deinit {
        outputTask?.cancel()
        disconnectTask?.cancel()
        reconnectTask?.cancel()
        stallWatchdogTask?.cancel()
        pendingTmuxAttachTask?.cancel()
        trustPromptMonitorTask?.cancel()
    }

    var title: String {
        server.displayName
    }

    var canResumePersistentTmux: Bool {
        server.usePersistentTmux && hasConfirmedPersistentTmux
    }

    var isDemoSession: Bool {
        isDemoModeEnabled
    }

    var pendingTmuxFailure: TmuxAttachResult? {
        pendingTmuxRecoveryResult
    }

    var canRetryWithoutTmux: Bool {
        pendingTmuxRecoveryResult == .tmuxMissing
    }

    // MARK: - Connection

    func start(using modelContext: ModelContext) {
        connect(using: modelContext)
    }

    func sceneChanged(_ event: TerminalSessionSceneEvent, using modelContext: ModelContext) {
        switch event {
        case .didEnterBackground:
            applicationDidEnterBackground()
        case .didBecomeActive:
            applicationDidBecomeActive(using: modelContext)
        case .networkDidRestore:
            networkDidRestore(using: modelContext)
        }
    }

    /// Retry connection with a user-supplied password (auth failure auto-fix)
    func connectWithPassword(_ password: String, using modelContext: ModelContext) {
        overridePassword = password
        connect(using: modelContext)
    }

    func connect(using modelContext: ModelContext) {
        guard outputTask == nil else { return }
        guard !isConnected else { return }

        if isDemoModeEnabled {
            lifecycleState = .connected
            connectionPhase = .connected
            statusText = nil
            seedDemoOutputIfNeeded()
            return
        }

        if server.connectionTransport == .local {
            startLocalSession()
            return
        }

        userInitiatedDisconnect = false
        let reconnectingFromResume = shouldAutoReconnectOnResume
        shouldAutoReconnectOnResume = false
        backgroundDisconnectMessagePending = false
        showReconnectPrompt = false
        pendingReconnectContainer = nil
        pendingReconnectWithoutPersistentTmux = false
        connectionError = nil
        errorMessage = nil
        forwardError = nil
        sessionBadge = nil
        lifecycleState = reconnectAttempt > 0 ? .reconnecting : .connecting
        pendingTmuxAttachMode = .none
        pendingTmuxAttachOutputBuffer = []
        tmuxResumeCoordinator = nil
        pendingTmuxStartupCommandFailure = false
        didPresentTmuxStartupCommandFailure = false
        pendingTmuxRecoveryResult = nil
        pendingTmuxAttachTask?.cancel()
        pendingTmuxAttachTask = nil
        trustPromptMonitorTask?.cancel()
        trustPromptMonitorTask = nil
        reconnectTask?.cancel()
        stallWatchdogTask?.cancel()
        let passwordOverride = overridePassword
        overridePassword = nil
        Log.sessionDebug(
            "terminal connect start server id=\(server.id.uuidString) name=\(server.displayName) reconnectAttempt=\(reconnectAttempt)",
            serverID: server.id
        )
        setConnectionPhase(
            reconnectAttempt > 0 ? .reconnecting : .resolvingConfig,
            status: reconnectAttempt > 0 ? "Reconnecting (attempt \(reconnectAttempt))..." : ConnectionPhase.resolvingConfig.statusText
        )
        recordEvent(
            kind: "connect.start",
            message: reconnectAttempt > 0
                ? "Reconnecting to \(server.displayName)."
                : "Connecting to \(server.displayName)."
        )
        let serverSnapshot = ServerSnapshot(server: server)
        let container = modelContext.container
        let settings = AppSettings.shared
        let interval = settings.keepAliveEnabled ? TimeInterval(settings.keepAliveInterval) : nil
        let runtimeDefaults = settings.runtimeDefaults
        let timeouts = SSHConnectionTimeouts(
            transportConnect: max(1, TimeInterval(settings.connectionTimeout)),
            interactiveHandshake: max(SSHConnectionTimeouts.default.interactiveHandshake, TimeInterval(settings.connectionTimeout)),
            shellChannelOpen: SSHConnectionTimeouts.default.shellChannelOpen
        )
        outputTask = Task(priority: .userInitiated) { [serverSnapshot, container, interval, runtimeDefaults, timeouts, passwordOverride, reconnectingFromResume, weak self] in
            guard let self else { return }
            var forwardRestoreTask: Task<Void, Never>?
            defer {
                forwardRestoreTask?.cancel()
                Task { @MainActor in
                    self.pendingTmuxAttachTask?.cancel()
                    self.pendingTmuxAttachTask = nil
                    self.trustPromptMonitorTask?.cancel()
                    self.trustPromptMonitorTask = nil
                    self.pendingTmuxAttachOutputBuffer = []
                    self.tmuxResumeCoordinator = nil
                    self.outputTask = nil
                    self.session = nil
                    self.tearDownInputWriter()
                    self.activeConnectionTransport = nil
                    self.isConnected = false
                    self.stopStallWatchdog()
                    if self.backgroundTaskID != .invalid {
                        UIApplication.shared.endBackgroundTask(self.backgroundTaskID)
                        self.backgroundTaskID = .invalid
                    }
                    self.resumePendingReconnectIfNeeded()
                }
            }

            let context = ModelContext(container)
            context.autosaveEnabled = false
            
            let keyResolver = KeyMaterialResolver(secureStore: self.secureStore) { prompt in
                await self.requestPassphrase(for: prompt)
            }

            do {
                await MainActor.run {
                    if self.reconnectAttempt == 0 {
                        self.setConnectionPhase(.resolvingConfig)
                    }
                }
                let runtimeSettings = TerminalRuntimeSettingsResolver.resolve(
                    server: serverSnapshot,
                    settings: runtimeDefaults,
                    keepAliveInterval: interval
                )
                var connectionPlan = try await ConnectionResolver.resolve(
                    snapshot: serverSnapshot,
                    context: context,
                    keyResolver: keyResolver,
                    secureStore: self.secureStore,
                    passwordOverride: passwordOverride,
                    keepAliveInterval: interval,
                    agentForwardingDefault: runtimeSettings.agentForwarding
                )
                connectionPlan.host.terminal = runtimeSettings.terminalType
                connectionPlan.host.sshfpCheck = runtimeSettings.sshfpCheck
                if !connectionPlan.unlockFailures.isEmpty {
                    await MainActor.run {
                        for failure in connectionPlan.unlockFailures {
                            KeyUnlockCache.shared.clear(id: failure.keychainID)
                        }
                    }
                }
                let config = connectionPlan.config
                let auth = connectionPlan.auth
                let proxyHops = connectionPlan.proxyHops
                let host = connectionPlan.host
                await MainActor.run {
                    self.recordEvent(
                        kind: "auth.success",
                        message: "Authenticated to \(host.username)@\(host.hostname):\(host.port)."
                    )
                }

                let tmuxConfig = self.server.tmuxSessionConfig

                try Task.checkCancellation()
                await MainActor.run {
                    self.cachedHost = host
                    self.cachedAuth = auth
                    self.cachedProxyHops = proxyHops
                    self.cachedAgentProvider = connectionPlan.agentProvider
                    self.forwardAgentEnabled = connectionPlan.forwardAgent
                    self.keepAliveInterval = connectionPlan.keepAliveInterval
                    self.connectionReport = connectionPlan.report
                }

                await LocalNetworkPermissionTrigger.requestIfNeeded(
                    for: ([host.hostname] + proxyHops.map(\.host.hostname))
                )
                let termSize = await MainActor.run { self.terminalController.terminalSize }
                await MainActor.run {
                    self.startTrustPromptMonitor()
                }
                let transportDriver = await MainActor.run {
                    self.transportRegistry.transport(for: self.server)
                }
                let terminalSession = try await transportDriver.open(
                    context: TerminalTransportContext(
                        server: serverSnapshot,
                        connectionPlan: connectionPlan,
                        terminalSize: TerminalTransportSize(
                            columns: termSize?.columns ?? 80,
                            rows: termSize?.rows ?? 24
                        ),
                        timeouts: timeouts,
                        runtimeSettings: runtimeSettings
                    ),
                    progress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.handleSSHProgress(progress)
                        }
                    }
                )
                if Task.isCancelled {
                    await terminalSession.close()
                }
                try Task.checkCancellation()
                await MainActor.run {
                    Log.sessionDebug(
                        "terminal connect transport succeeded server id=\(self.server.id.uuidString) name=\(self.server.displayName)",
                        serverID: self.server.id
                    )
                    self.stopTrustPromptMonitor()
                    self.pendingTmuxAttachTask?.cancel()
                    let resumedConnection = reconnectingFromResume
                    self.session = terminalSession
                    self.activeConnectionTransport = transportDriver.kind
                    self.recordActivity()
                    self.reconnectAttempt = 0
                    if let banner = terminalSession.bannerMessage, !banner.isEmpty {
                        let bannerBytes = Array(banner.utf8)
                        self.terminalController.feed(bytes: bannerBytes[bannerBytes.startIndex...])
                    }
                    self.backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "TermexSSH") {
                        UIApplication.shared.endBackgroundTask(self.backgroundTaskID)
                        self.backgroundTaskID = .invalid
                    }
                    self.startStallWatchdog()
                    let shouldUsePersistentTmux = self.server.usePersistentTmux && !self.bypassPersistentTmuxForNextConnect
                    if shouldUsePersistentTmux {
                        self.lifecycleState = .checkingTmux
                        self.setConnectionPhase(
                            .checkingTmux,
                            status: resumedConnection ? "Checking tmux session..." : "Checking tmux..."
                        )
                        self.beginPendingTmuxAttach(resumedConnection: resumedConnection)
                        self.sendSnippet(TmuxSessionPlan.attachCommand(for: tmuxConfig))
                    } else {
                        self.bypassPersistentTmuxForNextConnect = false
                        self.finishTransportConnection(resumedConnection: resumedConnection)
                        if let startup = self.startupCommand {
                            self.sendSnippet(startup)
                        }
                    }
                    }

                forwardRestoreTask = Task { [weak self] in
                    guard let self else { return }
                    await self.restoreForwards(
                        using: config,
                        server: serverSnapshot,
                        isRecovery: reconnectingFromResume
                    )
                }

                for await chunk in terminalSession.output {
                    if Task.isCancelled { break }

                    await MainActor.run {
                        self.recordActivity()
                        if self.pendingReconnectContainer != nil, !self.appInBackground, self.isConnected {
                            self.pendingReconnectContainer = nil
                            self.pendingReconnectWithoutPersistentTmux = false
                            self.shouldAutoReconnectOnResume = false
                            self.autoResumeReconnectBudget.clear()
                            self.backgroundDisconnectMessagePending = false
                        }
                        let attachResolvedChunk = self.resolvePendingTmuxAttachIfNeeded(from: chunk)
                        let displayChunk = self.consumeRuntimeTmuxMarkersIfNeeded(from: attachResolvedChunk)
                        if !displayChunk.isEmpty {
                            self.terminalController.feed(bytes: displayChunk[displayChunk.startIndex...])
                        }
                        if self.statusText != nil, self.pendingTmuxAttachMode == .none {
                            self.statusText = nil
                        }
                    }
                }

                // Output stream ended — if this wasn't user-initiated, show reconnect option
                if !Task.isCancelled {
                    await MainActor.run {
                        self.stopStallWatchdog()
                        if !self.userInitiatedDisconnect {
                            self.pendingTmuxAttachTask?.cancel()
                            self.pendingTmuxAttachTask = nil
                            self.pendingTmuxAttachMode = .none
                            self.pendingTmuxAttachOutputBuffer = []
                            self.tmuxResumeCoordinator = nil
                            self.isConnected = false
                            let hasQueuedReconnect = self.pendingReconnectContainer != nil
                            let shouldAttemptAutoResume = (self.appInBackground || hasQueuedReconnect)
                                && self.autoResumeReconnectBudget.isArmed
                            let shouldAttemptPersistentTmuxReconnect = shouldAutoReconnectPersistentTmux(
                                appInBackground: self.appInBackground,
                                usePersistentTmux: self.server.usePersistentTmux,
                                pendingTmuxFailure: self.pendingTmuxRecoveryResult
                            )
                            self.showReconnectPrompt = !self.appInBackground
                                && !hasQueuedReconnect
                                && !shouldAttemptPersistentTmuxReconnect
                            self.backgroundDisconnectMessagePending = self.appInBackground
                            self.shouldAutoReconnectOnResume = shouldAttemptAutoResume
                            self.pendingTmuxRecoveryResult = nil
                            self.recordEvent(
                                kind: "network.lost",
                                message: self.appInBackground
                                    ? "Connection paused while the app was in the background."
                                    : "Connection closed unexpectedly."
                            )
                            self.markActiveForwardsInactive(reason: "connection closed")
                            if self.appInBackground {
                                self.lifecycleState = .suspended
                                self.setConnectionPhase(.suspended)
                                self.sessionBadge = .paused
                                self.connectionReport.lastStatus = "Paused in background"
                            }
                            if let msg = disconnectBannerMessage(
                                appInBackground: self.appInBackground,
                                shouldAttemptPersistentTmuxReconnect: shouldAttemptPersistentTmuxReconnect
                            ) {
                                let bytes = Array(msg.utf8)
                                self.terminalController.feed(bytes: bytes[bytes.startIndex...])
                            }

                            if shouldAttemptPersistentTmuxReconnect {
                                self.outputTask = nil
                                self.lifecycleState = .reconnecting
                                self.setConnectionPhase(.reconnecting, status: "Connection ended. Reconnecting to persistent tmux session...")
                                self.scheduleReconnect(using: modelContext, status: "Reconnecting...", allowActiveOutputTask: true)
                            }
                        }
                    }
                }
            } catch is CancellationError {
                return
            } catch let sshError as NIOSSHError {
                await MainActor.run {
                    Log.sessionDebug(
                        "terminal connect failed ssh server id=\(self.server.id.uuidString) name=\(self.server.displayName) error=\(sshError.localizedDescription)",
                        serverID: self.server.id
                    )
                    self.handleConnectionFailure(sshError)
                }
            } catch {
                await MainActor.run {
                    Log.sessionDebug(
                        "terminal connect failed server id=\(self.server.id.uuidString) name=\(self.server.displayName) error=\(error.localizedDescription)",
                        serverID: self.server.id
                    )
                    self.handleConnectionFailure(error)
                }
            }
        }
    }

    func disconnect() {
        userInitiatedDisconnect = true
        shouldAutoReconnectOnResume = false
        autoResumeReconnectBudget.clear()
        backgroundDisconnectMessagePending = false
        isConnected = false
        lifecycleState = .idle
        connectionPhase = .idle
        statusText = nil
        showReconnectPrompt = false
        sessionBadge = nil
        pendingTmuxAttachMode = .none
        pendingTmuxAttachTask?.cancel()
        pendingTmuxAttachTask = nil
        trustPromptMonitorTask?.cancel()
        trustPromptMonitorTask = nil
        pendingTmuxAttachOutputBuffer = []
        tmuxResumeCoordinator = nil
        pendingTmuxStartupCommandFailure = false
        didPresentTmuxStartupCommandFailure = false
        bypassPersistentTmuxForNextConnect = false
        pendingTmuxRecoveryResult = nil
        pendingReconnectContainer = nil
        pendingReconnectWithoutPersistentTmux = false
        connectionReport.lastStatus = "Disconnected"
        connectionError = nil
        errorMessage = nil
        recordEvent(kind: "disconnect.manual", message: "Disconnected by user.")
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
        let wasLocalSession = activeConnectionTransport == .local
        reconnectTask?.cancel()
        reconnectAttempt = 0
        stallWatchdogTask?.cancel()
        outputTask?.cancel()
        outputTask = nil
        let currentSession = session
        session = nil
        activeConnectionTransport = nil
        
        if isDemoModeEnabled {
            clearCachedAuthMaterial()
            return
        }
        if wasLocalSession {
            Task {
                await currentSession?.close()
            }
            clearCachedAuthMaterial()
            return
        }
        
        let host = cachedHost ?? SSHHost(
            hostname: server.hostname,
            port: server.port,
            username: server.username
        )
        let proxyHops = cachedProxyHops
        let forwardAgent = forwardAgentEnabled
        
        disconnectTask?.cancel()
        disconnectTask = Task {
            if let currentSession {
                await currentSession.close()
            }
            await self.stopAllForwards()
            await self.transport.disconnect(host, proxyHops, forwardAgent)
            await MainActor.run {
                self.clearCachedAuthMaterial()
            }
        }
    }

    /// Zeroes all cached authentication material from memory.
    private func clearCachedAuthMaterial() {
        cachedAuth = nil
        cachedHost = nil
        cachedProxyHops = []
        cachedAgentProvider = nil
        overridePassword = nil
    }

    private func setConnectionPhase(_ phase: ConnectionPhase, status: String? = nil) {
        connectionPhase = phase
        let resolvedStatus = status ?? phase.statusText
        statusText = resolvedStatus
        if let resolvedStatus {
            connectionReport.lastStatus = resolvedStatus
        }
        if phase != .failed {
            connectionReport.lastError = nil
        }
    }

    private func handleSSHProgress(_ progress: SSHConnectionProgress) {
        switch progress {
        case .connectingTransport:
            lifecycleState = reconnectAttempt > 0 ? .reconnecting : .connecting
            if reconnectAttempt > 0 {
                setConnectionPhase(.reconnecting, status: "Reconnecting (attempt \(reconnectAttempt))...")
            } else {
                setConnectionPhase(.connectingTransport)
            }
        case .authenticating:
            lifecycleState = .authenticating
            if connectionPhase != .awaitingTrust {
                setConnectionPhase(.authenticating)
            }
        case .openingShell:
            lifecycleState = reconnectAttempt > 0 ? .reconnecting : .connecting
            setConnectionPhase(.openingShell)
        }
    }

    private func startTrustPromptMonitor() {
        trustPromptMonitorTask?.cancel()
        trustPromptMonitorTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var sawPrompt = false
            for await snapshot in self.trustProgress.snapshots() {
                guard !Task.isCancelled, self.outputTask != nil, !self.isConnected else {
                    break
                }
                if snapshot.isPresentingPrompt {
                    sawPrompt = true
                    self.setConnectionPhase(.awaitingTrust)
                } else if sawPrompt, self.connectionPhase == .awaitingTrust {
                    self.setConnectionPhase(.authenticating)
                }
            }
        }
    }

    private func stopTrustPromptMonitor() {
        trustPromptMonitorTask?.cancel()
        trustPromptMonitorTask = nil
    }

    private func handleConnectionFailure(_ error: Error) {
        let diagnostic = SSHDiagnostic.from(error)
        stopStallWatchdog()
        stopTrustPromptMonitor()
        connectionError = error
        errorMessage = nil
        pendingTmuxAttachMode = .none
        pendingTmuxAttachTask?.cancel()
        pendingTmuxAttachTask = nil
        pendingTmuxAttachOutputBuffer = []
        tmuxResumeCoordinator = nil
        lifecycleState = .failed
        setConnectionPhase(.failed, status: diagnostic.summary)
        pendingTmuxRecoveryResult = nil
        sessionBadge = .error
        showReconnectPrompt = !appInBackground
        connectionReport.lastStatus = "Failed"
        connectionReport.lastError = diagnostic.summary
        markActiveForwardsInactive(reason: "connection failed")
    }

    // MARK: - I/O

    private var startupCommand: String? {
        server.startupExecutionScript
    }

    func send(_ data: ArraySlice<UInt8>) {
        guard !data.isEmpty else { return }
        recordActivity()
        if isDemoModeEnabled {
            handleDemoInput(data)
            return
        }
        guard let session else { return }
        // One FIFO writer keeps keystroke order — independent detached tasks
        // carry no ordering guarantee, so rapid input (or a split paste) could
        // reach the channel out of order, and `try?` swallowed failed writes.
        ensureInputWriter()
        inputContinuation?.yield(PendingInputWrite(session: session, payload: Data(data)))
    }

    private struct PendingInputWrite: Sendable {
        let session: any TerminalTransportSession
        let payload: Data
    }

    private func ensureInputWriter() {
        guard inputWriterTask == nil else { return }
        let (stream, continuation) = AsyncStream.makeStream(of: PendingInputWrite.self)
        inputContinuation = continuation
        inputWriterTask = Task(priority: .userInitiated) { [weak self] in
            for await write in stream {
                do {
                    try await write.session.send(write.payload)
                } catch {
                    await self?.noteInputWriteFailure(error)
                }
            }
        }
    }

    private func noteInputWriteFailure(_ error: Error) {
        Log.sessionDebug("terminal input write failed: \(error)")
    }

    private func tearDownInputWriter() {
        inputContinuation?.finish()
        inputContinuation = nil
        inputWriterTask?.cancel()
        inputWriterTask = nil
    }

    func shouldForwardTerminalInput(_ data: ArraySlice<UInt8>) -> Bool {
        shouldForwardTerminalGeneratedInput(
            now: Date(),
            suppressTerminalDeviceAttributesUntil: suppressTerminalDeviceAttributesUntil,
            data: data
        )
    }

    func resize(_ columns: Int, _ rows: Int) {
        guard columns > 0, rows > 0 else { return }
        guard let pixels = terminalController.pixelSize,
              pixels.width > 0,
              pixels.height > 0 else { return }
        session?.resize(columns: columns, rows: rows, pixelWidth: pixels.width, pixelHeight: pixels.height)
    }

    func sendSnippet(_ command: String) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let payload = Array((trimmed + "\n").utf8)
        send(payload[payload.startIndex...])
    }

    private func startLocalSession() {
        guard session == nil else { return }
        userInitiatedDisconnect = false
        connectionError = nil
        errorMessage = nil
        forwardError = nil
        showReconnectPrompt = false
        pendingReconnectContainer = nil
        pendingReconnectWithoutPersistentTmux = false
        sessionBadge = nil
        lifecycleState = .connected
        connectionPhase = .connected
        statusText = nil
        isConnected = true
        let localSession = localSessionFactory(server.username.isEmpty ? "local" : server.username)
        session = localSession
        activeConnectionTransport = .local
        connectionReport.lastStatus = "Connected locally"
        recordEvent(kind: "local.start", message: "Started local terminal.")
        outputTask = Task { [weak self, localSession] in
            for await chunk in localSession.output {
                guard !Task.isCancelled else { break }
                await MainActor.run {
                    guard let self else { return }
                    self.recordActivity()
                    if self.pendingReconnectContainer != nil, !self.appInBackground, self.isConnected {
                        self.pendingReconnectContainer = nil
                        self.pendingReconnectWithoutPersistentTmux = false
                        self.shouldAutoReconnectOnResume = false
                        self.autoResumeReconnectBudget.clear()
                        self.backgroundDisconnectMessagePending = false
                    }
                    if !chunk.isEmpty {
                        self.terminalController.feed(bytes: chunk[chunk.startIndex...])
                    }
                }
            }
            await MainActor.run {
                guard let self else { return }
                self.outputTask = nil
                if self.activeConnectionTransport == .local {
                    self.session = nil
                    self.activeConnectionTransport = nil
                    self.isConnected = false
                    self.resumePendingReconnectIfNeeded()
                }
            }
        }
    }

    // MARK: - Background Lifecycle

    func applicationDidEnterBackground() {
        appInBackground = true
        if AppSettings.shared.passphraseLifetime == .session {
            KeyUnlockCache.shared.clearAll()
        }
        guard !isDemoModeEnabled, isConnected || outputTask != nil else { return }
        shouldAutoReconnectOnResume = true
        autoResumeReconnectBudget.arm()
        lifecycleState = .suspended
        connectionPhase = .suspended
        sessionBadge = .paused
    }

    func applicationDidBecomeActive(using modelContext: ModelContext) {
        appInBackground = false
        guard !isDemoModeEnabled, !userInitiatedDisconnect else { return }

        if isConnected {
            if shouldAutoReconnectOnResume, connectionPhase == .suspended {
                pendingReconnectContainer = modelContext.container
                pendingReconnectWithoutPersistentTmux = false
                statusText = nil
                backgroundDisconnectMessagePending = false
                lifecycleState = .connected
                connectionPhase = .connected
                sessionBadge = .connected
                return
            }
            statusText = nil
            shouldAutoReconnectOnResume = false
            autoResumeReconnectBudget.clear()
            backgroundDisconnectMessagePending = false
            lifecycleState = .connected
            connectionPhase = .connected
            sessionBadge = .connected
            return
        }

        guard shouldAutoReconnectOnResume else { return }
        if outputTask != nil {
            pendingReconnectContainer = modelContext.container
            pendingReconnectWithoutPersistentTmux = false
            return
        }
        guard autoResumeReconnectBudget.consume() else {
            shouldAutoReconnectOnResume = false
            return
        }

        if backgroundDisconnectMessagePending {
            let resumeMsg = "\u{1b}[36m[Attempting to resume SSH session]\u{1b}[0m\r\n"
            let bytes = Array(resumeMsg.utf8)
            terminalController.feed(bytes: bytes[bytes.startIndex...])
            backgroundDisconnectMessagePending = false
        }
        lifecycleState = .reconnecting
        connectionPhase = .reconnecting
        scheduleReconnect(using: modelContext, status: "Reconnecting...")
    }

    func networkDidRestore(using modelContext: ModelContext) {
        if appInBackground { return }
        // If we are already connected, we're good
        if isConnected { return }
        // Don't auto connect if user explicitly disconnected
        if userInitiatedDisconnect { return }
        // Reconnect only when the session was already expected to survive interruptions.
        if !shouldAutoReconnectOnResume { return }
        // If we are actively draining the previous session, reconnect right after it closes.
        if outputTask != nil {
            pendingReconnectContainer = modelContext.container
            pendingReconnectWithoutPersistentTmux = false
            return
        }
        guard autoResumeReconnectBudget.consume() else {
            shouldAutoReconnectOnResume = false
            return
        }
        // Auto connect only if we were previously connected.
        // It relies on app backgrounding to set the backgroundDisconnectMessagePending or similar context,
        // but we can just attempt to connect if the view is in the foreground and not connected.
        let msg = "\u{1b}[36m[Network restored. Attempting to reconnect...]\u{1b}[0m\r\n"
        let bytes = Array(msg.utf8)
        terminalController.feed(bytes: bytes[bytes.startIndex...])
        lifecycleState = .reconnecting
        connectionPhase = .reconnecting
        scheduleReconnect(using: modelContext, status: "Network restored...")
    }

    func networkPathDidChange() {
        guard isConnected else { return }
        let type = NetworkMonitor.shared.connectionType
        let message = "Network path changed while connected: \(type)"
        connectionReport.lastStatus = "Network path changed"
        recordEvent(kind: "network.path.changed", message: message)
        Log.sshInfo(message, serverID: server.id)
        guard !isDemoModeEnabled, !userInitiatedDisconnect else { return }
        // A BSD socket can't migrate interfaces. Probe immediately: a dead
        // path closes the channel within seconds, and the existing
        // disconnect → auto-resume → tmux-reattach machinery takes over.
        Task {
            await SSHClient.shared.probeAllConnections()
        }
    }

    // MARK: - Port Forwarding

    private func restoreForwards(
        using config: ResolvedHostConfig?,
        server: ServerSnapshot,
        isRecovery: Bool
    )
        async
    {
        let newConfigForwards = ForwardingCoordinator.configuredForwards(config: config, server: server)

        configuredForwards = newConfigForwards

        let nonConfigForwards = recoveredNonConfigForwards(from: activeForwards)
        activeForwards.removeAll()

        var successfulCount = 0
        var skippedCount = 0
        var failedCount = 0
        var primaryIssue: String?

        let attemptRestore = { (forward: SSHForward, source: ForwardSource) async -> Bool in
            guard let host = self.cachedHost, let auth = self.cachedAuth else {
                let message = "Skipping \(self.describeForward(forward)) because the connection is no longer active."
                primaryIssue = primaryIssue ?? message
                self.activeForwards.append(
                    ForwardSession(
                        handle: SSHForwardHandle(boundAddress: forward.bindAddress, boundPort: forward.bindPort),
                        forward: forward,
                        source: source,
                        status: .inactive,
                        lastError: "Connection is no longer active.",
                        shouldAttemptRecovery: false
                    )
                )
                self.recordEvent(kind: "forward.skipped", message: message)
                Log.forwardError(message, serverID: self.server.id)
                return false
            }

            do {
                let handle = try await self.transport.startForward(
                    host,
                    auth,
                    forward,
                    self.cachedProxyHops,
                    self.forwardAgentEnabled,
                    self.cachedAgentProvider,
                    self.keepAliveInterval
                )
                self.activeForwards.append(ForwardSession(handle: handle, forward: forward, source: source))
                let actionKind = isRecovery ? "forward.restored" : "forward.start"
                let actionVerb = isRecovery ? "Restored" : "Started"
                self.recordEvent(
                    kind: actionKind,
                    message: "\(actionVerb) \(self.describeForward(forward)) from \(source.rawValue) configuration."
                )
                Log.forwardInfo("\(actionVerb) \(self.describeForward(forward))", serverID: self.server.id)
                return true
            } catch {
                let diagnostic = SSHDiagnostic.from(error)
                let actionVerb = isRecovery ? "restore" : "start"
                let message = "Failed to \(actionVerb) \(self.describeForward(forward)): \(diagnostic.summary)"
                primaryIssue = primaryIssue ?? message
                self.activeForwards.append(
                    ForwardSession(
                        handle: SSHForwardHandle(boundAddress: forward.bindAddress, boundPort: forward.bindPort),
                        forward: forward,
                        source: source,
                        status: .error,
                        lastError: diagnostic.summary,
                        shouldAttemptRecovery: false
                    )
                )
                self.recordEvent(kind: "forward.failed", message: message)
                Log.forwardError(message, serverID: self.server.id)
                return false
            }
        }

        for (forward, source) in newConfigForwards.map({ ($0, ForwardSource.config) }) + nonConfigForwards {
            let decision = ForwardingCoordinator.recoveryDecision(for: forward)
            switch decision.action {
            case .restore:
                if await attemptRestore(forward, source) {
                    successfulCount += 1
                } else {
                    failedCount += 1
                }
            case .skip:
                skippedCount += 1
                let message = "Skipped \(describeForward(forward)): \(decision.message)"
                primaryIssue = primaryIssue ?? message
                activeForwards.append(
                    ForwardSession(
                        handle: SSHForwardHandle(boundAddress: forward.bindAddress, boundPort: forward.bindPort),
                        forward: forward,
                        source: source,
                        status: .inactive,
                        lastError: decision.message,
                        shouldAttemptRecovery: false
                    )
                )
                recordEvent(kind: "forward.skipped", message: message)
                Log.forwardInfo(message, serverID: server.id)
            }
        }

        let total = newConfigForwards.count + nonConfigForwards.count
        let summary = ForwardRestoreSummary(
            successfulCount: successfulCount,
            skippedCount: skippedCount,
            failedCount: failedCount,
            totalCount: total,
            isRecovery: isRecovery,
            primaryIssue: primaryIssue
        )
        if let message = summary.userMessage {
            forwardError = message
        } else if successfulCount > 0 {
            forwardError = nil
        }
    }

    @MainActor
    @discardableResult
    func startForward(_ forward: SSHForward, source: ForwardSource) async -> ForwardSession? {
        if isDemoModeEnabled {
            forwardError = "Demo mode does not support live forwarding."
            return nil
        }
        guard let host = cachedHost, let auth = cachedAuth else {
            forwardError = "No active connection."
            return nil
        }
        do {
            let handle = try await transport.startForward(
                host,
                auth,
                forward,
                cachedProxyHops,
                forwardAgentEnabled,
                cachedAgentProvider,
                keepAliveInterval
            )
            let session = ForwardSession(handle: handle, forward: forward, source: source)
            activeForwards.append(session)
            recordEvent(kind: "forward.start", message: "Started \(describeForward(forward)) from \(source.rawValue) configuration.")
            Log.forwardInfo("Started \(self.describeForward(forward))", serverID: server.id)
            let recoveredIndex = activeForwards.count - 1
            if shouldClearForwardErrorAfterRecovery(activeForwards: activeForwards, recoveredIndex: recoveredIndex) {
                forwardError = nil
            }
            return session
        } catch {
            let diagnostic = SSHDiagnostic.from(error)
            forwardError = "\(diagnostic.summary) \(diagnostic.suggestion)"
            recordEvent(kind: "forward.failed", message: "Failed to start \(describeForward(forward)): \(diagnostic.summary)")
            Log.forwardError("Failed to start \(self.describeForward(forward)): \(diagnostic.summary)", serverID: server.id)
            return nil
        }
    }

    @MainActor
    @discardableResult
    func retryForward(_ session: ForwardSession) async -> ForwardSession? {
        let restarted = await startForward(session.forward, source: session.source)
        if let restarted {
            activeForwards.removeAll { $0.id == session.id }
            forwardError = remainingForwardIssueMessage(
                activeForwards: activeForwards,
                excluding: restarted.id
            )
            return restarted
        }

        guard let index = activeForwards.firstIndex(where: { $0.id == session.id }) else {
            return nil
        }

        activeForwards[index].status = .error
        activeForwards[index].shouldAttemptRecovery = false
        activeForwards[index].lastError = retriedForwardFailureMessage(
            session: session,
            forwardError: forwardError
        )
        return nil
    }

    @MainActor
    func updateForwardStatus() async {
        guard let host = cachedHost else { return }
        
        for i in 0..<activeForwards.count {
            let session = activeForwards[i]
            let isActive = await transport.checkForward(host, session.handle)
            if !isActive && session.status == .active {
                var updatedSession = session
                updatedSession.status = .inactive
                let message = inactiveForwardMessage(for: session.forward)
                updatedSession.lastError = "Forward is no longer active."
                activeForwards[i] = updatedSession
                forwardError = message
                recordEvent(kind: "forward.inactive", message: message)
                Log.forwardError(message, serverID: server.id)
            } else if isActive && session.status != .active {
                var updatedSession = session
                updatedSession.status = .active
                updatedSession.lastError = nil
                activeForwards[i] = updatedSession
                if shouldClearForwardErrorAfterRecovery(activeForwards: activeForwards, recoveredIndex: i) {
                    forwardError = nil
                }
            }
        }
    }

    @MainActor
    func stopForward(_ session: ForwardSession) async {
        guard session.requiresRemoteStop else {
            activeForwards.removeAll { $0.id == session.id }
            forwardError = remainingForwardIssueMessage(activeForwards: activeForwards)
            return
        }
        let host =
            cachedHost
            ?? SSHHost(hostname: server.hostname, port: server.port, username: server.username)
        await transport.stopForward(host, session.handle)
        activeForwards.removeAll { $0.id == session.id }
        forwardError = remainingForwardIssueMessage(activeForwards: activeForwards)
    }

    private func stopAllForwards() async {
        if isDemoModeEnabled {
            activeForwards = []
            forwardError = nil
            return
        }
        let sessions = activeForwards.filter(\.requiresRemoteStop)
        activeForwards = []
        forwardError = nil
        let host =
            cachedHost
            ?? SSHHost(hostname: server.hostname, port: server.port, username: server.username)
        for session in sessions {
            await transport.stopForward(host, session.handle)
        }
    }

    private func markActiveForwardsInactive(reason: String) {
        guard activeForwards.contains(where: { $0.status == .active }) else { return }
        for index in activeForwards.indices where activeForwards[index].status == .active {
            activeForwards[index].status = .inactive
            activeForwards[index].lastError = reason
        }
        recordEvent(kind: "forward.inactive", message: "Marked active forwards inactive after \(reason).")
        Log.forwardInfo("Marked active forwards inactive after \(reason)", serverID: server.id)
    }

    private func failPendingTmuxAttach(
        result: TmuxAttachResult,
        statusText: String,
        lastStatus: String,
        lastError: String,
        eventKind: String,
        eventMessage: String
    ) {
        pendingTmuxAttachTask?.cancel()
        pendingTmuxAttachTask = nil
        pendingTmuxAttachMode = .none
        pendingTmuxAttachOutputBuffer = []
        tmuxResumeCoordinator = nil
        isConnected = false
        lifecycleState = .failed
        connectionPhase = .failed
        sessionBadge = .error
        showReconnectPrompt = !appInBackground
        pendingTmuxRecoveryResult = result
        self.statusText = statusText
        connectionReport.lastStatus = lastStatus
        connectionReport.lastError = lastError
        recordEvent(kind: eventKind, message: eventMessage)
        let currentSession = session
        Task { [weak self] in
            guard let self else { return }
            await self.stopAllForwards()
            await currentSession?.close()
        }
    }

    private func scheduleReconnect(using modelContext: ModelContext, status: String, allowActiveOutputTask: Bool = false) {
        guard !isDemoModeEnabled, !userInitiatedDisconnect, !isConnected else { return }

        if !allowActiveOutputTask && outputTask != nil {
            return
        }

        reconnectTask?.cancel()
        reconnectAttempt += 1
        let attempt = reconnectAttempt
        // SSHCore's tested backoff policy; jitter de-synchronizes multi-session
        // reconnect storms after a shared network-restore event.
        let delaySeconds = ExponentialBackoff.default.delay(
            forAttempt: attempt,
            randomFraction: Double.random(in: -1...1)
        )
        lifecycleState = .reconnecting
        setConnectionPhase(.reconnecting, status: attempt > 1 ? "Reconnecting (attempt \(attempt))..." : status)
        recordEvent(
            kind: "reconnect.scheduled",
            message: "Reconnect attempt \(attempt) scheduled in \(Int(delaySeconds))s."
        )

        reconnectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if delaySeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            }
            guard !Task.isCancelled,
                  !self.userInitiatedDisconnect,
                  !self.isConnected else { return }
            if !allowActiveOutputTask && self.outputTask != nil {
                return
            }
            self.connect(using: modelContext)
        }
    }

    private func startStallWatchdog() {
        stopStallWatchdog()
        guard let idleTimeout = AppSettings.shared.idleTimeout.interval else { return }

        stallWatchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                await MainActor.run {
                    guard let self,
                          self.isConnected,
                          self.outputTask != nil,
                          !self.appInBackground else { return }
                    guard self.hasExceededIdleTimeout(idleTimeout, now: Date()) else { return }

                    self.lifecycleState = .failed
                    self.setConnectionPhase(.failed, status: "Session stalled")
                    self.sessionBadge = .error
                    self.showReconnectPrompt = true
                    self.connectionReport.lastStatus = "Stalled"
                    self.connectionReport.lastError = "No terminal activity for \(Int(idleTimeout / 60)) minute(s)."
                    self.stopStallWatchdog()
                    let currentSession = self.session
                    Task {
                        await currentSession?.close()
                    }
                }
            }
        }
    }

    private func stopStallWatchdog() {
        stallWatchdogTask?.cancel()
        stallWatchdogTask = nil
    }

    private func beginPendingTmuxAttach(resumedConnection: Bool) {
        pendingTmuxAttachTask?.cancel()
        pendingTmuxAttachTask = nil
        pendingTmuxAttachMode = resumedConnection ? .resumed : .initial
        pendingTmuxAttachOutputBuffer = []
        tmuxResumeCoordinator = TmuxResumeCoordinator(mode: resumedConnection ? .reconnect : .initial)
        suppressTerminalDeviceAttributesUntil = Date().addingTimeInterval(8)
        lifecycleState = .attachingTmux
        connectionPhase = .attachingTmux
        pendingTmuxRecoveryResult = nil
        statusText = resumedConnection ? "Restoring tmux session..." : "Attaching tmux session..."
        sessionBadge = resumedConnection ? .paused : nil
        connectionReport.lastStatus = resumedConnection ? "Transport reconnected" : "Transport connected"
        connectionReport.lastError = nil
        pendingTmuxAttachTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.persistentTmuxAttachTimeout)
            await MainActor.run {
                guard self.pendingTmuxAttachMode != .none, self.session != nil else { return }
                _ = self.tmuxResumeCoordinator?.timeout()
                self.tmuxResumeCoordinator = nil
                self.failPendingTmuxAttach(
                    result: .attachFailed,
                    statusText: "Timed out waiting for tmux attach confirmation.",
                    lastStatus: "tmux attach timed out",
                    lastError: "Persistent tmux session did not confirm that the client attached.",
                    eventKind: "tmux.attach.timeout",
                    eventMessage: "Timed out waiting for persistent tmux attach confirmation."
                )
            }
        }
    }

    private func finishTransportConnection(resumedConnection: Bool) {
        if server.usePersistentTmux {
            hasConfirmedPersistentTmux = true
            suppressTerminalDeviceAttributesUntil = Date().addingTimeInterval(3)
        }
        bypassPersistentTmuxForNextConnect = false
        isConnected = true
        lifecycleState = .connected
        connectionPhase = .connected
        sessionBadge = resumedConnection ? .reconnected : .connected
        connectionReport.lastStatus = "Connected"
        connectionReport.lastError = nil
        pendingTmuxRecoveryResult = nil
        statusText = resumedConnection ? "Reconnected." : nil
        if server.usePersistentTmux {
            recordEvent(
                kind: "tmux.attach.success",
                message: resumedConnection
                    ? "Reattached to the persistent tmux session."
                    : "Attached to the persistent tmux session."
            )
        }
        if resumedConnection {
            clearTransientStatus(after: 2.5)
        }
    }

    private func resolvePendingTmuxAttachIfNeeded(from chunk: [UInt8]) -> [UInt8] {
        guard pendingTmuxAttachMode != .none else { return chunk }

        var coordinator = tmuxResumeCoordinator ?? TmuxResumeCoordinator(
            mode: pendingTmuxAttachMode == .resumed ? .reconnect : .initial
        )
        let result = coordinator.consume(chunk)
        tmuxResumeCoordinator = coordinator
        pendingTmuxAttachOutputBuffer = result.cleanedOutput
        if result.startupCommandFailed {
            pendingTmuxStartupCommandFailure = true
        }

        if result.attachResult == .attached {
            pendingTmuxAttachTask?.cancel()
            pendingTmuxAttachTask = nil
            let resumedConnection = pendingTmuxAttachMode == .resumed
            let attachedOutput = result.cleanedOutput
            pendingTmuxAttachMode = .none
            pendingTmuxAttachOutputBuffer = []
            tmuxResumeCoordinator = nil
            finishTransportConnection(resumedConnection: resumedConnection)
            connectionReport.lastStatus = resumedConnection
                ? "Reattached to persistent tmux session"
                : "Attached to persistent tmux session"
            presentStartupCommandFailureIfNeeded()
            return attachedOutput
        }

        if let failure = result.attachResult {
            tmuxResumeCoordinator = nil
            let presentation = tmuxFailurePresentation(for: failure)
            failPendingTmuxAttach(
                result: failure,
                statusText: presentation.statusText,
                lastStatus: presentation.lastStatus,
                lastError: presentation.lastError,
                eventKind: presentation.eventKind,
                eventMessage: presentation.eventMessage
            )
            return result.cleanedOutput
        }
        return []
    }

    private func describeForward(_ forward: SSHForward) -> String {
        switch forward.kind {
        case .local:
            return "L \(forward.bindAddress):\(forward.bindPort) -> \(forward.targetHost ?? "?"):\(forward.targetPort ?? 0)"
        case .remote:
            return "R \(forward.bindAddress):\(forward.bindPort) -> \(forward.targetHost ?? "?"):\(forward.targetPort ?? 0)"
        case .dynamic:
            return "D \(forward.bindAddress):\(forward.bindPort)"
        }
    }

    private func recordEvent(kind: String, message: String) {
        SessionEventStore.shared.record(serverID: server.id, kind: kind, message: message)
    }

    func requestReconnect(using modelContext: ModelContext) {
        requestReconnect(using: modelContext, withoutPersistentTmux: false)
    }

    func requestReconnectWithoutTmux(using modelContext: ModelContext) {
        requestReconnect(using: modelContext, withoutPersistentTmux: true)
    }

    private func requestReconnect(using modelContext: ModelContext, withoutPersistentTmux: Bool) {
        showReconnectPrompt = false
        pendingTmuxRecoveryResult = nil
        if withoutPersistentTmux {
            bypassPersistentTmuxForNextConnect = true
        }
        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for _ in 0..<20 where self.outputTask != nil {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard self.outputTask == nil else {
                let message = "Reconnect is still waiting for the previous session to close."
                self.pendingReconnectContainer = modelContext.container
                self.pendingReconnectWithoutPersistentTmux = withoutPersistentTmux
                self.statusText = message
                self.connectionReport.lastStatus = message
                self.connectionReport.lastError = nil
                self.showReconnectPrompt = true
                return
            }
            self.connect(using: modelContext)
        }
    }

    private func resumePendingReconnectIfNeeded() {
        guard let container = pendingReconnectContainer else { return }
        guard outputTask == nil, !isConnected, !userInitiatedDisconnect else { return }

        let withoutPersistentTmux = pendingReconnectWithoutPersistentTmux
        if shouldAutoReconnectOnResume {
            guard autoResumeReconnectBudget.consume() else {
                shouldAutoReconnectOnResume = false
                pendingReconnectContainer = nil
                pendingReconnectWithoutPersistentTmux = false
                return
            }
        }
        pendingReconnectContainer = nil
        pendingReconnectWithoutPersistentTmux = false
        showReconnectPrompt = false
        if withoutPersistentTmux {
            bypassPersistentTmuxForNextConnect = true
        }
        connect(using: ModelContext(container))
    }

    func recordActivity(at date: Date = Date()) {
        lastActivityDate = date
    }

    func hasExceededIdleTimeout(_ timeout: TimeInterval, now: Date = Date()) -> Bool {
        now.timeIntervalSince(lastActivityDate) >= timeout
    }

    // MARK: - Passphrase

    private func requestPassphrase(for key: KeyPrompt) async -> String? {
        if let cached = KeyUnlockCache.shared.passphrase(for: key.keychainID) {
            return cached
        }

        let weakSelf = WeakBox(self)
        return await withTaskCancellationHandler(
            operation: {
                await withCheckedContinuation { continuation in
                    passphraseContinuation = continuation
                    if Task.isCancelled {
                        passphraseContinuation?.resume(returning: nil)
                        passphraseContinuation = nil
                        passphrasePrompt = nil
                        return
                    }
                    passphraseEntry = ""
                    passphrasePrompt = PassphrasePrompt(
                        keychainID: key.keychainID,
                        message: "Enter passphrase for \(key.displayName)"
                    )
                }
            },
            onCancel: {
                Task { @MainActor in
                    weakSelf.value?.cancelPassphrase()
                }
            })
    }

    func submitPassphrase() {
        guard let prompt = passphrasePrompt else { return }
        let keyID = prompt.keychainID
        KeyUnlockCache.shared.storePassphrase(passphraseEntry, for: keyID)
        passphrasePrompt = nil
        passphraseContinuation?.resume(returning: passphraseEntry)
        passphraseContinuation = nil
    }

    func cancelPassphrase() {
        passphrasePrompt = nil
        passphraseContinuation?.resume(returning: nil)
        passphraseContinuation = nil
    }

    func clearPassphraseCache() {
        KeyUnlockCache.shared.clearAll()
    }

    // MARK: - Demo Mode

    private var isDemoModeEnabled: Bool {
        isDemoModeEnabledProvider()
    }

    private func seedDemoOutputIfNeeded() {
        guard !didSeedDemoOutput else { return }
        didSeedDemoOutput = true

        feedDemoLines(
            [
                "\u{1b}[36mTermex Demo\u{1b}[0m",
                "\u{1b}[90mSimulated session. No network connection is made.\u{1b}[0m",
                "",
                "Host: \u{1b}[1mdemo.termex.app\u{1b}[0m",
                "User: \u{1b}[1mdemo-user\u{1b}[0m",
                "",
                "Try: \u{1b}[32mhelp\u{1b}[0m, \u{1b}[32mstatus\u{1b}[0m, \u{1b}[32mversion\u{1b}[0m, \u{1b}[32mls\u{1b}[0m, \u{1b}[32muptime\u{1b}[0m, \u{1b}[32mwhoami\u{1b}[0m, \u{1b}[32mclear\u{1b}[0m",
                ""
            ]
        )
        feedDemoText(demoPrompt)
    }

    private func handleDemoInput(_ data: ArraySlice<UInt8>) {
        for byte in data {
            switch byte {
            case 13:
                demoIgnoreNextLineFeed = true
                submitDemoCommand()
            case 10:
                if demoIgnoreNextLineFeed {
                    demoIgnoreNextLineFeed = false
                    continue
                }
                submitDemoCommand()
            case 8, 127:
                guard !demoCommandBuffer.isEmpty else { continue }
                demoCommandBuffer.removeLast()
                terminalController.feed(bytes: [0x08, 0x20, 0x08][0...])
            case 32...126:
                demoCommandBuffer.append(Character(UnicodeScalar(byte)))
                terminalController.feed(bytes: [byte][0...])
            default:
                continue
            }
        }
    }

    private func submitDemoCommand() {
        feedDemoText("\r\n")

        let trimmed = demoCommandBuffer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        demoCommandBuffer = ""

        if trimmed.isEmpty {
            feedDemoText(demoPrompt)
            return
        }

        switch trimmed {
        case "help":
            feedDemoText("Available commands: help, status, version, ls, uptime, whoami, clear\r\n")
        case "status":
            feedDemoText("\u{1b}[32m●\u{1b}[0m System status: Nominal\r\n")
            feedDemoText("CPU: 12% | RAM: 2.4GB / 8GB | Net: 120ms\r\n")
        case "version":
            feedDemoText("Termex SSH Client v3.0.0 (Demo Mode Simulator)\r\n")
        case "ls":
            feedDemoText("total 24\r\n")
            feedDemoText("drwxr-xr-x  4 user  staff   128 Apr  3 10:00 .\r\n")
            feedDemoText("drwxr-xr-x 40 user  staff  1280 Apr  3 10:00 ..\r\n")
            feedDemoText("-rw-r--r--  1 user  staff   456 Apr  3 09:45 README.md\r\n")
            feedDemoText("-rwxr-xr-x  1 user  staff  8192 Apr  3 08:30 app.sh\r\n")
        case "uptime":
            feedDemoText(" 10:24:12 up 14 days, 22:45,  1 user,  load average: 0.12, 0.08, 0.05\r\n")
        case "whoami":
            feedDemoText("demo-user\r\n")
        case "clear":
            terminalController.reset()
        default:
            feedDemoText("-bash: \(trimmed): command not found\r\n")
        }

        feedDemoText(demoPrompt)
    }

    private func feedDemoText(_ text: String) {
        let bytes = Array(text.utf8)
        terminalController.feed(bytes: bytes[bytes.startIndex...])
    }

    private func feedDemoLines(_ lines: [String]) {
        feedDemoText(lines.joined(separator: "\r\n") + "\r\n")
    }

    // MARK: - Status

    private func clearTransientStatus(after delay: TimeInterval) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, self.sessionBadge == .reconnected else { return }
            self.statusText = nil
        }
    }

    private func consumeRuntimeTmuxMarkersIfNeeded(from chunk: [UInt8]) -> [UInt8] {
        guard !chunk.isEmpty else { return chunk }
        guard TmuxAttachMonitor.mayContainMarker(chunk) else { return chunk }
        let resolution = TmuxAttachMonitor.resolve(buffer: chunk)
        if resolution.startupCommandFailed {
            pendingTmuxStartupCommandFailure = true
            presentStartupCommandFailureIfNeeded()
        }
        return resolution.cleanedBuffer
    }

    private func presentStartupCommandFailureIfNeeded() {
        guard pendingTmuxStartupCommandFailure, !didPresentTmuxStartupCommandFailure else { return }
        didPresentTmuxStartupCommandFailure = true
        pendingTmuxStartupCommandFailure = false
        connectionReport.lastError = "Startup command failed in the persistent tmux session."
        recordEvent(
            kind: "tmux.startup.failed",
            message: "Startup command failed after tmux attached."
        )
        errorMessage = "Startup command failed after tmux attached."
    }

    private func tmuxFailurePresentation(for result: TmuxAttachResult) -> (
        statusText: String,
        lastStatus: String,
        lastError: String,
        eventKind: String,
        eventMessage: String
    ) {
        switch result {
        case .attached:
            return (
                "Attached to tmux session.",
                "tmux attached",
                "",
                "tmux.attach.success",
                "Persistent tmux session attached."
            )
        case .tmuxMissing:
            return (
                "tmux is not installed on this server.",
                "tmux missing",
                "Persistent tmux requires tmux to be installed on the remote host.",
                "tmux.attach.tmuxMissing",
                "Persistent tmux is unavailable because tmux is not installed on the remote host."
            )
        case .attachFailed:
            return (
                "Failed to restore tmux session.",
                "tmux attach failed",
                "Persistent tmux session could not be attached.",
                "tmux.attach.failed",
                "Persistent tmux session could not be attached."
            )
        case .workingDirectoryMissing:
            return (
                "tmux start directory is missing.",
                "tmux directory missing",
                "The configured tmux working directory does not exist on the remote host.",
                "tmux.attach.directoryMissing",
                "Persistent tmux working directory is missing on the remote host."
            )
        case .startupCommandFailed:
            return (
                "tmux startup command failed.",
                "tmux startup failed",
                "The startup command failed inside the persistent tmux session.",
                "tmux.attach.startupFailed",
                "Persistent tmux startup command failed."
            )
        }
    }
}
