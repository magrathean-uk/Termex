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

private let log = Logger(subsystem: "com.magrathean.Termex", category: "TerminalSession")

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
    private var didSeedDemoOutput = false
    private var demoCommandBuffer = ""
    private var demoIgnoreNextLineFeed = false
    private let demoPrompt = "$ "
    private let demoSupportedCommands: Set<String> = ["help", "status", "version"]
    /// One-shot password override for retry-with-password auto-fix
    private var overridePassword: String?

    enum EnvironmentalStatus {
        case good, moderate, poor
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
    }

    var title: String {
        server.displayName
    }

    // MARK: - Connection

    /// Retry connection with a user-supplied password (auth failure auto-fix)
    func connectWithPassword(_ password: String, using modelContext: ModelContext) {
        overridePassword = password
        connect(using: modelContext)
    }

    func connect(using modelContext: ModelContext) {
        guard outputTask == nil else { return }

        if isDemoModeEnabled {
            statusText = nil
            seedDemoOutputIfNeeded()
            return
        }

        userInitiatedDisconnect = false
        shouldAutoReconnectOnResume = false
        backgroundDisconnectMessagePending = false
        showReconnectPrompt = false
        connectionError = nil
        errorMessage = nil
        forwardError = nil
        sessionBadge = nil
        reconnectTask?.cancel()
        stallWatchdogTask?.cancel()
        let passwordOverride = overridePassword
        overridePassword = nil
        statusText = reconnectAttempt > 0 ? "Reconnecting (attempt \(reconnectAttempt))..." : "Connecting..."
        let serverSnapshot = ServerSnapshot(server: server)
        let container = modelContext.container
        let settings = AppSettings.shared
        let interval = settings.keepAliveEnabled ? TimeInterval(settings.keepAliveInterval) : nil
        let timeout = TimeInterval(settings.connectionTimeout)
        let selfBox = WeakBox(self)

        outputTask = Task.detached(priority: .userInitiated) { [serverSnapshot, container, interval, timeout, selfBox, passwordOverride] in
            guard let self = selfBox.value else { return }
            defer {
                Task { @MainActor in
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
            defer {
                context.autosaveEnabled = false
            }
            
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
                    let resumedConnection = self.shouldAutoReconnectOnResume
                    self.session = session
                    self.isConnected = true
                    self.sessionBadge = resumedConnection ? .reconnected : .connected
                    self.connectionReport.lastStatus = "Connected"
                    self.statusText = resumedConnection ? "Reconnected." : nil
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
                    if resumedConnection {
                        self.clearTransientStatus(after: 2.5)
                    }
                }

                await self.restoreForwards(using: config, server: serverSnapshot)

                for await chunk in session.output {
                    if Task.isCancelled { break }

                    await MainActor.run {
                        self.lastActivityDate = Date()
                        self.terminalController.feed(bytes: chunk[chunk.startIndex...])
                        if self.statusText != nil {
                            self.statusText = nil
                        }
                    }
                }

                // Output stream ended — if this wasn't user-initiated, show reconnect option
                if !Task.isCancelled {
                    await MainActor.run {
                        self.stopStallWatchdog()
                        if !self.userInitiatedDisconnect {
                            self.isConnected = false
                            self.showReconnectPrompt = !self.appInBackground
                            self.backgroundDisconnectMessagePending = self.appInBackground
                            if self.appInBackground {
                                self.shouldAutoReconnectOnResume = true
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
        connectionReport.lastStatus = "Disconnected"
        connectionError = nil
        errorMessage = nil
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
        // Auto connect only if we were previously connected.
        // It relies on app backgrounding to set the backgroundDisconnectMessagePending or similar context,
        // but we can just attempt to connect if the view is in the foreground and not connected.
        let msg = "\u{1b}[36m[Network restored. Attempting to reconnect...]\u{1b}[0m\r\n"
        let bytes = Array(msg.utf8)
        terminalController.feed(bytes: bytes[bytes.startIndex...])
        scheduleReconnect(using: modelContext, status: "Network restored...")
    }

    // MARK: - Port Forwarding

    private func restoreForwards(using config: ResolvedHostConfig?, server: ServerSnapshot)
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

        let manualForwards = await MainActor.run {
            activeForwards.filter { $0.source == .manual }.map { $0.forward }
        }

        await MainActor.run {
            activeForwards.removeAll()
        }

        var failedCount = 0

        // Helper to start and append a forward
        let attemptStart = { (forward: SSHForward, source: ForwardSource) in
            do {
                guard let host = self.cachedHost, let auth = self.cachedAuth else {
                    failedCount += 1
                    return
                }
                
                let handle = try await SSHClient.shared.startForward(
                    on: host,
                    auth: auth,
                    forward: forward,
                    proxyHops: self.cachedProxyHops,
                    forwardAgent: self.forwardAgentEnabled,
                    agentProvider: self.cachedAgentProvider,
                    keepAliveInterval: self.keepAliveInterval
                )
                await MainActor.run {
                    self.activeForwards.append(ForwardSession(handle: handle, forward: forward, source: source))
                }
            } catch {
                failedCount += 1
                log.error("Failed to start forward \(forward.bindPort): \(error)")
            }
        }

        for forward in newConfigForwards {
            await attemptStart(forward, .config)
        }
        for forward in manualForwards {
            await attemptStart(forward, .manual)
        }
        
        if failedCount > 0 {
            let total = newConfigForwards.count + manualForwards.count
            await MainActor.run {
                forwardError = "Failed to start \(failedCount) of \(total) port forward(s). Check logs for details."
            }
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
        } catch {
            let diagnostic = SSHDiagnostic.from(error)
            forwardError = "\(diagnostic.summary) \(diagnostic.suggestion)"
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
                log.info("Forward \(session.forward.bindPort) became inactive")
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
            await MainActor.run {
                activeForwards = []
            }
            return
        }
        let host =
            cachedHost
            ?? SSHHost(hostname: server.hostname, port: server.port, username: server.username)
        for session in activeForwards {
            await SSHClient.shared.stopForward(on: host, handle: session.handle)
        }
        await MainActor.run {
            activeForwards = []
        }
    }

    private func scheduleReconnect(using modelContext: ModelContext, status: String) {
        guard !isDemoModeEnabled, !userInitiatedDisconnect, !isConnected, outputTask == nil else { return }

        reconnectTask?.cancel()
        reconnectAttempt += 1
        let attempt = reconnectAttempt
        let delaySeconds = min(pow(2.0, Double(max(0, attempt - 1))), 60.0)
        statusText = attempt > 1 ? "Reconnecting (attempt \(attempt))..." : status

        reconnectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if delaySeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            }
            guard !Task.isCancelled,
                  !self.userInitiatedDisconnect,
                  !self.isConnected,
                  self.outputTask == nil else { return }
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
