import AgentKit
import ConfigKit
import Crypto
@preconcurrency import NIOSSH
import SSHCore
import SwiftData
import SwiftUI
import TerminalKit
import UIKit
import os

@MainActor @Observable
final class TerminalSessionViewModel {
    let server: ServerProfile
    let terminalController = TerminalController()

    var errorMessage: String?
    var connectionError: Error?
    private(set) var statusText: String?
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
    private var backgroundDisconnectMessagePending = false

    private var session: SSHShellSession?
    private nonisolated(unsafe) var outputTask: Task<Void, Never>?
    private nonisolated(unsafe) var disconnectTask: Task<Void, Never>?
    private nonisolated(unsafe) var reconnectTask: Task<Void, Never>?
    private nonisolated(unsafe) var stallWatchdogTask: Task<Void, Never>?
    private nonisolated(unsafe) var pendingTmuxAttachTask: Task<Void, Never>?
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
    private var pendingTmuxAttachMode: PendingTmuxAttachMode = .none
    private var pendingTmuxAttachOutputBuffer: [UInt8] = []
    private var hasConfirmedPersistentTmux = false
    private var didSeedDemoOutput = false
    private var demoCommandBuffer = ""
    private var demoIgnoreNextLineFeed = false
    private let tmuxAttachSuccessMarkerBytes = [UInt8](TmuxSessionPlan.attachSuccessMarker.utf8)
    private let tmuxAttachFailureMarkerBytes = [UInt8](TmuxSessionPlan.attachFailureMarker.utf8)
    private let demoPrompt = "$ "
    private let demoSupportedCommands: Set<String> = ["help", "status", "version"]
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

    init(server: ServerProfile) {
        self.server = server
        self.connectionReport = ConnectionReport(serverName: server.displayName)
    }
    
    deinit {
        outputTask?.cancel()
        disconnectTask?.cancel()
        reconnectTask?.cancel()
        stallWatchdogTask?.cancel()
        pendingTmuxAttachTask?.cancel()
    }

    var title: String {
        server.displayName
    }

    var canResumePersistentTmux: Bool {
        server.usePersistentTmux && hasConfirmedPersistentTmux
    }

    // MARK: - Connection

    /// Retry connection with a user-supplied password (auth failure auto-fix)
    func connectWithPassword(_ password: String, using modelContext: ModelContext) {
        overridePassword = password
        connect(using: modelContext)
    }

    func connect(using modelContext: ModelContext) {
        guard outputTask == nil else { return }
        guard !isConnected else { return }

        if isDemoModeEnabled {
            statusText = nil
            seedDemoOutputIfNeeded()
            return
        }

        userInitiatedDisconnect = false
        let reconnectingFromResume = shouldAutoReconnectOnResume
        shouldAutoReconnectOnResume = false
        backgroundDisconnectMessagePending = false
        showReconnectPrompt = false
        connectionError = nil
        errorMessage = nil
        forwardError = nil
        sessionBadge = nil
        pendingTmuxAttachMode = .none
        pendingTmuxAttachOutputBuffer = []
        pendingTmuxAttachTask?.cancel()
        pendingTmuxAttachTask = nil
        reconnectTask?.cancel()
        stallWatchdogTask?.cancel()
        let passwordOverride = overridePassword
        overridePassword = nil
        statusText = reconnectAttempt > 0 ? "Reconnecting (attempt \(reconnectAttempt))..." : "Connecting..."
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
        let timeout = TimeInterval(settings.connectionTimeout)
        outputTask = Task(priority: .userInitiated) { [serverSnapshot, container, interval, timeout, passwordOverride, reconnectingFromResume, weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor in
                    self.pendingTmuxAttachTask?.cancel()
                    self.pendingTmuxAttachTask = nil
                    self.pendingTmuxAttachOutputBuffer = []
                    self.outputTask = nil
                    self.session = nil
                    self.isConnected = false
                    self.stopStallWatchdog()
                    if self.backgroundTaskID != .invalid {
                        UIApplication.shared.endBackgroundTask(self.backgroundTaskID)
                        self.backgroundTaskID = .invalid
                    }
                }
            }

            let context = ModelContext(container)
            context.autosaveEnabled = false
            
            let keyResolver = KeyMaterialResolver(
                requestPassphrase: { prompt in
                    await self.requestPassphrase(for: prompt)
                }
            )

            do {
                let config = try resolveConfig(for: serverSnapshot)
                let connectionReport = buildConnectionReport(
                    server: serverSnapshot,
                    config: config,
                    keepAliveInterval: interval
                )
                let authOutcome = try await resolveAuthentication(
                    server: serverSnapshot,
                    config: config,
                    context: context,
                    keyResolver: keyResolver,
                    passwordOverride: passwordOverride
                )
                let proxyOutcome = try await resolveProxyHops(
                    from: config,
                    server: serverSnapshot,
                    context: context,
                    keyResolver: keyResolver
                )
                let passphraseLookup = await MainActor.run { KeyUnlockCache.shared.allPassphrases() }
                let agentProvider = makeAgentProvider(
                    config: config,
                    context: context,
                    passphraseLookup: passphraseLookup
                )
                let unlockFailures = authOutcome.unlockFailures + proxyOutcome.unlockFailures
                if !unlockFailures.isEmpty {
                    await MainActor.run {
                        for failure in unlockFailures {
                            KeyUnlockCache.shared.clear(id: failure.keychainID)
                        }
                    }
                }
                let forwardAgent = config?.forwardAgent ?? false

                let auth = authOutcome.auth
                let proxyHops = proxyOutcome.hops
                let host = SSHHost(
                    hostname: config?.hostName ?? serverSnapshot.hostname,
                    port: config?.port ?? serverSnapshot.port,
                    username: config?.user ?? serverSnapshot.username
                )
                await MainActor.run {
                    self.recordEvent(
                        kind: "auth.success",
                        message: "Authenticated to \(host.username)@\(host.hostname):\(host.port)."
                    )
                }

                let tmuxConfig = self.server.tmuxSessionConfig
                if self.server.usePersistentTmux {
                    await MainActor.run {
                        self.statusText = "Preparing persistent tmux session…"
                    }
                    let prepareScript = TmuxSessionPlan.prepareScript(for: tmuxConfig)
                    let prepareResult = try await self.executeRemoteCommand(
                        prepareScript,
                        using: context,
                        passwordOverride: passwordOverride
                    )
                    let expectedReadyLine = "READY:\(TmuxSessionPlan.sessionName(for: tmuxConfig))"
                    let hasReady = prepareResult
                        .split(whereSeparator: \.isNewline)
                        .contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == expectedReadyLine })
                    if !hasReady {
                        throw NSError(
                            domain: "Termex",
                            code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "Persistent tmux session did not report readiness."]
                        )
                    }
                    await MainActor.run {
                        self.recordEvent(
                            kind: "tmux.ready",
                            message: "Persistent tmux session \(TmuxSessionPlan.sessionName(for: tmuxConfig)) is ready."
                        )
                    }
                }

                try Task.checkCancellation()
                await MainActor.run {
                    self.cachedHost = host
                    self.cachedAuth = auth
                    self.cachedProxyHops = proxyHops
                    self.cachedAgentProvider = agentProvider
                    self.forwardAgentEnabled = forwardAgent
                    self.keepAliveInterval = interval
                    self.connectionReport = connectionReport
                    self.connectionReport.effectiveHost = "\(host.username)@\(host.hostname):\(host.port)"
                    self.connectionReport.authSummary = authSummary(auth)
                    self.connectionReport.proxySummary = proxyHops.isEmpty ? "Direct" : proxyHops.map { "\($0.host.username)@\($0.host.hostname):\($0.host.port)" }.joined(separator: " -> ")
                }

                let termSize = await MainActor.run { self.terminalController.terminalSize }
                let session = try await SSHClient.shared.openShell(
                    on: host,
                    auth: auth,
                    proxyHops: proxyHops,
                    forwardAgent: forwardAgent,
                    agentProvider: agentProvider,
                    timeout: timeout,
                    keepAliveInterval: interval,
                    initialColumns: termSize?.columns ?? 80,
                    initialRows: termSize?.rows ?? 24
                )
                try Task.checkCancellation()
                await MainActor.run {
                    self.pendingTmuxAttachTask?.cancel()
                    let resumedConnection = reconnectingFromResume
                    self.session = session
                    self.lastActivityDate = Date()
                    self.reconnectAttempt = 0
                    if let banner = session.bannerMessage, !banner.isEmpty {
                        let bannerBytes = Array(banner.utf8)
                        self.terminalController.feed(bytes: bannerBytes[bannerBytes.startIndex...])
                    }
                    self.backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "TermexSSH") {
                        UIApplication.shared.endBackgroundTask(self.backgroundTaskID)
                        self.backgroundTaskID = .invalid
                    }
                    self.startStallWatchdog()
                    if self.server.usePersistentTmux {
                        self.beginPendingTmuxAttach(resumedConnection: resumedConnection)
                        self.sendSnippet(TmuxSessionPlan.attachCommand(for: tmuxConfig))
                    } else {
                        self.finishTransportConnection(resumedConnection: resumedConnection)
                        if let startup = self.startupCommand {
                            self.sendSnippet(startup)
                        }
                    }
                    }

                await self.restoreForwards(
                    using: config,
                    server: serverSnapshot,
                    isRecovery: reconnectingFromResume
                )

                for await chunk in session.output {
                    if Task.isCancelled { break }

                    await MainActor.run {
                        self.lastActivityDate = Date()
                        let displayChunk = self.resolvePendingTmuxAttachIfNeeded(from: chunk)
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
                            self.isConnected = false
                            self.showReconnectPrompt = !self.appInBackground
                            self.backgroundDisconnectMessagePending = self.appInBackground
                            self.shouldAutoReconnectOnResume = self.appInBackground || self.server.usePersistentTmux
                            self.recordEvent(
                                kind: "network.lost",
                                message: self.appInBackground
                                    ? "Connection paused while the app was in the background."
                                    : "Connection closed unexpectedly."
                            )
                            if self.appInBackground {
                                self.statusText = "Session paused in background. Reconnecting when the app becomes active..."
                                self.sessionBadge = .paused
                                self.connectionReport.lastStatus = "Paused in background"
                            }
                            let msg: String
                            if self.appInBackground {
                                msg = "\r\n\u{1b}[33m[Connection paused while app was in background]\u{1b}[0m\r\n"
                            } else {
                                msg = "\r\n\u{1b}[31m[Connection closed]\u{1b}[0m\r\n"
                            }
                            let bytes = Array(msg.utf8)
                            self.terminalController.feed(bytes: bytes[bytes.startIndex...])

                            if self.shouldAutoReconnectOnResume {
                                self.outputTask = nil
                                if self.server.usePersistentTmux && !self.appInBackground {
                                    self.statusText = "Connection ended. Reconnecting to persistent tmux session..."
                                    self.scheduleReconnect(using: modelContext, status: "Reconnecting...", allowActiveOutputTask: true)
                                }
                            }
                        }
                    }
                }
            } catch is CancellationError {
                return
            } catch let sshError as NIOSSHError {
                await MainActor.run {
                    self.stopStallWatchdog()
                    self.connectionError = sshError
                    self.errorMessage = nil
                    self.statusText = nil
                    self.pendingTmuxAttachMode = .none
                    self.pendingTmuxAttachTask?.cancel()
                    self.pendingTmuxAttachTask = nil
                    self.pendingTmuxAttachOutputBuffer = []
                    self.sessionBadge = .error
                    self.connectionReport.lastStatus = "Failed"
                    self.connectionReport.lastError = SSHDiagnostic.from(sshError).summary
                }
            } catch {
                await MainActor.run {
                    self.stopStallWatchdog()
                    self.connectionError = error
                    self.errorMessage = nil
                    self.statusText = nil
                    self.pendingTmuxAttachMode = .none
                    self.pendingTmuxAttachTask?.cancel()
                    self.pendingTmuxAttachTask = nil
                    self.pendingTmuxAttachOutputBuffer = []
                    self.sessionBadge = .error
                    self.connectionReport.lastStatus = "Failed"
                    self.connectionReport.lastError = SSHDiagnostic.from(error).summary
                }
            }
        }
    }

    func disconnect() {
        userInitiatedDisconnect = true
        shouldAutoReconnectOnResume = false
        backgroundDisconnectMessagePending = false
        isConnected = false
        statusText = nil
        showReconnectPrompt = false
        sessionBadge = nil
        pendingTmuxAttachMode = .none
        pendingTmuxAttachTask?.cancel()
        pendingTmuxAttachTask = nil
        pendingTmuxAttachOutputBuffer = []
        connectionReport.lastStatus = "Disconnected"
        connectionError = nil
        errorMessage = nil
        recordEvent(kind: "disconnect.manual", message: "Disconnected by user.")
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
        reconnectTask?.cancel()
        reconnectAttempt = 0
        stallWatchdogTask?.cancel()
        outputTask?.cancel()
        outputTask = nil
        
        if isDemoModeEnabled {
            clearCachedAuthMaterial()
            return
        }
        
        let currentSession = session
        session = nil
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
            await SSHClient.shared.disconnect(
                host: host,
                proxyHops: proxyHops,
                forwardAgent: forwardAgent
            )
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

    // MARK: - I/O

    private var startupCommand: String? {
        let command = server.startupCommand?.trimmingCharacters(in: .whitespacesAndNewlines)
        return command?.isEmpty == false ? command : nil
    }

    func send(_ data: ArraySlice<UInt8>) {
        if isDemoModeEnabled {
            handleDemoInput(data)
            return
        }
        guard let session else { return }
        let payload = Data(data)
        Task {
            try? await session.send(payload)
        }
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

    func executeRemoteCommand(
        _ command: String,
        using modelContext: ModelContext,
        passwordOverride: String? = nil
    ) async throws -> String {
        guard !isDemoModeEnabled else {
            return "READY"
        }

        Log.sessionDebug("executeRemoteCommand start server=\(self.server.displayName) bytes=\(command.count)", serverID: server.id)
        let serverSnapshot = ServerSnapshot(server: server)
        let context = ModelContext(modelContext.container)
        context.autosaveEnabled = false
        let keyResolver = KeyMaterialResolver(
            requestPassphrase: { prompt in
                await self.requestPassphrase(for: prompt)
            }
        )

        let config = try resolveConfig(for: serverSnapshot)
        let authOutcome = try await resolveAuthentication(
            server: serverSnapshot,
            config: config,
            context: context,
            keyResolver: keyResolver,
            passwordOverride: passwordOverride
        )
        let proxyOutcome = try await resolveProxyHops(
            from: config,
            server: serverSnapshot,
            context: context,
            keyResolver: keyResolver
        )
        let passphraseLookup = await MainActor.run { KeyUnlockCache.shared.allPassphrases() }
        let agentProvider = makeAgentProvider(
            config: config,
            context: context,
            passphraseLookup: passphraseLookup
        )
        let forwardAgent = config?.forwardAgent ?? false
        let host = SSHHost(
            hostname: config?.hostName ?? serverSnapshot.hostname,
            port: config?.port ?? serverSnapshot.port,
            username: config?.user ?? serverSnapshot.username
        )
        let session = try await SSHClient.shared.openShell(
            on: host,
            auth: authOutcome.auth,
            proxyHops: proxyOutcome.hops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            timeout: 20,
            keepAliveInterval: nil,
            initialColumns: 80,
            initialRows: 24
        )
        defer {
            Task {
                await session.close()
                await SSHClient.shared.disconnect(
                    host: host,
                    proxyHops: proxyOutcome.hops,
                    forwardAgent: forwardAgent
                )
            }
        }

        let outputTask = Task<String, Never> {
            var output = Data()
            for await chunk in session.output {
                output.append(contentsOf: chunk)
            }
            return String(decoding: output, as: UTF8.self)
        }

        try await session.send(command + "\nexit\n")
        let output = await outputTask.value

        Log.sessionDebug("executeRemoteCommand success server=\(self.server.displayName) bytes=\(output.count)", serverID: server.id)
        return output
    }

    // MARK: - Background Lifecycle

    func applicationDidEnterBackground() {
        appInBackground = true
        if AppSettings.shared.passphraseLifetime == .session {
            KeyUnlockCache.shared.clearAll()
        }
        guard !isDemoModeEnabled, isConnected || outputTask != nil else { return }
        shouldAutoReconnectOnResume = true
        sessionBadge = .paused
    }

    func applicationDidBecomeActive(using modelContext: ModelContext) {
        appInBackground = false
        guard !isDemoModeEnabled, !userInitiatedDisconnect else { return }

        if isConnected {
            statusText = nil
            shouldAutoReconnectOnResume = false
            backgroundDisconnectMessagePending = false
            sessionBadge = .connected
            return
        }

        guard shouldAutoReconnectOnResume, outputTask == nil else { return }

        if backgroundDisconnectMessagePending {
            let resumeMsg = "\u{1b}[36m[Attempting to resume SSH session]\u{1b}[0m\r\n"
            let bytes = Array(resumeMsg.utf8)
            terminalController.feed(bytes: bytes[bytes.startIndex...])
            backgroundDisconnectMessagePending = false
        }
        scheduleReconnect(using: modelContext, status: "Reconnecting...")
    }

    func networkDidRestore(using modelContext: ModelContext) {
        // If we are already connected, we're good
        if isConnected { return }
        // If we are actively connecting, let it finish
        if outputTask != nil { return }
        // Don't auto connect if user explicitly disconnected
        if userInitiatedDisconnect { return }
        // Reconnect only when the session was already expected to survive interruptions.
        if !shouldAutoReconnectOnResume { return }
        // Auto connect only if we were previously connected.
        // It relies on app backgrounding to set the backgroundDisconnectMessagePending or similar context,
        // but we can just attempt to connect if the view is in the foreground and not connected.
        let msg = "\u{1b}[36m[Network restored. Attempting to reconnect...]\u{1b}[0m\r\n"
        let bytes = Array(msg.utf8)
        terminalController.feed(bytes: bytes[bytes.startIndex...])
        scheduleReconnect(using: modelContext, status: "Network restored...")
    }

    // MARK: - Port Forwarding

    private func restoreForwards(
        using config: ResolvedHostConfig?,
        server: ServerSnapshot,
        isRecovery: Bool
    )
        async
    {
        var newConfigForwards = configForwards(from: config)

        for pf in server.portForwards {
            let kind: SSHForwardKind
            switch pf.type {
            case .local: kind = .local
            case .remote: kind = .remote
            case .dynamic: kind = .dynamic
            }
            let forward = SSHForward(
                kind: kind,
                bindAddress: pf.bindAddress,
                bindPort: pf.bindPort,
                targetHost: pf.targetAddress,
                targetPort: pf.targetPort
            )
            newConfigForwards.append(forward)
        }

        configuredForwards = newConfigForwards

        let manualForwards = activeForwards.filter { $0.source == .manual }.map { $0.forward }
        activeForwards.removeAll()

        var successfulCount = 0
        var skippedCount = 0
        var failedCount = 0

        let attemptRestore = { (forward: SSHForward, source: ForwardSource) async -> Bool in
            guard let host = self.cachedHost, let auth = self.cachedAuth else {
                let message = "Skipping \(self.describeForward(forward)) because the connection is no longer active."
                self.recordEvent(kind: "forward.skipped", message: message)
                Log.forwardError(message, serverID: self.server.id)
                return false
            }

            do {
                let handle = try await SSHClient.shared.startForward(
                    on: host,
                    auth: auth,
                    forward: forward,
                    proxyHops: self.cachedProxyHops,
                    forwardAgent: self.forwardAgentEnabled,
                    agentProvider: self.cachedAgentProvider,
                    keepAliveInterval: self.keepAliveInterval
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
                self.recordEvent(kind: "forward.failed", message: message)
                Log.forwardError(message, serverID: self.server.id)
                return false
            }
        }

        for (forward, source) in newConfigForwards.map({ ($0, ForwardSource.config) }) + manualForwards.map({ ($0, ForwardSource.manual) }) {
            let decision = ForwardRecoveryPlanner.decision(for: forward)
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
                recordEvent(kind: "forward.skipped", message: message)
                Log.forwardInfo(message, serverID: server.id)
            }
        }

        let total = newConfigForwards.count + manualForwards.count
        if failedCount > 0 || skippedCount > 0 {
            if isRecovery {
                forwardError = "Forward recovery restored \(successfulCount) of \(total); skipped \(skippedCount), failed \(failedCount)."
            } else {
                forwardError = "Started \(successfulCount) of \(total) port forward(s); skipped \(skippedCount), failed \(failedCount)."
            }
        } else if successfulCount > 0 {
            forwardError = nil
        }
    }

    @MainActor
    func startForward(_ forward: SSHForward, source: ForwardSource) async {
        if isDemoModeEnabled {
            forwardError = "Demo mode does not support live forwarding."
            return
        }
        guard let host = cachedHost, let auth = cachedAuth else {
            forwardError = "No active connection."
            return
        }
        do {
            let handle = try await SSHClient.shared.startForward(
                on: host,
                auth: auth,
                forward: forward,
                proxyHops: cachedProxyHops,
                forwardAgent: forwardAgentEnabled,
                agentProvider: cachedAgentProvider,
                keepAliveInterval: keepAliveInterval
            )
            activeForwards.append(ForwardSession(handle: handle, forward: forward, source: source))
            recordEvent(kind: "forward.start", message: "Started \(describeForward(forward)) from \(source.rawValue) configuration.")
            Log.forwardInfo("Started \(self.describeForward(forward))", serverID: server.id)
            forwardError = nil
        } catch {
            let diagnostic = SSHDiagnostic.from(error)
            forwardError = "\(diagnostic.summary) \(diagnostic.suggestion)"
            recordEvent(kind: "forward.failed", message: "Failed to start \(describeForward(forward)): \(diagnostic.summary)")
            Log.forwardError("Failed to start \(self.describeForward(forward)): \(diagnostic.summary)", serverID: server.id)
        }
    }

    @MainActor
    func updateForwardStatus() async {
        guard let host = cachedHost else { return }
        
        for i in 0..<activeForwards.count {
            let session = activeForwards[i]
            let isActive = await SSHClient.shared.isForwardActive(on: host, handle: session.handle)
            if !isActive && session.status == .active {
                activeForwards[i].status = .inactive
                Log.sessionInfo("Forward \(session.forward.bindPort) became inactive", serverID: server.id)
            } else if isActive && session.status != .active {
                activeForwards[i].status = .active
            }
        }
    }

    @MainActor
    func stopForward(_ session: ForwardSession) async {
        let host =
            cachedHost
            ?? SSHHost(hostname: server.hostname, port: server.port, username: server.username)
        await SSHClient.shared.stopForward(on: host, handle: session.handle)
        activeForwards.removeAll { $0.id == session.id }
    }

    private func stopAllForwards() async {
        if isDemoModeEnabled {
            activeForwards = []
            return
        }
        let sessions = activeForwards
        activeForwards = []
        let host =
            cachedHost
            ?? SSHHost(hostname: server.hostname, port: server.port, username: server.username)
        for session in sessions {
            await SSHClient.shared.stopForward(on: host, handle: session.handle)
        }
    }

    private func failPendingTmuxAttach(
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
        isConnected = false
        sessionBadge = .error
        showReconnectPrompt = !appInBackground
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
        let delaySeconds = min(pow(2.0, Double(max(0, attempt - 1))), 60.0)
        statusText = attempt > 1 ? "Reconnecting (attempt \(attempt))..." : status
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
                    let idleDuration = Date().timeIntervalSince(self.lastActivityDate)
                    guard idleDuration >= idleTimeout else { return }

                    self.statusText = "Session stalled"
                    self.sessionBadge = .error
                    self.showReconnectPrompt = true
                    self.connectionReport.lastStatus = "Stalled"
                    self.connectionReport.lastError = "No terminal output received for \(Int(idleTimeout / 60)) minute(s)."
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
        statusText = resumedConnection ? "Restoring tmux session..." : "Attaching tmux session..."
        sessionBadge = resumedConnection ? .paused : nil
        connectionReport.lastStatus = resumedConnection ? "Transport reconnected" : "Transport connected"
        connectionReport.lastError = nil
        pendingTmuxAttachTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            await MainActor.run {
                guard let self, self.pendingTmuxAttachMode != .none, self.session != nil else { return }
                self.failPendingTmuxAttach(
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
        }
        isConnected = true
        sessionBadge = resumedConnection ? .reconnected : .connected
        connectionReport.lastStatus = "Connected"
        connectionReport.lastError = nil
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

        pendingTmuxAttachOutputBuffer.append(contentsOf: chunk)

        if let failureMarkerRange = markerRange(tmuxAttachFailureMarkerBytes, in: pendingTmuxAttachOutputBuffer) {
            let cleaned = removingMarker(in: pendingTmuxAttachOutputBuffer, range: failureMarkerRange)
            failPendingTmuxAttach(
                statusText: "Failed to restore tmux session.",
                lastStatus: "tmux attach failed",
                lastError: "Persistent tmux session could not be attached.",
                eventKind: "tmux.attach.failed",
                eventMessage: "Persistent tmux session could not be attached."
            )
            return cleaned
        }

        if let successMarkerRange = markerRange(tmuxAttachSuccessMarkerBytes, in: pendingTmuxAttachOutputBuffer) {
            pendingTmuxAttachTask?.cancel()
            pendingTmuxAttachTask = nil
            let resumedConnection = pendingTmuxAttachMode == .resumed
            let attachedOutput = removingMarker(in: pendingTmuxAttachOutputBuffer, range: successMarkerRange)
            pendingTmuxAttachMode = .none
            pendingTmuxAttachOutputBuffer = []
            finishTransportConnection(resumedConnection: resumedConnection)
            connectionReport.lastStatus = resumedConnection
                ? "Reattached to persistent tmux session"
                : "Attached to persistent tmux session"
            return attachedOutput
        }
        return []
    }

    private func markerRange(_ marker: [UInt8], in buffer: [UInt8]) -> Range<Int>? {
        guard !marker.isEmpty, buffer.count >= marker.count else { return nil }
        let lastStart = buffer.count - marker.count
        for start in 0...lastStart where buffer[start..<(start + marker.count)].elementsEqual(marker) {
            return start..<(start + marker.count)
        }
        return nil
    }

    private func removingMarker(in buffer: [UInt8], range: Range<Int>) -> [UInt8] {
        var cleaned = buffer
        cleaned.removeSubrange(range)
        return cleaned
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
        SubscriptionManager.isDemoModeEnabled()
    }

    private func seedDemoOutputIfNeeded() {
        guard !didSeedDemoOutput else { return }
        didSeedDemoOutput = true
        
        let banner = """
        \u{1b}[36m       _                               
        \u{1b}[36m      | |_ ___ _ __ _ __ ___   _____  __
        \u{1b}[36m      | __/ _ \\ '__| '_ ` _ \\ / _ \\ \\/ /
        \u{1b}[36m      | ||  __/ |  | | | | | |  __/>  < 
        \u{1b}[36m       \\__\\___|_|  |_| |_| |_|\\___/_/\\_\\
        \u{1b}[0m
        Welcome to \u{1b}[1mTermex\u{1b}[0m Demo Mode!
        Type '\u{1b}[32mhelp\u{1b}[0m' for available commands.
        
        """
        feedDemoText(banner)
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
            feedDemoText("Termex SSH Client v1.0.0 (Demo Mode Simulator)\r\n")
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

    // MARK: - Status

    private func clearTransientStatus(after delay: TimeInterval) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, self.sessionBadge == .reconnected else { return }
            self.statusText = nil
        }
    }
}
