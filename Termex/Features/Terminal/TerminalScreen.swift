import AgentKit
import Combine
import ConfigKit
import Crypto
@preconcurrency import NIOSSH
import SSHCore
import SwiftData
import SwiftUI
import TerminalKit

struct TerminalScreen: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: TerminalSessionViewModel
    @State private var showingForwards = false

    init(server: ServerProfile) {
        _viewModel = StateObject(wrappedValue: TerminalSessionViewModel(server: server))
    }

    var body: some View {
        TerminalSurfaceView(viewModel: viewModel)
            .navigationTitle(viewModel.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingForwards = true
                    } label: {
                        Image(systemName: "arrow.triangle.branch")
                    }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                }
            }
            .onAppear {
                viewModel.connect(using: modelContext)
            }
            .onDisappear {
                viewModel.disconnect()
            }
            .terminalAlerts(viewModel)
            .sheet(isPresented: $showingForwards) {
                ForwardsView(viewModel: viewModel)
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
    @Published private(set) var statusText: String?
    @Published private(set) var activeForwards: [ForwardSession] = []
    @Published var forwardError: String?
    @Published var passphrasePrompt: PassphrasePrompt?
    @Published var passphraseEntry: String = ""

    private var session: SSHShellSession?
    private var outputTask: Task<Void, Never>?
    private var configuredForwards: [SSHForward] = []
    private var cachedProxyHops: [SSHProxyHop] = []
    private var cachedAuth: SSHAuthentication?
    private var cachedHost: SSHHost?
    private var cachedAgentProvider: AgentIdentityProvider?
    private var forwardAgentEnabled = false
    private var passphraseContinuation: CheckedContinuation<String?, Never>?
    private var passphraseCache: [String: String] = [:]
    private var didSeedDemoOutput = false
    private let demoModeKey = "com.magrathean.Termex.demoMode"

    init(server: ServerProfile) {
        self.server = server
    }

    var title: String {
        server.displayName
    }

    func connect(using modelContext: ModelContext) {
        guard outputTask == nil else { return }

        if isDemoModeEnabled {
            statusText = "Demo Mode - no live connection"
            seedDemoOutputIfNeeded()
            return
        }

        statusText = "Connecting..."
        let serverSnapshot = ServerSnapshot(server: server)
        let container = modelContext.container

        outputTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor in
                    self.outputTask = nil
                }
            }

            let context = ModelContext(container)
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
                    keyResolver: keyResolver
                )
                let proxyOutcome = try await resolveProxyHops(
                    from: config,
                    server: serverSnapshot,
                    context: context,
                    keyResolver: keyResolver
                )
                let agentProvider = makeAgentProvider(
                    config: config,
                    context: context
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
                }

                let session = try await SSHClient.shared.openShell(
                    on: host,
                    auth: auth,
                    proxyHops: proxyHops,
                    forwardAgent: forwardAgent,
                    agentProvider: agentProvider
                )
                try Task.checkCancellation()
                await MainActor.run {
                    self.session = session
                    self.statusText = nil
                }

                await self.startConfigForwards(using: config, server: serverSnapshot)

                for await chunk in session.output {
                    if Task.isCancelled { break }
                    let terminalController = self.terminalController

                    await MainActor.run {
                        terminalController.feed(bytes: chunk[chunk.startIndex...])
                        if self.statusText != nil {
                            self.statusText = nil
                        }
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                await self.updateError(error.localizedDescription)
            }
        }
    }

    func disconnect() {
        outputTask?.cancel()
        outputTask = nil
        if isDemoModeEnabled {
            return
        }
        Task {
            await stopAllForwards()
        }
        Task {
            await session?.close()
            session = nil
            let host =
                cachedHost
                ?? SSHHost(
                    hostname: server.hostname,
                    port: server.port,
                    username: server.username
                )
            await SSHClient.shared.disconnect(
                host: host,
                proxyHops: cachedProxyHops,
                forwardAgent: forwardAgentEnabled
            )
        }
    }

    func send(_ data: ArraySlice<UInt8>) {
        if isDemoModeEnabled {
            terminalController.feed(bytes: data)
            if data.contains(10) || data.contains(13) {
                feedDemoText("$ ")
            }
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

    private func updateError(_ message: String) async {
        errorMessage = message
        statusText = nil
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
        for forward in forwards {
            await startForward(forward, source: .config)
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
                agentProvider: cachedAgentProvider
            )
            activeForwards.append(ForwardSession(handle: handle, forward: forward, source: source))
        } catch {
            forwardError = error.localizedDescription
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
        passphrasePrompt = nil
        passphraseContinuation?.resume(returning: passphraseEntry)
        passphraseContinuation = nil
    }

    func cancelPassphrase() {
        passphrasePrompt = nil
        passphraseContinuation?.resume(returning: nil)
        passphraseContinuation = nil
    }

    private var isDemoModeEnabled: Bool {
        UserDefaults.standard.bool(forKey: demoModeKey)
    }

    private func seedDemoOutputIfNeeded() {
        guard !didSeedDemoOutput else { return }
        didSeedDemoOutput = true

        let demoLines = [
            "Termex Demo Mode",
            "-----------------",
            "This terminal is read-only and does not connect to live hosts.",
            "",
            "$ whoami",
            "demo_user",
            "$ pwd",
            "/Users/demo",
            "$ ls -la",
            "drwxr-xr-x  5 demo staff   160 Jan 10 10:00 .",
            "drwxr-xr-x  6 demo staff   192 Jan 10 09:30 ..",
            "-rw-r--r--  1 demo staff   418 Jan 10 09:45 README.md",
            "drwxr-xr-x  3 demo staff    96 Jan 10 09:50 termex",
            "$ "
        ]

        feedDemoText(demoLines.joined(separator: "\r\n"))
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

private final class WeakBox<T: AnyObject>: @unchecked Sendable {
    weak var value: T?

    init(_ value: T?) {
        self.value = value
    }
}

private enum AuthResolutionError: LocalizedError {
    case missingPassword
    case missingKeys
    case keyUnlockFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingPassword:
            return "Password not available for this server."
        case .missingKeys:
            return "No keys available for this server."
        case .keyUnlockFailed(let name):
            return "Failed to unlock \(name)."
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
                KeyUnlockCache.shared.markUnlocked(id: prompt.keychainID)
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
    keyResolver: KeyMaterialResolver
) async throws -> AuthResolutionOutcome {
    let password = loadPassword(from: server)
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
    let password = loadPassword(from: server)


    for token in config.proxyJump {
        let parsed = parseProxyJumpToken(token)
        let configHost = try ConfigStore.resolveHost(parsed.host)
        let hostname = configHost?.hostName ?? parsed.host
        let username = parsed.user ?? configHost?.user ?? server.username
        let port = parsed.port ?? configHost?.port ?? 22

        let identitiesOnly = configHost?.identitiesOnly ?? server.identitiesOnly
        let preferredIDs = preferredKeyIDs(from: configHost, server: server, records: configRecords)
        let keyResult = await keyResolver.loadKeyMaterials(
            records: configRecords,
            certificateLookup: [:],
            identitiesOnly: identitiesOnly,
            preferredKeyIDs: preferredIDs,
            preferredCertificateIDs: []
        )
        failures.append(contentsOf: keyResult.unlockFailures)

        let auth: SSHAuthentication
        if !keyResult.materials.isEmpty {
            auth = .keys(keyResult.materials)
        } else if let password {
            auth = .password(password)
        } else {
            auth = .none
        }

        let host = SSHHost(hostname: hostname, port: port, username: username)
        let forwardAgent = configHost?.forwardAgent ?? false
        hops.append(SSHProxyHop(host: host, authentication: auth, forwardAgent: forwardAgent))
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
    context: ModelContext
) -> AgentIdentityProvider? {
    guard config?.forwardAgent ?? false else { return nil }
    let descriptor = FetchDescriptor<KeyRecord>(sortBy: [SortDescriptor(\.name)])
    let records = (try? context.fetch(descriptor)) ?? []
    let certificates =
        (try? context.fetch(FetchDescriptor<CertificateRecord>(sortBy: [SortDescriptor(\.name)])))
        ?? []
    let certificateLookup = Dictionary(uniqueKeysWithValues: certificates.map { ($0.id, $0) })

    let entries = buildAgentEntries(records: records, certificateLookup: certificateLookup)

    if entries.isEmpty { return nil }
    return TermexAgentProvider(entries: entries)
}

private func buildAgentEntries(
    records: [KeyRecord],
    certificateLookup: [UUID: CertificateRecord]
) -> [TermexAgentProvider.Entry] {
    var entries: [TermexAgentProvider.Entry] = []
    for record in records {
        guard let keyData = LocalSecureStore.read(id: record.keychainID) else { continue }
        guard let signer = try? OpenSSHPrivateKeyParser.parseSigner(keyData, passphrase: nil),
            let publicKey = try? signer.publicKeyBlob()
        else {
            continue
        }

        entries.append(
            TermexAgentProvider.Entry(
                publicKey: publicKey,
                keychainID: record.keychainID,
                comment: record.displayName
            ))

        let certs = record.certificateIDs.compactMap { certificateLookup[$0] }
        for cert in certs {
            entries.append(
                TermexAgentProvider.Entry(
                    publicKey: cert.publicKeyData,
                    keychainID: record.keychainID,
                    comment: cert.displayName
                ))
        }
    }
    return entries
}
