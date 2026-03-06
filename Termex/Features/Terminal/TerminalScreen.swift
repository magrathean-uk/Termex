import AgentKit
import Combine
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

struct TerminalScreen: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var viewModel: TerminalSessionViewModel
    @State private var showingForwards = false
    @State private var showingSnippets = false
    @State private var showingConnectionReport = false

    init(server: ServerProfile) {
        _viewModel = ObservedObject(wrappedValue: SessionStore.shared.viewModel(for: server))
    }

    var body: some View {
        TerminalSurfaceView(viewModel: viewModel, onReconnect: {
                viewModel.connect(using: modelContext)
            })
            .navigationTitle(viewModel.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSnippets = true
                    } label: {
                        Image(systemName: "text.insert")
                    }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingForwards = true
                    } label: {
                        Image(systemName: "arrow.triangle.branch")
                    }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingConnectionReport = true
                    } label: {
                        Image(systemName: "info.circle")
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    if viewModel.isConnected {
                        Button(role: .destructive) {
                            SessionStore.shared.remove(serverID: viewModel.server.id)
                        } label: {
                            Label("Disconnect", systemImage: "xmark.circle")
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
            .onAppear {
                viewModel.connect(using: modelContext)
            }
            .terminalAlerts(viewModel, onReconnect: {
                viewModel.connect(using: modelContext)
            })
            .sheet(isPresented: $showingForwards) {
                ForwardsView(viewModel: viewModel)
            }
            .sheet(isPresented: $showingSnippets) {
                SnippetsView { command in
                    viewModel.sendSnippet(command)
                }
            }
            .sheet(isPresented: $showingConnectionReport) {
                ConnectionReportView(report: viewModel.connectionReport)
            }
            .background(KnownHostsPromptPresenter(coordinator: .shared))
            // Keyboard shortcuts
            .keyboardShortcut(.escape, modifiers: [])
            .onKeyPress(.escape) {
                viewModel.send([0x1B][0...])
                return .handled
            }
    }
}

@MainActor
final class TerminalSessionViewModel: ObservableObject {
    let server: ServerProfile
    let terminalController = TerminalController()

    @Published var errorMessage: String?
    @Published var connectionError: Error?
    @Published private(set) var statusText: String?
    @Published private(set) var activeForwards: [ForwardSession] = []
    @Published var forwardError: String?
    @Published var passphrasePrompt: PassphrasePrompt?
    @Published var passphraseEntry: String = ""
    @Published private(set) var isConnected: Bool = false
    @Published var showReconnectPrompt: Bool = false
    @Published private(set) var connectionReport: ConnectionReport
    @Published private(set) var sessionBadge: SessionBadge?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var userInitiatedDisconnect = false
    private var appInBackground = false
    private var shouldAutoReconnectOnResume = false
    private var backgroundDisconnectMessagePending = false

    private var session: SSHShellSession?
    private var outputTask: Task<Void, Never>?
    private var configuredForwards: [SSHForward] = []
    private var cachedProxyHops: [SSHProxyHop] = []
    private var cachedAuth: SSHAuthentication?
    private var cachedHost: SSHHost?
    private var cachedAgentProvider: AgentIdentityProvider?
    private var forwardAgentEnabled = false
    private var keepAliveInterval: TimeInterval?
    private var passphraseContinuation: CheckedContinuation<String?, Never>?
    private var passphraseCache: [String: String] = [:]
    private let maxPassphraseCacheSize = 20
    private var didSeedDemoOutput = false
    private var demoCommandBuffer = ""
    private var demoIgnoreNextLineFeed = false
    private let demoPrompt = "$ "
    private let demoSupportedCommands: Set<String> = ["help", "status", "version"]
    /// One-shot password override for retry-with-password auto-fix
    private var overridePassword: String?

    init(server: ServerProfile) {
        self.server = server
        self.connectionReport = ConnectionReport(serverName: server.displayName)
    }
    
    deinit {
        // Cancel any active tasks
        outputTask?.cancel()
        
        // Note: Cannot call MainActor methods from deinit
        // Rely on onDisappear in the view to call disconnect() properly
        // The session will be cleaned up by SSHShellSession.deinit
    }

    var title: String {
        server.displayName
    }

    /// Retry connection with a user-supplied password (auth failure auto-fix)
    func connectWithPassword(_ password: String, using modelContext: ModelContext) {
        overridePassword = password
        connect(using: modelContext)
    }

    func markForRestoration() {
        if !isConnected && outputTask == nil {
            sessionBadge = .restoring
            statusText = "Restoring session..."
        }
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
        sessionBadge = outputTask == nil && sessionBadge == .restoring ? .restoring : nil
        let passwordOverride = overridePassword
        overridePassword = nil
        statusText = "Connecting..."
        let serverSnapshot = ServerSnapshot(server: server)
        let container = modelContext.container
        let settings = AppSettings.shared
        let interval = settings.keepAliveEnabled ? TimeInterval(settings.keepAliveInterval) : nil
        let selfBox = WeakBox(self)

        outputTask = Task.detached(priority: .userInitiated) { [serverSnapshot, container, interval, selfBox, passwordOverride] in
            guard let self = selfBox.value else { return }
            defer {
                Task { @MainActor in
                    self.outputTask = nil
                    self.isConnected = false
                    if self.backgroundTaskID != .invalid {
                        UIApplication.shared.endBackgroundTask(self.backgroundTaskID)
                        self.backgroundTaskID = .invalid
                    }
                }
            }

            let context = ModelContext(container)
            defer {
                // Ensure context is properly finalized when task completes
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
                let passphraseLookup = await MainActor.run { () -> [String: String] in
                    var merged = KeyUnlockCache.shared.allPassphrases()
                    for (keyID, passphrase) in self.passphraseCache {
                        merged[keyID] = passphrase
                    }
                    return merged
                }
                let agentProvider = makeAgentProvider(
                    config: config,
                    context: context,
                    passphraseLookup: passphraseLookup
                )
                let unlockFailures = authOutcome.unlockFailures + proxyOutcome.unlockFailures
                if !unlockFailures.isEmpty {
                    await MainActor.run {
                        for failure in unlockFailures {
                            self.passphraseCache.removeValue(forKey: failure.keychainID)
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

                let session = try await SSHClient.shared.openShell(
                    on: host,
                    auth: auth,
                    proxyHops: proxyHops,
                    forwardAgent: forwardAgent,
                    agentProvider: agentProvider,
                    keepAliveInterval: interval
                )
                try Task.checkCancellation()
                await MainActor.run {
                    let resumedConnection = self.sessionBadge == .restoring || self.shouldAutoReconnectOnResume
                    self.session = session
                    self.isConnected = true
                    self.sessionBadge = resumedConnection ? .reconnected : .connected
                    self.connectionReport.lastStatus = "Connected"
                    self.statusText = resumedConnection ? "Session restored." : nil
                    // Display SSH banner message if the server sent one
                    if let banner = session.bannerMessage, !banner.isEmpty {
                        let bannerBytes = Array(banner.utf8)
                        self.terminalController.feed(bytes: bannerBytes[bannerBytes.startIndex...])
                    }
                    // Extend background execution so the SSH keepalive can fire
                    self.backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "TermexSSH") {
                        UIApplication.shared.endBackgroundTask(self.backgroundTaskID)
                        self.backgroundTaskID = .invalid
                    }
                    if resumedConnection {
                        self.clearTransientStatus(after: 2.5)
                    }
                }

                await self.startConfigForwards(using: config, server: serverSnapshot)

                for await chunk in session.output {
                    if Task.isCancelled { break }

                    await MainActor.run {
                        self.terminalController.feed(bytes: chunk[chunk.startIndex...])
                        if self.statusText != nil {
                            self.statusText = nil
                        }
                    }
                }

                // Output stream ended — if this wasn't user-initiated, show reconnect option
                if !Task.isCancelled {
                    await MainActor.run {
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
                    self.connectionError = sshError
                    self.errorMessage = nil
                    self.statusText = nil
                    self.sessionBadge = .error
                    self.connectionReport.lastStatus = "Failed"
                    self.connectionReport.lastError = SSHDiagnostic.from(sshError).summary
                }
            } catch {
                await MainActor.run {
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
        // Cancel the output reading task
        outputTask?.cancel()
        outputTask = nil
        
        if isDemoModeEnabled {
            return
        }
        
        // Chain cleanup sequentially to avoid races between session close,
        // forward teardown, and SSH channel release.
        let currentSession = session
        session = nil
        let host = cachedHost ?? SSHHost(
            hostname: server.hostname,
            port: server.port,
            username: server.username
        )
        let proxyHops = cachedProxyHops
        let forwardAgent = forwardAgentEnabled
        
        Task {
            if let currentSession {
                await currentSession.close()
            }
            await self.stopAllForwards()
            await SSHClient.shared.disconnect(
                host: host,
                proxyHops: proxyHops,
                forwardAgent: forwardAgent
            )
        }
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

    func applicationDidEnterBackground() {
        appInBackground = true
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
        statusText = "Resuming session..."
        sessionBadge = .restoring
        connect(using: modelContext)
    }

    func resize(_ columns: Int, _ rows: Int) {
        session?.resize(columns: columns, rows: rows)
    }

    func sendSnippet(_ command: String) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let payload = Array((trimmed + "\n").utf8)
        send(payload[payload.startIndex...])
    }

    private func startConfigForwards(using config: ResolvedHostConfig?, server: ServerSnapshot)
        async
    {
        var forwards = configForwards(from: config)

        // Add server-saved port forwards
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
            forwards.append(forward)
        }

        configuredForwards = forwards
        
        // Track failures to report to user
        var failedCount = 0
        for forward in forwards {
            do {
                guard let host = cachedHost, let auth = cachedAuth else {
                    failedCount += 1
                    continue
                }
                
                let handle = try await SSHClient.shared.startForward(
                    on: host,
                    auth: auth,
                    forward: forward,
                    proxyHops: cachedProxyHops,
                    forwardAgent: forwardAgentEnabled,
                    agentProvider: cachedAgentProvider,
                    keepAliveInterval: keepAliveInterval
                )
                await MainActor.run {
                    activeForwards.append(ForwardSession(handle: handle, forward: forward, source: .config))
                }
            } catch {
                failedCount += 1
                log.error("Failed to start config forward \(forward.bindPort): \(error)")
            }
        }
        
        // Notify user if any forwards failed
        if failedCount > 0 {
            await MainActor.run {
                forwardError = "Failed to start \(failedCount) of \(forwards.count) port forward(s). Check logs for details."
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

    private func requestPassphrase(for key: KeyPrompt) async -> String? {
        if let cached = passphraseCache[key.keychainID] {
            return cached
        }
        if let cached = KeyUnlockCache.shared.passphrase(for: key.keychainID) {
            passphraseCache[key.keychainID] = cached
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
        passphraseCache[prompt.keychainID] = passphraseEntry
        
        // Keep cache bounded to prevent memory growth
        if passphraseCache.count > maxPassphraseCacheSize {
            // Remove oldest entries (simple approach: remove first entries)
            let keysToRemove = passphraseCache.keys.prefix(passphraseCache.count - maxPassphraseCacheSize + 1)
            keysToRemove.forEach { passphraseCache.removeValue(forKey: $0) }
        }
        
        KeyUnlockCache.shared.storePassphrase(passphraseEntry, for: prompt.keychainID)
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
        passphraseCache.removeAll()
    }

    private var isDemoModeEnabled: Bool {
        SubscriptionManager.isDemoModeEnabled()
    }

    private func seedDemoOutputIfNeeded() {
        guard !didSeedDemoOutput else { return }
        didSeedDemoOutput = true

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

        let trimmed = demoCommandBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        demoCommandBuffer = ""

        if let token = trimmed.split(whereSeparator: \.isWhitespace).first,
           demoSupportedCommands.contains(token.lowercased())
        {
            feedDemoText("DEMO MODE\r\n")
        }

        feedDemoText(demoPrompt)
    }

    private func feedDemoText(_ text: String) {
        let bytes = Array(text.utf8)
        terminalController.feed(bytes: bytes[bytes.startIndex...])
    }

    private func clearTransientStatus(after delay: TimeInterval) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, self.sessionBadge == .reconnected else { return }
            self.statusText = nil
        }
    }
}

struct PassphrasePrompt: Sendable {
    let keychainID: String
    let message: String
}

enum SessionBadge: Equatable {
    case connected
    case paused
    case restoring
    case reconnected
    case error

    var label: String {
        switch self {
        case .connected: return "Live"
        case .paused: return "Paused"
        case .restoring: return "Restoring"
        case .reconnected: return "Reconnected"
        case .error: return "Issue"
        }
    }

    var color: Color {
        switch self {
        case .connected: return .green
        case .paused: return .orange
        case .restoring: return .yellow
        case .reconnected: return .cyan
        case .error: return .red
        }
    }
}

struct ConnectionReport {
    var serverName: String
    var effectiveHost: String = "Not connected yet"
    var authSummary: String = "Unknown"
    var proxySummary: String = "Direct"
    var configSummary: String = "No SSH config override"
    var identitySummary: String = "No explicit identity files"
    var keepAliveSummary: String = "Disabled"
    var lastStatus: String = "Idle"
    var lastError: String?
}

struct ForwardSession: Identifiable {
    let id: UUID
    let handle: SSHForwardHandle
    let forward: SSHForward
    let source: ForwardSource

    init(handle: SSHForwardHandle, forward: SSHForward, source: ForwardSource) {
        self.id = handle.id
        self.handle = handle
        self.forward = forward
        self.source = source
    }
}

enum ForwardSource: String {
    case config
    case manual
}

private func buildConnectionReport(
    server: ServerSnapshot,
    config: ResolvedHostConfig?,
    keepAliveInterval: TimeInterval?
) -> ConnectionReport {
    let effectiveHost = "\(config?.user ?? server.username)@\(config?.hostName ?? server.hostname):\(config?.port ?? server.port)"
    let proxySummary = config?.proxyJump.isEmpty == false ? config?.proxyJump.joined(separator: " -> ") ?? "Direct" : "Direct"
    let configSummary = config.map {
        "alias=\($0.hostAlias), identitiesOnly=\($0.identitiesOnly.map { $0 ? "yes" : "no" } ?? "default"), forwardAgent=\($0.forwardAgent.map { $0 ? "yes" : "no" } ?? "default")"
    } ?? "No SSH config override"
    let identitySummary = config?.identityFiles.isEmpty == false ? config?.identityFiles.joined(separator: ", ") ?? "No explicit identity files" : "No explicit identity files"
    let keepAliveSummary = keepAliveInterval.map { "Every \(Int($0))s" } ?? "Disabled"

    return ConnectionReport(
        serverName: server.displayName,
        effectiveHost: effectiveHost,
        authSummary: "Resolving…",
        proxySummary: proxySummary,
        configSummary: configSummary,
        identitySummary: identitySummary,
        keepAliveSummary: keepAliveSummary,
        lastStatus: "Preparing connection",
        lastError: nil
    )
}

private func authSummary(_ auth: SSHAuthentication) -> String {
    switch auth {
    case .none:
        return "None"
    case .password:
        return "Password"
    case .keys(let materials):
        return "Keys (\(materials.count))"
    case .keysThenPassword(let keys, _):
        return "Keys then password (\(keys.count) keys)"
    }
}

private struct ConnectionReportView: View {
    let report: ConnectionReport
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Session") {
                    row("Server", report.serverName)
                    row("Status", report.lastStatus)
                    row("Effective Host", report.effectiveHost)
                    row("Authentication", report.authSummary)
                    row("Proxy", report.proxySummary)
                    row("Keep-Alive", report.keepAliveSummary)
                }

                Section("Config") {
                    row("Resolved Config", report.configSummary)
                    row("Identity Files", report.identitySummary)
                }

                if let lastError = report.lastError {
                    Section("Last Error") {
                        Text(lastError)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("Connection Report")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}

private func makeAgentProvider(
    config: ResolvedHostConfig?,
    context: ModelContext,
    passphraseLookup: [String: String]
) -> AgentIdentityProvider? {
    guard config?.forwardAgent ?? false else { return nil }
    let descriptor = FetchDescriptor<KeyRecord>(sortBy: [SortDescriptor(\.name)])
    let records = (try? context.fetch(descriptor)) ?? []
    let certificates =
        (try? context.fetch(FetchDescriptor<CertificateRecord>(sortBy: [SortDescriptor(\.name)])))
        ?? []
    let certificateLookup = Dictionary(uniqueKeysWithValues: certificates.map { ($0.id, $0) })

    let entries = buildAgentEntries(
        records: records,
        certificateLookup: certificateLookup,
        passphraseLookup: passphraseLookup
    )

    if entries.isEmpty { return nil }
    return TermexAgentProvider(entries: entries)
}

private func buildAgentEntries(
    records: [KeyRecord],
    certificateLookup: [UUID: CertificateRecord],
    passphraseLookup: [String: String]
) -> [TermexAgentProvider.Entry] {
    var entries: [TermexAgentProvider.Entry] = []
    for record in records {
        guard let keyData = LocalSecureStore.read(id: record.keychainID) else { continue }
        let passphrase = passphraseLookup[record.keychainID]
        let signer =
            (try? OpenSSHPrivateKeyParser.parseSigner(keyData, passphrase: nil))
            ?? (passphrase.flatMap {
                try? OpenSSHPrivateKeyParser.parseSigner(keyData, passphrase: $0)
            })
        guard let signer, let publicKey = try? signer.publicKeyBlob() else {
            continue
        }

        entries.append(
            TermexAgentProvider.Entry(
                publicKey: publicKey,
                keychainID: record.keychainID,
                comment: record.displayName,
                passphrase: passphrase
            ))

        let certs = record.certificateIDs.compactMap { certificateLookup[$0] }
        for cert in certs {
            entries.append(
                TermexAgentProvider.Entry(
                    publicKey: cert.publicKeyData,
                    keychainID: record.keychainID,
                    comment: cert.displayName,
                    passphrase: passphrase
                ))
        }
    }
    return entries
}
