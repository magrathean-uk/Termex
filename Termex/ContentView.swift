import Foundation
import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var servers: [ServerRecord]
    @AppStorage("onboarding.didComplete") private var didCompleteOnboarding = false

    @State private var navigationPath = NavigationPath()
    @State private var showingEditor = false
    @State private var editingServer: ServerRecord?
    @State private var showingOnboarding = false
    @State private var pendingAddServerAfterOnboarding = false
    @State private var didFinishOnboarding = false
    @State private var pendingNavigationID: UUID?
    @State private var showingSettings = false

    var body: some View {
        NavigationStack(path: $navigationPath) {
            ZStack {
                ColorTokens.background.ignoresSafeArea()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DesignTokens.spacing[4]) {
                        headerCluster
                        serverSection
                    }
                    .padding(.horizontal, DesignTokens.spacing[3])
                    .padding(.top, DesignTokens.spacing[4])
                    .padding(.bottom, DesignTokens.spacing[5])
                }
            }
            .navigationDestination(for: UUID.self) { serverID in
                if let server = servers.first(where: { $0.id == serverID }) {
                    TerminalScreen(server: server)
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(.white)
                        Text("Loading server...")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(ColorTokens.background)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
        }
        .sheet(isPresented: $showingEditor, onDismiss: handleEditorDismiss) {
            ServerEditorSheet(server: editingServer) { config, themeID, fontName, fontSize in
                if let existing = editingServer {
                    existing.update(from: config)
                    existing.themeID = themeID
                    existing.fontName = fontName
                    existing.fontSize = fontSize
                } else {
                    let newServer = ServerRecord(
                        name: config.displayName,
                        hostname: config.hostname,
                        port: config.port,
                        username: config.username,
                        authMethod: config.authMethod,
                        agentForwardingEnabled: config.agentForwardingEnabled,
                        jumpHostID: config.jumpHostID,
                        themeID: themeID ?? SettingsDefaults.themeID,
                        fontName: fontName,
                        fontSize: fontSize,
                        portForwardRules: config.portForwardRules,
                        publicKeyKeychainID: config.publicKeyKeychainID
                    )
                    modelContext.insert(newServer)
                    pendingNavigationID = newServer.id
                }
                try? modelContext.save()
            }
        }
        .fullScreenCover(isPresented: $showingOnboarding, onDismiss: handleOnboardingDismiss) {
            OnboardingFlowView(
                onFinish: completeOnboardingAndContinue,
                onSkip: completeOnboardingAndContinue,
                onCancel: {
                    pendingAddServerAfterOnboarding = false
                    didFinishOnboarding = false
                    showingOnboarding = false
                }
            )
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
    }

    private var headerCluster: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Text("Termex")
                .font(.appTitle)
                .foregroundStyle(ColorTokens.textPrimary)
            Text("SSH terminal for your servers.")
                .font(.appBody)
                .foregroundStyle(ColorTokens.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var serverSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Servers")

            if servers.isEmpty {
                SurfaceCard {
                    EmptyStateView()
                }
            } else {
                InsetGroupedSection {
                    VStack(spacing: 0) {
                        ForEach(Array(servers.enumerated()), id: \.element.id) { index, server in
                            SwipeActionRow(
                                leadingActions: [
                                    SwipeActionRow.Action(
                                        title: "Delete",
                                        systemImage: "trash",
                                        tint: .red
                                    ) {
                                        modelContext.delete(server)
                                        try? modelContext.save()
                                    }
                                ],
                                trailingActions: [
                                    SwipeActionRow.Action(
                                        title: "Settings",
                                        systemImage: "slider.horizontal.3",
                                        tint: ColorTokens.accent
                                    ) {
                                        showingEditor = true
                                        editingServer = server
                                    },
                                    SwipeActionRow.Action(
                                        title: "Delete",
                                        systemImage: "trash",
                                        tint: .red
                                    ) {
                                        modelContext.delete(server)
                                        try? modelContext.save()
                                    }
                                ],
                                contentBackground: Color.clear,
                                cornerRadius: 0
                            ) {
                                Button {
                                    navigationPath.append(server.id)
                                } label: {
                                    HStack(spacing: DesignTokens.spacing[2]) {
                                        Image(systemName: "terminal")
                                            .font(.system(size: 18, weight: .semibold))
                                            .foregroundStyle(ColorTokens.accent)
                                            .frame(width: 24, alignment: .leading)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(server.name.isEmpty ? server.hostname : server.name)
                                                .font(.bodySemibold)
                                                .foregroundStyle(ColorTokens.textPrimary)
                                                .lineLimit(1)
                                                .truncationMode(.tail)

                                            Text("\(server.username)@\(server.hostname):\(server.port)")
                                                .font(.caption)
                                                .foregroundStyle(ColorTokens.textSecondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }

                                        Spacer()

                                        if server.agentForwardingEnabled {
                                            Image(systemName: "key.fill")
                                                .font(.caption)
                                                .foregroundStyle(ColorTokens.textSecondary)
                                        }

                                        Image(systemName: "chevron.right")
                                            .font(.captionSemibold)
                                            .foregroundStyle(ColorTokens.textSecondary)
                                    }
                                    .contentShape(Rectangle())
                                    .padding(.vertical, AppSpacing.m)
                                    .padding(.horizontal, AppSpacing.m)
                                }
                                .buttonStyle(.plain)
                            }

                            if index < servers.count - 1 {
                                SettingsRowDivider()
                            }
                        }
                    }
                }
            }

            PrimaryActionCard(action: handleAddServerTapped) {
                HStack(spacing: DesignTokens.spacing[2]) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(ColorTokens.accent)

                    Text("Add Server")
                        .font(.bodySemibold)
                        .foregroundStyle(ColorTokens.textPrimary)

                    Spacer()
                }
            }
        }
    }

    private func handleAddServerTapped() {
        editingServer = nil
        if didCompleteOnboarding {
            showingEditor = true
        } else {
            pendingAddServerAfterOnboarding = true
            showingOnboarding = true
        }
    }

    private func completeOnboardingAndContinue() {
        didCompleteOnboarding = true
        didFinishOnboarding = true
        showingOnboarding = false
    }

    private func handleOnboardingDismiss() {
        if didFinishOnboarding && pendingAddServerAfterOnboarding {
            showingEditor = true
        }
        pendingAddServerAfterOnboarding = false
        didFinishOnboarding = false
    }

    private func handleEditorDismiss() {
        guard let serverID = pendingNavigationID else { return }
        pendingNavigationID = nil
        navigationPath.append(serverID)
    }
}

struct ServerEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let server: ServerRecord?
    let onSave: (HostConfig, UUID?, String?, Double) -> Void

    private enum AuthMethodKind: String, CaseIterable, Identifiable {
        case none
        case password
        case keyData

        var id: String { rawValue }

        var title: String {
            switch self {
            case .none:
                return "None"
            case .password:
                return "Password"
            case .keyData:
                return "Key"
            }
        }

        static func from(_ method: AuthMethod) -> AuthMethodKind {
            switch method {
            case .none:
                return .none
            case .password:
                return .password
            case .keyData, .keyFile, .agent:
                return .keyData
            }
        }
    }

    private let existingAuthMethod: AuthMethod

    @State private var name: String
    @State private var hostname: String
    @State private var port: String
    @State private var username: String
    @State private var authMethodKind: AuthMethodKind
    @State private var passwordInput: String = ""
    @State private var keyDataInput: String = ""
    @State private var keyPassphraseInput: String = ""
    @State private var authError: String?
    @State private var connectionTestError: String?
    @State private var showingKeyImporter = false
    @State private var agentForwardingEnabled: Bool = true
    @State private var fontName: String?
    @State private var fontSize: Double
    @State private var isTestingConnection = false

    init(server: ServerRecord?, onSave: @escaping (HostConfig, UUID?, String?, Double) -> Void) {
        self.server = server
        self.onSave = onSave

        let decodedAuth = (try? JSONDecoder().decode(AuthMethod.self, from: server?.authMethodData ?? Data())) ?? .none
        self.existingAuthMethod = decodedAuth

        let defaultFontSize = SettingsDefaults.fontSize
        let defaultFontName = SettingsDefaults.fontName
        let defaultAgentForwarding = SettingsDefaults.agentForwarding

        _name = State(initialValue: server?.name ?? "")
        _hostname = State(initialValue: server?.hostname ?? "")
        _port = State(initialValue: String(server?.port ?? 22))
        _username = State(initialValue: server?.username ?? "")
        _authMethodKind = State(initialValue: AuthMethodKind.from(decodedAuth))
        _agentForwardingEnabled = State(initialValue: server?.agentForwardingEnabled ?? defaultAgentForwarding)
        _fontName = State(initialValue: server?.fontName ?? defaultFontName)
        _fontSize = State(initialValue: server?.fontSize ?? defaultFontSize)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text("Connection")) {
                    TextField("Name", text: $name)
                    TextField("Hostname", text: $hostname)
                    TextField("Port", text: $port)
                        .keyboardType(.numberPad)
                    TextField("Username", text: $username)
                }

                Section(header: Text("Authentication")) {
                    Picker("Method", selection: $authMethodKind) {
                        ForEach(AuthMethodKind.allCases) { method in
                            Text(method.title).tag(method)
                        }
                    }

                    switch authMethodKind {
                    case .none:
                        Text("No authentication will be attempted.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    case .password:
                        SecureField("Password", text: $passwordInput)
                            .textContentType(.oneTimeCode)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                        Text(passwordHelperText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    case .keyData:
                        TextEditor(text: $keyDataInput)
                            .font(.system(.footnote, design: .monospaced))
                            .frame(minHeight: 120)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                            )

                        Button("Import Key File") {
                            showingKeyImporter = true
                        }
                        .buttonStyle(.bordered)

                        SecureField("Key passphrase (if encrypted)", text: $keyPassphraseInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)

                        Text(keyHelperText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    if let authError {
                        Text(authError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if isTestingConnection {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Testing connection...")
                        }
                    }
                } else if let connectionTestError {
                    Section {
                        Text(connectionTestError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section(header: Text("Terminal")) {
                    Stepper(value: $fontSize, in: 10...20, step: 1) {
                        Text("Font Size: \(Int(fontSize))")
                    }

                    TextField("Font (optional)", text: Binding(
                        get: { fontName ?? "" },
                        set: { fontName = $0.isEmpty ? nil : $0 }
                    ))
                }

                Section(header: Text("Advanced")) {
                    Toggle("Agent Forwarding", isOn: $agentForwardingEnabled)
                    NavigationLink {
                        AgentForwardingSettingsView()
                    } label: {
                        HStack {
                            Text("Forwarded Keys")
                            Spacer()
                            Text(agentForwardingSelectionTitle)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!agentForwardingEnabled)
                    Text("Choose which local keys are exposed to this server.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(server == nil ? "Add Server" : "Edit Server")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: authMethodKind) { _, _ in
                authError = nil
                connectionTestError = nil
            }
            .onChange(of: passwordInput) { _, _ in
                if authError != nil {
                    authError = nil
                }
                connectionTestError = nil
            }
            .onChange(of: keyDataInput) { _, _ in
                if authError != nil {
                    authError = nil
                }
                connectionTestError = nil
            }
            .onChange(of: keyPassphraseInput) { _, _ in
                if authError != nil {
                    authError = nil
                }
                connectionTestError = nil
            }
            .onChange(of: hostname) { _, _ in
                connectionTestError = nil
            }
            .onChange(of: username) { _, _ in
                connectionTestError = nil
            }
            .onChange(of: port) { _, _ in
                connectionTestError = nil
            }
            .fileImporter(
                isPresented: $showingKeyImporter,
                allowedContentTypes: [.data, .plainText]
            ) { result in
                handleKeyImport(result)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isTestingConnection)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            await saveServer()
                        }
                    }
                    .disabled(isSaveDisabled || isTestingConnection)
                }
            }
        }
    }

    private var isSaveDisabled: Bool {
        if hostname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        switch authMethodKind {
        case .none:
            return false
        case .password:
            return passwordInput.isEmpty && !hasExistingPassword
        case .keyData:
            return keyDataInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasExistingKey
        }
    }

    private var hasExistingPassword: Bool {
        if case .password(let id) = existingAuthMethod {
            return !id.isEmpty
        }
        return false
    }

    private var hasExistingKey: Bool {
        switch existingAuthMethod {
        case .keyData(let id, _):
            return !id.isEmpty
        case .keyFile, .agent:
            return true
        case .password, .none:
            return false
        }
    }

    private var passwordHelperText: String {
        if hasExistingPassword {
            return "Leave blank to keep the existing password."
        }
        return "Required for password auth."
    }

    private var keyHelperText: String {
        if hasExistingKey {
            return "Leave blank to keep the existing key. Encrypted keys aren't supported yet."
        }
        return "Paste a PEM key (ECDSA P-256/P-384/P-521). Encrypted keys aren't supported yet."
    }

    private var agentForwardingSelectionTitle: String {
        let count = SettingsDefaults.agentForwardingKeyIDs.count
        if count == 0 {
            return "Uses session key"
        }
        return count == 1 ? "1 key" : "\(count) keys"
    }

    private func resolveAuthMethod() -> AuthMethod? {
        authError = nil

        switch authMethodKind {
        case .none:
            return AuthMethod.none
        case .password:
            let trimmed = passwordInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                if case .password = existingAuthMethod {
                    return existingAuthMethod
                }
                authError = "Password is required."
                return nil
            }
            do {
                let id = try storeSecret(trimmed)
                return .password(keychainID: id)
            } catch {
                authError = error.localizedDescription
                return nil
            }
        case .keyData:
            let trimmed = keyDataInput.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedPassphrase = keyPassphraseInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                switch existingAuthMethod {
                case .keyData(let id, _):
                    if trimmedPassphrase.isEmpty {
                        return existingAuthMethod
                    }
                    guard let existingKeyData = KeychainHelper.read(id: id),
                          let existingPem = String(data: existingKeyData, encoding: .utf8) else {
                        authError = "Existing key data is missing."
                        return nil
                    }
                    do {
                        _ = try parsePrivateKey(from: existingPem, passphrase: trimmedPassphrase)
                        let passphraseID = try storeSecret(trimmedPassphrase)
                        return .keyData(keychainID: id, passphraseKeychainID: passphraseID)
                    } catch {
                        authError = error.localizedDescription
                        return nil
                    }
                case .keyFile, .agent:
                    return existingAuthMethod
                default:
                    authError = "Key data is required."
                    return nil
                }
            }
            do {
                let passphrase = trimmedPassphrase.isEmpty ? nil : trimmedPassphrase
                _ = try parsePrivateKey(from: trimmed, passphrase: passphrase)
                let id = try storeSecret(trimmed)
                let passphraseID = try passphrase.map(storeSecret)
                return .keyData(keychainID: id, passphraseKeychainID: passphraseID)
            } catch {
                authError = error.localizedDescription
                return nil
            }
        }
    }

    @MainActor
    private func saveServer() async {
        connectionTestError = nil
        guard let resolvedAuth = resolveAuthMethod() else { return }

        let config = buildHostConfig(authMethod: resolvedAuth)

        if server == nil {
            isTestingConnection = true
            do {
                _ = try await SSHClient.shared.execute(on: config, command: .keepAlive, timeout: 8)
                await SSHClient.shared.disconnect(server: config)
            } catch {
                await SSHClient.shared.disconnect(server: config)
                connectionTestError = "Test connection failed: \(error.localizedDescription)"
                isTestingConnection = false
                deleteSecrets(for: resolvedAuth)
                return
            }
            isTestingConnection = false
        }

        onSave(config, nil, fontName, fontSize)
        deleteUnusedSecrets(previous: existingAuthMethod, new: resolvedAuth)
        dismiss()
    }

    private func buildHostConfig(authMethod: AuthMethod) -> HostConfig {
        let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPort = Int(port.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 22
        let rules = (try? JSONDecoder().decode([PortForwardRule].self, from: server?.portForwardRulesData ?? Data())) ?? []

        return HostConfig(
            id: server?.id ?? UUID(),
            displayName: resolvedName,
            hostname: resolvedHost,
            port: resolvedPort,
            username: resolvedUsername,
            authMethod: authMethod,
            agentForwardingEnabled: agentForwardingEnabled,
            jumpHostID: server?.jumpHostID,
            portForwardRules: rules,
            publicKeyKeychainID: server?.publicKeyKeychainID,
            publicKeyName: server?.publicKeyName,
            publicKeyFingerprint: server?.publicKeyFingerprint,
            distro: server?.distro
        )
    }

    private func storeSecret(_ text: String) throws -> String {
        guard let data = text.data(using: .utf8) else {
            throw AuthInputError.invalidEncoding
        }
        let id = UUID().uuidString
        try KeychainHelper.save(id: id, data: data)
        return id
    }

    private func deleteSecrets(for method: AuthMethod) {
        for id in keychainIDs(for: method) {
            KeychainHelper.delete(id: id)
        }
    }

    private func deleteUnusedSecrets(previous: AuthMethod, new: AuthMethod) {
        let previousIDs = Set(keychainIDs(for: previous))
        let newIDs = Set(keychainIDs(for: new))
        for id in previousIDs.subtracting(newIDs) {
            KeychainHelper.delete(id: id)
        }
    }

    private func keychainIDs(for method: AuthMethod) -> [String] {
        switch method {
        case .password(let id):
            return [id]
        case .keyData(let id, let passphraseID):
            return [id] + (passphraseID.map { [$0] } ?? [])
        case .keyFile(_, let passphraseID):
            return passphraseID.map { [$0] } ?? []
        case .agent(let ids):
            return ids
        case .none:
            return []
        }
    }

    private func handleKeyImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let didAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let data = try Data(contentsOf: url)
                guard let text = String(data: data, encoding: .utf8) else {
                    authError = "Key file must be UTF-8 text."
                    return
                }
                keyDataInput = text
                authError = nil
            } catch {
                authError = "Failed to import key file: \(error.localizedDescription)"
            }
        case .failure(let error):
            authError = "Failed to import key file: \(error.localizedDescription)"
        }
    }

    private enum AuthInputError: LocalizedError {
        case invalidEncoding

        var errorDescription: String? {
            switch self {
            case .invalidEncoding:
                return "Invalid text encoding."
            }
        }
    }
}
