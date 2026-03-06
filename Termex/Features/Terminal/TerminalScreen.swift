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
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var userInitiatedDisconnect = false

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

    func connect(using modelContext: ModelContext) {
        guard outputTask == nil else { return }

        if isDemoModeEnabled {
            statusText = nil
            seedDemoOutputIfNeeded()
            return
        }

        userInitiatedDisconnect = false
        showReconnectPrompt = false
        connectionError = nil
        errorMessage = nil
        forwardError = nil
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
                    self.session = session
                    self.statusText = nil
                    self.isConnected = true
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
                            self.showReconnectPrompt = true
                            let msg = "\r\n\u{1b}[31m[Connection closed]\u{1b}[0m\r\n"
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
                }
            } catch {
                await MainActor.run {
                    self.connectionError = error
                    self.errorMessage = nil
                    self.statusText = nil
                }
            }
        }
    }

    func disconnect() {
        userInitiatedDisconnect = true
        isConnected = false
        statusText = nil
        showReconnectPrompt = false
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
}

struct PassphrasePrompt: Sendable {
    let keychainID: String
    let message: String
}

private enum AuthResolutionError: LocalizedError {
    case missingPassword
    case missingKeys
    case keyUnlockFailed(String)
    case missingProxyJumpCredentials(String)

    var errorDescription: String? {
        switch self {
        case .missingPassword:
            return "Password not available for this server."
        case .missingKeys:
            return "No keys available for this server."
        case .keyUnlockFailed(let name):
            return "Failed to unlock \(name)."
        case .missingProxyJumpCredentials(let host):
            return "No saved credentials for proxy jump host \(host). Add it as a server profile or specify IdentityFile in SSH config."
        }
    }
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

private struct ServerSnapshot: Sendable {
    let id: UUID
    let name: String
    let hostname: String
    let port: Int
    let username: String
    let passwordKeychainID: String?
    let authMode: AuthMode
    let preferredKeyIDs: [String]
    let preferredCertificateIDs: [UUID]
    let identitiesOnly: Bool
    let portForwards: [PortForwardConfig]
    let jumpHostID: UUID?

    init(server: ServerProfile) {
        self.id = server.id
        self.name = server.name
        self.hostname = server.hostname
        self.port = server.port
        self.username = server.username
        self.passwordKeychainID = server.passwordKeychainID
        self.authMode = server.authMode
        self.preferredKeyIDs = server.preferredKeyIDs
        self.preferredCertificateIDs = server.preferredCertificateIDs
        self.identitiesOnly = server.identitiesOnly
        self.portForwards = server.portForwards
        self.jumpHostID = server.jumpHostID
    }

    var displayName: String {
        name.isEmpty ? hostname : name
    }
}

private struct KeyPrompt: Sendable {
    let keychainID: String
    let displayName: String
}

private struct KeyUnlockFailure: Sendable {
    let keychainID: String
    let displayName: String
}

private struct KeyResolutionResult: Sendable {
    let materials: [SSHKeyMaterial]
    let unlockFailures: [KeyUnlockFailure]
}

private struct AuthResolutionOutcome: Sendable {
    let auth: SSHAuthentication
    let unlockFailures: [KeyUnlockFailure]
}

private struct KeyMaterialResolver {
    let requestPassphrase: (KeyPrompt) async -> String?

    func loadKeyMaterials(
        records: [KeyRecord],
        certificateLookup: [UUID: CertificateRecord],
        identitiesOnly: Bool,
        preferredKeyIDs: [String],
        preferredCertificateIDs: [UUID]
    ) async -> KeyResolutionResult {
        var orderedKeys: [KeyRecord] = []
        if !preferredKeyIDs.isEmpty {
            let lookup = Dictionary(uniqueKeysWithValues: records.map { ($0.keychainID, $0) })
            orderedKeys.append(contentsOf: preferredKeyIDs.compactMap { lookup[$0] })
        }

        // Only add fallback keys if no specific keys were selected
        if !identitiesOnly && preferredKeyIDs.isEmpty {
            let maxCount = min(4, records.count)
            orderedKeys.append(contentsOf: records.prefix(maxCount))
        }

        var materials: [SSHKeyMaterial] = []
        var failures: [KeyUnlockFailure] = []
        for record in orderedKeys {
            guard let keyData = LocalSecureStore.read(id: record.keychainID) else {
                continue
            }

            let prompt = KeyPrompt(keychainID: record.keychainID, displayName: record.displayName)
            let (privateKeys, didFailPassphrase) = await resolvePrivateKeys(
                from: keyData, prompt: prompt)
            if didFailPassphrase {
                failures.append(
                    KeyUnlockFailure(keychainID: record.keychainID, displayName: record.displayName)
                )
            }
            let certIDs =
                preferredCertificateIDs.isEmpty
                ? record.certificateIDs
                : record.certificateIDs.filter { preferredCertificateIDs.contains($0) }
            let certs = certIDs.compactMap { certificateLookup[$0] }
            let certifiedKeys = certs.compactMap { certifiedKey(from: $0) }

            if !privateKeys.isEmpty {
                for privateKey in privateKeys {
                    for certifiedKey in certifiedKeys {
                        materials.append(
                            SSHKeyMaterial(privateKey: privateKey, certifiedKey: certifiedKey))
                    }
                    materials.append(SSHKeyMaterial(privateKey: privateKey))
                }
            } else {
                for certifiedKey in certifiedKeys {
                    materials.append(
                        SSHKeyMaterial(
                            keyData: keyData, passphrase: nil, certifiedKey: certifiedKey))
                }
                materials.append(SSHKeyMaterial(keyData: keyData, passphrase: nil))
            }
        }
        return KeyResolutionResult(materials: materials, unlockFailures: failures)
    }

    private func resolvePrivateKeys(from keyData: Data, prompt: KeyPrompt) async -> (
        [NIOSSHPrivateKey], Bool
    ) {
        do {
            let parsedKeys = try OpenSSHPrivateKeyParser.parseKeyVariants(keyData, passphrase: nil)
            await MainActor.run {
                KeyUnlockCache.shared.markUnlocked(id: prompt.keychainID)
            }
            return (parsedKeys, false)
        } catch OpenSSHKeyParserError.encryptedKeyUnsupported {
            // Fall through to passphrase prompt.
        } catch {
            return ([], false)
        }

        guard let passphrase = await requestPassphrase(prompt) else {
            return ([], false)
        }

        do {
            let parsedKeys = try OpenSSHPrivateKeyParser.parseKeyVariants(
                keyData, passphrase: passphrase)
            await MainActor.run {
                KeyUnlockCache.shared.storePassphrase(passphrase, for: prompt.keychainID)
            }
            return (parsedKeys, false)
        } catch {
            await MainActor.run {
                KeyUnlockCache.shared.clear(id: prompt.keychainID)
            }
            return ([], true)
        }
    }

    private func certifiedKey(from record: CertificateRecord) -> NIOSSHCertifiedPublicKey? {
        let encoded = record.publicKeyData.base64EncodedString()
        let line = ([record.certType, encoded, record.comment].compactMap { $0 }).joined(
            separator: " ")
        guard let publicKey = try? NIOSSHPublicKey(openSSHPublicKey: line) else { return nil }
        return NIOSSHCertifiedPublicKey(publicKey)
    }
}

private func resolveConfig(for server: ServerSnapshot) throws -> ResolvedHostConfig? {
    let name = server.name.trimmingCharacters(in: .whitespacesAndNewlines)
    do {
        if !name.isEmpty, let config = try ConfigStore.resolveHost(name) {
            return config
        }
        return try ConfigStore.resolveHost(server.hostname)
    } catch ConfigStoreError.missingBookmark {
        return nil
    }
}

private func loadPassword(from server: ServerSnapshot) -> String? {
    guard let id = server.passwordKeychainID,
        let data = LocalSecureStore.read(id: id),
        let password = String(data: data, encoding: .utf8)
    else {
        return nil
    }
    return password
}

private func resolveAuthentication(
    server: ServerSnapshot,
    config: ResolvedHostConfig?,
    context: ModelContext,
    keyResolver: KeyMaterialResolver,
    passwordOverride: String? = nil
) async throws -> AuthResolutionOutcome {
    let password = passwordOverride ?? loadPassword(from: server)
    let descriptor = FetchDescriptor<KeyRecord>(sortBy: [SortDescriptor(\.name)])
    let records = (try? context.fetch(descriptor)) ?? []
    let certificates =
        (try? context.fetch(FetchDescriptor<CertificateRecord>(sortBy: [SortDescriptor(\.name)])))
        ?? []
    let certificateLookup = Dictionary(uniqueKeysWithValues: certificates.map { ($0.id, $0) })
    let preferredIDs = preferredKeyIDs(from: config, server: server, records: records)
    let preferredCertificateIDs = server.preferredCertificateIDs
    let identitiesOnly = config?.identitiesOnly ?? server.identitiesOnly
    let keyResult = await keyResolver.loadKeyMaterials(
        records: records,
        certificateLookup: certificateLookup,
        identitiesOnly: identitiesOnly,
        preferredKeyIDs: preferredIDs,
        preferredCertificateIDs: preferredCertificateIDs
    )
    let keyMaterials = keyResult.materials
    let unlockFailures = keyResult.unlockFailures
    let unlockFailureName = unlockFailures.first?.displayName

    let forceKeys = !(config?.identityFiles.isEmpty ?? true)
    if forceKeys {
        guard !keyMaterials.isEmpty else {
            if let unlockFailureName {
                throw AuthResolutionError.keyUnlockFailed(unlockFailureName)
            }
            throw AuthResolutionError.missingKeys
        }
        return AuthResolutionOutcome(auth: .keys(keyMaterials), unlockFailures: unlockFailures)
    }

    switch server.authMode {
    case .password:
        guard let password else {
            throw AuthResolutionError.missingPassword
        }
        return AuthResolutionOutcome(auth: .password(password), unlockFailures: unlockFailures)
    case .key:
        guard !keyMaterials.isEmpty else {
            if let unlockFailureName {
                throw AuthResolutionError.keyUnlockFailed(unlockFailureName)
            }
            throw AuthResolutionError.missingKeys
        }
        return AuthResolutionOutcome(auth: .keys(keyMaterials), unlockFailures: unlockFailures)
    case .auto:
        if !keyMaterials.isEmpty, let password {
            return AuthResolutionOutcome(
                auth: .keysThenPassword(keys: keyMaterials, password: password),
                unlockFailures: unlockFailures
            )
        }
        if !keyMaterials.isEmpty {
            return AuthResolutionOutcome(auth: .keys(keyMaterials), unlockFailures: unlockFailures)
        }
        if let password {
            return AuthResolutionOutcome(auth: .password(password), unlockFailures: unlockFailures)
        }
        if let unlockFailureName {
            throw AuthResolutionError.keyUnlockFailed(unlockFailureName)
        }
        throw AuthResolutionError.missingPassword
    }
}

private func resolveProxyHops(
    from config: ResolvedHostConfig?,
    server: ServerSnapshot,
    context: ModelContext,
    keyResolver: KeyMaterialResolver
) async throws -> (hops: [SSHProxyHop], unlockFailures: [KeyUnlockFailure]) {
    var hops: [SSHProxyHop] = []
    var failures: [KeyUnlockFailure] = []

    // Handle UI-configured jump host first
    if let jumpHostID = server.jumpHostID {
        let descriptor = FetchDescriptor<ServerProfile>(predicate: #Predicate { $0.id == jumpHostID })
        if let jumpServer = try? context.fetch(descriptor).first {
            let jumpSnapshot = ServerSnapshot(server: jumpServer)
            let jumpConfig = try? resolveConfig(for: jumpSnapshot)
            let jumpHost = SSHHost(
                hostname: jumpConfig?.hostName ?? jumpSnapshot.hostname,
                port: jumpConfig?.port ?? jumpSnapshot.port,
                username: jumpConfig?.user ?? jumpSnapshot.username
            )

            let jumpRecords = (try? context.fetch(FetchDescriptor<KeyRecord>(sortBy: [SortDescriptor(\.name)]))) ?? []
            let jumpCerts = (try? context.fetch(FetchDescriptor<CertificateRecord>(sortBy: [SortDescriptor(\.name)]))) ?? []
            let jumpCertLookup = Dictionary(uniqueKeysWithValues: jumpCerts.map { ($0.id, $0) })
            let jumpPreferredIDs = preferredKeyIDs(from: jumpConfig, server: jumpSnapshot, records: jumpRecords)
            let jumpIdentitiesOnly = jumpConfig?.identitiesOnly ?? jumpSnapshot.identitiesOnly

            let jumpKeyResult = await keyResolver.loadKeyMaterials(
                records: jumpRecords,
                certificateLookup: jumpCertLookup,
                identitiesOnly: jumpIdentitiesOnly,
                preferredKeyIDs: jumpPreferredIDs,
                preferredCertificateIDs: jumpSnapshot.preferredCertificateIDs
            )
            failures.append(contentsOf: jumpKeyResult.unlockFailures)

            let jumpAuth: SSHAuthentication
            if !jumpKeyResult.materials.isEmpty {
                jumpAuth = .keys(jumpKeyResult.materials)
            } else if let jumpPassword = loadPassword(from: jumpSnapshot) {
                jumpAuth = .password(jumpPassword)
            } else {
                jumpAuth = .none
            }

            let forwardAgent = jumpConfig?.forwardAgent ?? false
            hops.append(SSHProxyHop(host: jumpHost, authentication: jumpAuth, forwardAgent: forwardAgent))
        }
    }

    // Handle config-based proxy hops
    guard let config, !config.proxyJump.isEmpty else { return (hops, failures) }
    let descriptor = FetchDescriptor<KeyRecord>(sortBy: [SortDescriptor(\.name)])
    let configRecords = (try? context.fetch(descriptor)) ?? []
    let hopDescriptor = FetchDescriptor<ServerProfile>()
    let hopProfiles = (try? context.fetch(hopDescriptor)) ?? []

    for token in config.proxyJump {
        let parsed = parseProxyJumpToken(token)
        let configHost = try ConfigStore.resolveHost(parsed.host)
        let hostname = configHost?.hostName ?? parsed.host
        let username = parsed.user ?? configHost?.user ?? server.username
        let port = parsed.port ?? configHost?.port ?? 22

        if let hopProfile = hopProfiles.first(where: { $0.hostname == hostname && $0.port == port && $0.username == username }) {
            let hopSnapshot = ServerSnapshot(server: hopProfile)
            let hopConfig = configHost ?? (try? resolveConfig(for: hopSnapshot))
            let hopOutcome = try await resolveAuthentication(
                server: hopSnapshot,
                config: hopConfig,
                context: context,
                keyResolver: keyResolver
            )
            failures.append(contentsOf: hopOutcome.unlockFailures)
            let host = SSHHost(hostname: hostname, port: port, username: username)
            let forwardAgent = hopConfig?.forwardAgent ?? false
            hops.append(SSHProxyHop(host: host, authentication: hopOutcome.auth, forwardAgent: forwardAgent))
            continue
        }

        let hasIdentityFiles = !(configHost?.identityFiles.isEmpty ?? true)
        guard hasIdentityFiles else {
            throw AuthResolutionError.missingProxyJumpCredentials(hostname)
        }

        let preferredIDs = preferredKeyIDs(from: configHost, records: configRecords)
        let keyResult = await keyResolver.loadKeyMaterials(
            records: configRecords,
            certificateLookup: [:],
            identitiesOnly: true,
            preferredKeyIDs: preferredIDs,
            preferredCertificateIDs: []
        )
        failures.append(contentsOf: keyResult.unlockFailures)

        if !keyResult.materials.isEmpty {
            let auth: SSHAuthentication = .keys(keyResult.materials)
            let host = SSHHost(hostname: hostname, port: port, username: username)
            let forwardAgent = configHost?.forwardAgent ?? false
            hops.append(SSHProxyHop(host: host, authentication: auth, forwardAgent: forwardAgent))
            continue
        }
        if let unlockFailureName = keyResult.unlockFailures.first?.displayName {
            throw AuthResolutionError.keyUnlockFailed(unlockFailureName)
        }
        throw AuthResolutionError.missingProxyJumpCredentials(hostname)
    }
    return (hops, failures)
}

private func preferredKeyIDs(
    from config: ResolvedHostConfig?,
    server: ServerSnapshot,
    records: [KeyRecord]
) -> [String] {
    guard let config, !config.identityFiles.isEmpty else {
        return server.preferredKeyIDs
    }
    let basenames = config.identityFiles.map { URL(fileURLWithPath: $0).lastPathComponent }
    let matched = records.filter { record in
        basenames.contains(record.name) || basenames.contains(record.displayName)
    }
    if matched.isEmpty {
        return server.preferredKeyIDs
    }
    return matched.map { $0.keychainID }
}

private func preferredKeyIDs(
    from config: ResolvedHostConfig?,
    records: [KeyRecord]
) -> [String] {
    guard let config, !config.identityFiles.isEmpty else {
        return []
    }
    let basenames = config.identityFiles.map { URL(fileURLWithPath: $0).lastPathComponent }
    let matched = records.filter { record in
        basenames.contains(record.name) || basenames.contains(record.displayName)
    }
    return matched.map { $0.keychainID }
}

private func parseProxyJumpToken(_ token: String) -> (user: String?, host: String, port: Int?) {
    let parts = token.split(separator: "@", maxSplits: 1).map(String.init)
    let hostPart: String
    let userPart: String?
    if parts.count == 2 {
        userPart = parts[0]
        hostPart = parts[1]
    } else {
        userPart = nil
        hostPart = token
    }

    let hostParts = hostPart.split(separator: ":", maxSplits: 1).map(String.init)
    if hostParts.count == 2, let port = Int(hostParts[1]) {
        return (userPart, hostParts[0], port)
    }
    return (userPart, hostPart, nil)
}

private func configForwards(from config: ResolvedHostConfig?) -> [SSHForward] {
    guard let config else { return [] }
    var forwards: [SSHForward] = []

    forwards.append(
        contentsOf: config.localForwards.map {
            SSHForward(
                kind: .local, bindAddress: $0.bindAddress, bindPort: $0.bindPort,
                targetHost: $0.targetHost, targetPort: $0.targetPort)
        })
    forwards.append(
        contentsOf: config.remoteForwards.map {
            SSHForward(
                kind: .remote, bindAddress: $0.bindAddress, bindPort: $0.bindPort,
                targetHost: $0.targetHost, targetPort: $0.targetPort)
        })
    forwards.append(
        contentsOf: config.dynamicForwards.map {
            SSHForward(kind: .dynamic, bindAddress: $0.bindAddress, bindPort: $0.bindPort)
        })

    return forwards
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
