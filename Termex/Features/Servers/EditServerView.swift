import ConfigKit
import os
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

struct ServerDraftSeed: Identifiable, Hashable {
    var name: String
    var hostname: String
    var port: Int
    var username: String

    var id: String {
        "\(name)|\(hostname)|\(port)|\(username)"
    }

    init(
        name: String = "",
        hostname: String = "",
        port: Int = 22,
        username: String = ""
    ) {
        self.name = name
        self.hostname = hostname
        self.port = port
        self.username = username
    }
}

private enum EditServerDocumentImportRequest: Identifiable {
    case key
    case certificate

    var id: String {
        switch self {
        case .key:
            return "key"
        case .certificate:
            return "certificate"
        }
    }
}

private enum EditServerFocusedField: Hashable {
    case name
    case hostname
    case port
    case username
    case password
    case tmuxWorkingDirectory
    case startupCommand
}

struct EditServerView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]
    @Query(sort: \CertificateRecord.name) private var certificates: [CertificateRecord]
    @Query(sort: \ServerProfile.name) private var allServers: [ServerProfile]
    @Query(sort: [SortDescriptor(\Snippet.sortOrderValue), SortDescriptor(\Snippet.createdAt, order: .reverse)])
    private var snippets: [Snippet]

    private let server: ServerProfile?
    private let seed: ServerDraftSeed?
    /// Close on Disconnect is not read by the terminal runtime, so it has no effect and the control
    /// is withheld. The stored value is carried through unchanged.
    private let storedCloseOnDisconnect: Bool?

    @State private var name: String
    @State private var hostname: String
    @State private var port: String
    @State private var username: String
    @State private var password: String
    @State private var errorMessage: String?
    @State private var configHosts: [ResolvedHostConfig] = []
    @State private var configError: String?
    @State private var authMode: AuthMode
    @State private var selectedKeyIDs: Set<String>
    @State private var selectedCertificateIDs: Set<UUID>
    @State private var identitiesOnly: Bool
    @State private var portForwards: [PortForwardConfig]
    @State private var usePersistentTmux: Bool
    @State private var tmuxWorkingDirectory: String
    @State private var startupCommand: String
    @State private var startupSnippetIDs: Set<UUID>
    @State private var environmentText: String
    @State private var connectionTransport: ConnectionTransport
    @State private var terminalTypeOverride: String
    @State private var textEncoding: TerminalTextEncoding?
    @State private var mouseReporting: Bool
    @State private var optionAsMeta: Bool
    @State private var deleteSendsBackspace: Bool
    @State private var forceLineMode: Bool
    @State private var allowClipboardWriting: Bool
    @State private var keepAliveIntervalOverride: String
    @State private var sshfpCheck: Bool
    @State private var agentForwarding: Bool
    @State private var selectedJumpHostID: UUID?
    /// Set by an unresolved ProxyJump import; Save is refused until the user picks a jump host or Direct (D35).
    @State private var jumpHostChoiceMessage: String?
    @State private var configImport = SSHConfigFormImport()
    @State private var isStoredPasswordMissing = false
    @State private var activeDocumentImport: EditServerDocumentImportRequest?
    @State private var showingConfigImport = false
    @State private var showAdvancedTerminal = false
    @FocusState private var focusedField: EditServerFocusedField?

    init(server: ServerProfile?, seed: ServerDraftSeed? = nil) {
        self.server = server
        self.seed = seed
        self.storedCloseOnDisconnect = server?.closeOnDisconnectOverride
        _name = State(initialValue: server?.name ?? seed?.name ?? "")
        _hostname = State(initialValue: server?.hostname ?? seed?.hostname ?? "")
        _port = State(initialValue: String(server?.port ?? seed?.port ?? 22))
        _username = State(initialValue: server?.username ?? seed?.username ?? "")
        _password = State(initialValue: "")
        _authMode = State(initialValue: server?.authMode ?? .password)
        _selectedKeyIDs = State(initialValue: Set(server?.preferredKeyIDs ?? []))
        _selectedCertificateIDs = State(initialValue: Set(server?.preferredCertificateIDs ?? []))
        _identitiesOnly = State(initialValue: server?.identitiesOnly ?? false)
        _portForwards = State(initialValue: server?.portForwards ?? [])
        _usePersistentTmux = State(initialValue: server?.usePersistentTmux ?? false)
        _tmuxWorkingDirectory = State(initialValue: server?.tmuxWorkingDirectory ?? "")
        _startupCommand = State(initialValue: server?.startupCommand ?? "")
        _startupSnippetIDs = State(initialValue: Set(server?.startupSnippetIDs ?? []))
        _environmentText = State(initialValue: Self.environmentText(from: server?.environmentVariables ?? []))
        _connectionTransport = State(initialValue: server?.connectionTransport ?? .ssh)
        _terminalTypeOverride = State(initialValue: server?.terminalTypeOverride ?? "")
        _textEncoding = State(initialValue: server?.textEncoding)
        _mouseReporting = State(initialValue: server?.mouseReportingOverride ?? true)
        _optionAsMeta = State(initialValue: server?.optionAsMetaOverride ?? true)
        _deleteSendsBackspace = State(initialValue: server?.deleteSendsBackspaceOverride ?? false)
        _forceLineMode = State(initialValue: server?.forceLineModeOverride ?? false)
        _allowClipboardWriting = State(initialValue: server?.allowClipboardWritingOverride ?? true)
        _keepAliveIntervalOverride = State(initialValue: server?.keepAliveIntervalOverride.map(String.init) ?? "")
        _sshfpCheck = State(initialValue: server?.sshfpCheckOverride ?? false)
        _agentForwarding = State(initialValue: server?.agentForwardingOverride ?? false)
        _selectedJumpHostID = State(initialValue: server?.jumpHostID)
    }

    var body: some View {
        NavigationStack {
            Form {
                if capabilities.showsRemoteEndpoint {
                    Section("SSH Config") {
                        if configHosts.isEmpty {
                            Text(configError ?? "No ssh_config hosts found.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(configHosts) { host in
                                Button {
                                    applyConfigHost(host)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(host.hostAlias)
                                            .font(TermexDesign.Typography.rowTitle)
                                        Text("\(host.user ?? "?")@\(host.hostName):\(host.port ?? 22)")
                                            .font(TermexDesign.Typography.body)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }

                        Button("Refresh Config Hosts") {
                            loadConfigHosts()
                        }

                        Button("Import SSH Config") {
                            showingConfigImport = true
                        }
                    }
                }
                Section("Server") {
                    TextField("Name", text: $name)
                        .textContentType(.none)
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)
                        .focused($focusedField, equals: .name)
                        .submitLabel(.next)
                        .onSubmit { focusedField = capabilities.showsRemoteEndpoint ? .hostname : nil }
                        .accessibilityIdentifier("editServer.name")

                    if capabilities.showsRemoteEndpoint {
                        TextField("Host", text: $hostname)
                            .textContentType(.none)
                            .keyboardType(.asciiCapable)  // Critical for avoiding emoji/smart keyboard lag
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                            .focused($focusedField, equals: .hostname)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .port }
                            .accessibilityIdentifier("editServer.host")

                        TextField("Port", text: $port)
                            .textContentType(.none)
                            .keyboardType(.numberPad)
                            .focused($focusedField, equals: .port)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .username }
                            .onChange(of: port) { _, newValue in
                                let digits = ServerPortInput.digitsOnly(newValue)
                                if digits != newValue { port = digits }
                            }
                            .accessibilityIdentifier("editServer.port")

                        TextField("Username", text: $username)
                            .textContentType(.none)
                            .keyboardType(.asciiCapable)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                            .focused($focusedField, equals: .username)
                            .submitLabel(authMode == .password ? .next : .done)
                            .onSubmit {
                                focusedField = authMode == .password ? .password : nil
                            }
                            .accessibilityIdentifier("editServer.username")
                    }
                }

                Section("Connection") {
                    Picker("Transport", selection: $connectionTransport) {
                        ForEach(ConnectionTransport.allCases) { transport in
                            Text(transportLabel(for: transport))
                                .tag(transport)
                                .disabled(!transport.isSelectable())
                        }
                    }
                    .accessibilityIdentifier("editServer.transport")

                    ForEach(unavailableTransports) { transport in
                        if let reason = transport.unavailableReason() {
                            Text("\(transport.displayName) is unavailable. \(reason)")
                                .font(TermexDesign.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !capabilities.showsRemoteEndpoint {
                        Text("Local runs on this device. It has no host, login, jump host, port forwarding or tmux.")
                            .font(TermexDesign.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if capabilities.showsAuthentication {
                    Section("Authentication") {
                        Picker("Auth Mode", selection: $authMode) {
                            Text("Password").tag(AuthMode.password)
                            Text("Key").tag(AuthMode.key)
                            Text("Auto").tag(AuthMode.auto)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("editServer.authMode")

                        if authMode != .key {
                            SecureField("Password", text: $password)
                                .textContentType(.oneTimeCode)
                                .autocorrectionDisabled()
                                .focused($focusedField, equals: .password)
                                .submitLabel(.done)
                                .onSubmit { focusedField = nil }
                                .accessibilityIdentifier("editServer.password")
                            if server?.passwordKeychainID != nil {
                                Text(storedPasswordHint)
                                    .font(TermexDesign.Typography.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if authMode != .password {
                            Toggle("IdentitiesOnly", isOn: $identitiesOnly)
                            if keys.isEmpty {
                                Button {
                                    beginKeyImport()
                                } label: {
                                    Text("Import Key")
                                }
                                .accessibilityIdentifier("editServer.importKey")
                            } else {
                                ForEach(keys) { key in
                                    Button {
                                        toggleKeySelection(key.keychainID)
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(key.displayName)
                                                Text(key.keyType)
                                                    .font(TermexDesign.Typography.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            if selectedKeyIDs.contains(key.keychainID) {
                                                Image(systemName: "checkmark.square.fill")
                                            } else {
                                                Image(systemName: "square")
                                            }
                                        }
                                    }
                                }
                                Button {
                                    beginKeyImport()
                                } label: {
                                    Text("Import Key")
                                        .foregroundStyle(.secondary)
                                }
                                .accessibilityIdentifier("editServer.importKey")
                            }
                        }
                    }
                }

                if capabilities.showsAuthentication, authMode != .password {
                    if authMode != .password {
                        Section("Certificates") {
                            if certificates.isEmpty {
                                Text("No certificates imported yet.")
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(certificates) { cert in
                                    Button {
                                        toggleCertificateSelection(cert.id)
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(cert.displayName)
                                                Text(cert.certType)
                                                    .font(TermexDesign.Typography.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            if selectedCertificateIDs.contains(cert.id) {
                                                Image(systemName: "checkmark.square.fill")
                                            } else {
                                                Image(systemName: "square")
                                            }
                                        }
                                    }
                                }
                            }
                            Button {
                                beginCertificateImport()
                            } label: {
                                Text("Import Certificate")
                                    .foregroundStyle(certificates.isEmpty ? .primary : .secondary)
                            }
                            .accessibilityIdentifier("editServer.importCertificate")
                        }
                    }
                }

                if capabilities.showsPersistentTmux {
                    Section("Persistent tmux Session") {
                        Toggle("Keep one session alive", isOn: $usePersistentTmux)
                            .accessibilityIdentifier("editServer.tmux.enabled")

                        if usePersistentTmux {
                            TextField("Start directory (optional)", text: $tmuxWorkingDirectory)
                                .textContentType(.none)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .focused($focusedField, equals: .tmuxWorkingDirectory)
                                .submitLabel(.done)
                                .onSubmit { focusedField = nil }
                            Text("When enabled, Termex creates or reuses one tmux session per server. Leave directory blank to start at your home directory.")
                                .font(TermexDesign.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Terminal Startup Command") {
                    TextField("Startup command (optional)", text: $startupCommand)
                        .textContentType(.none)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .startupCommand)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                        .accessibilityIdentifier("editServer.startupCommand")

                    if snippets.isEmpty {
                        Text("No startup snippets saved.")
                            .font(TermexDesign.Typography.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(snippets) { snippet in
                            startupSnippetRow(snippet)
                        }
                    }

                    missingStartupSnippetRows
                }

                Section("Startup Environment") {
                    TextEditor(text: $environmentText)
                        .font(TermexDesign.Typography.body.monospaced())
                        .frame(minHeight: 86)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("editServer.environment")
                }

                Section {
                    DisclosureGroup("Advanced terminal options", isExpanded: $showAdvancedTerminal) {
                        TextField("TERM (default xterm-256color)", text: $terminalTypeOverride)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("editServer.terminalType")

                        Picker("Encoding", selection: $textEncoding) {
                            Text("Default").tag(nil as TerminalTextEncoding?)
                            ForEach(TerminalTextEncoding.allCases) { encoding in
                                Text(encoding.displayName).tag(encoding as TerminalTextEncoding?)
                            }
                        }

                        Toggle("Mouse Reporting", isOn: $mouseReporting)
                        Toggle("Option as Meta", isOn: $optionAsMeta)
                        Toggle("Delete sends ^H", isOn: $deleteSendsBackspace)
                        Toggle("Force Line Mode", isOn: $forceLineMode)
                        Toggle("Allow Clipboard Writing", isOn: $allowClipboardWriting)

                        if capabilities.showsSSHOnlyTerminalOptions {
                            Toggle("SSHFP Check", isOn: $sshfpCheck)
                        }
                        if capabilities.showsAgentForwarding {
                            Toggle("Agent Forwarding", isOn: $agentForwarding)
                            Text("When on, the server can ask this device to sign with your keys. Forwarded-agent requests are signed without asking you each time, so only enable it for servers you trust.")
                                .font(TermexDesign.Typography.caption)
                                .foregroundStyle(.secondary)
                        }

                        if capabilities.showsSSHOnlyTerminalOptions {
                            TextField("Keepalive seconds (global default)", text: $keepAliveIntervalOverride)
                                .keyboardType(.numberPad)
                                .onChange(of: keepAliveIntervalOverride) { _, newValue in
                                    let digits = ServerPortInput.digitsOnly(newValue)
                                    if digits != newValue { keepAliveIntervalOverride = digits }
                                }
                                .accessibilityIdentifier("editServer.keepAliveInterval")
                        }
                    }
                }

                if capabilities.showsAuthentication {
                    if authMode != .password, !selectedKeyIDs.isEmpty {
                        Section("Key Certificates") {
                            ForEach(selectedKeys) { key in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(key.displayName)
                                        .font(TermexDesign.Typography.body)
                                    if attachedCertificateNames(for: key).isEmpty {
                                        Text("No certificates attached.")
                                            .font(TermexDesign.Typography.caption)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text(attachedCertificateNames(for: key).joined(separator: ", "))
                                            .font(TermexDesign.Typography.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                if capabilities.showsPortForwarding {
                    Section("Port Forwarding") {
                        if portForwards.isEmpty {
                            Text("No port forwards configured.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach($portForwards) { $forward in
                                PortForwardRow(forward: $forward)
                            }
                            .onDelete(perform: deletePortForward)
                        }
                        Button {
                            portForwards.append(PortForwardConfig())
                        } label: {
                            Text("Add Port Forward")
                        }
                        .accessibilityIdentifier("editServer.addPortForward")
                    }
                }

                if capabilities.showsJumpHost {
                    Section("Jump Host") {
                        Picker("Connect via", selection: Binding(
                            get: { selectedJumpHostID },
                            set: { selectedJumpHostID = $0; clearJumpHostChoice() }
                        )) {
                            Text("Direct Connection").tag(nil as UUID?)
                            ForEach(availableJumpHosts) { host in
                                Text(host.displayName).tag(host.id as UUID?)
                            }
                        }

                        if let choiceMessage = jumpHostChoiceMessage {
                            Label(choiceMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(TermexDesign.Typography.caption)
                                .foregroundStyle(.orange)
                            Button("Connect directly") { clearJumpHostChoice() }
                        }

                        if let jumpHostValidationMessage {
                            Label(jumpHostValidationMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(TermexDesign.Typography.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                if let errorMessage {
                    Text(errorMessage)
                        .font(TermexDesign.Typography.badge)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(.bar)
                        .accessibilityIdentifier("editServer.error")
                }
            }
            .navigationTitle(server == nil ? "Add Server" : "Edit Server")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                    }
                    .disabled(capabilities.showsJumpHost && jumpHostValidationMessage != nil)
                    .accessibilityIdentifier("editServer.save")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Button("Next") {
                        focusNextField()
                    }
                    .disabled(nextFocusedField == nil)
                    .accessibilityIdentifier("editServer.keyboardNext")
                    Spacer()
                    Button("Done") {
                        dismissKeyboard()
                    }
                    .accessibilityIdentifier("editServer.keyboardDone")
                }
            }
            .onAppear {
                loadConfigHosts()
                // Only .missing: a Keychain that cannot answer right now may still hold the password.
                if let passwordID = server?.passwordKeychainID {
                    isStoredPasswordMissing = SecureStoreAdapter.live.presenceStatus(passwordID) == .missing
                }
            }
            .sheet(item: $activeDocumentImport) { request in
                switch request {
                case .key:
                    DocumentImportSheet(
                        title: "Import Key",
                        contentTypes: [.data, .plainText],
                        onPick: { url in
                            importKeyFile(url)
                        }
                    )
                case .certificate:
                    DocumentImportSheet(
                        title: "Import Certificate",
                        contentTypes: [.data, .plainText],
                        onPick: { url in
                            importCertificateFile(url)
                        }
                    )
                }
            }
            .fileImporter(
                isPresented: $showingConfigImport,
                allowedContentTypes: [.folder, .plainText, .data],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    do {
                        try ConfigStore.saveBookmark(for: url)
                        loadConfigHosts()
                    } catch {
                        errorMessage = UserFacingMessage.config(error)
                    }
                case .failure(let error):
                    errorMessage = UserFacingMessage.config(error)
                }
            }
        }
    }

    private var storedPasswordHint: String {
        isStoredPasswordMissing
            ? "The password is not on this device. Enter it again."
            : "Leave blank to keep existing password."
    }

    @ViewBuilder
    private var missingStartupSnippetRows: some View {
        let commands = startupSnippetSelection.missingCommands(in: startupSnippetIDs)
        if !commands.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("Commands from snippets that are not on this device")
                Text(commands.joined(separator: "\n"))
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Remove These Commands", role: .destructive) {
                startupSnippetIDs.subtract(startupSnippetSelection.missingIDs(in: startupSnippetIDs))
            }
            .accessibilityIdentifier("editServer.removeMissingSnippets")
        }
    }

    private var nextFocusedField: EditServerFocusedField? {
        switch focusedField {
        case .name:
            return capabilities.showsRemoteEndpoint ? .hostname : nil
        case .hostname:
            return .port
        case .port:
            return .username
        case .username:
            return authMode == .password && capabilities.showsAuthentication ? .password : nil
        case .password, .tmuxWorkingDirectory, .startupCommand, nil:
            return nil
        }
    }

    private func focusNextField() {
        focusedField = nextFocusedField
    }

    private func dismissKeyboard() {
        focusedField = nil
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    private var capabilities: ServerTransportCapabilities {
        ServerTransportCapabilities(connectionTransport)
    }

    private var unavailableTransports: [ConnectionTransport] {
        ConnectionTransport.allCases.filter { !$0.isSelectable() }
    }

    private var transportUnavailableMessage: String? {
        connectionTransport.unavailableReason()
    }

    private func transportLabel(for transport: ConnectionTransport) -> String {
        guard !transport.isSelectable() else { return transport.displayName }
        return "\(transport.displayName) (Unavailable)"
    }

    private func save() {
        errorMessage = nil

        if let transportUnavailableMessage {
            errorMessage = transportUnavailableMessage
            return
        }

        if capabilities.showsRemoteEndpoint {
            var address = ServerAddressInput(hostname: hostname, username: username, portText: port)
            let addressMessage = address.splitPastedDestination()
            hostname = address.hostname
            username = address.username
            port = address.portText
            if let addressMessage {
                errorMessage = addressMessage
                focusedField = .hostname
                return
            }
            if let message = ServerEssentialsValidation.message(hostname: hostname, username: username, port: port) {
                let isBlank = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                errorMessage = message
                focusedField = isBlank(hostname) ? .hostname : isBlank(username) ? .username : .port
                return
            }
            if let message = ServerKeepAliveInput.message(
                keepAliveIntervalOverride,
                stored: server?.keepAliveIntervalOverride
            ) {
                errorMessage = message
                showAdvancedTerminal = true
                return
            }
            if let jumpHostChoiceMessage {
                errorMessage = jumpHostChoiceMessage
                return
            }
            if let jumpHostValidationMessage {
                errorMessage = jumpHostValidationMessage
                return
            }
        }

        do {
            try ServerProfileWriter.save(
                serverDraft(),
                mode: server.map(ServerProfileWriterMode.update) ?? .insert,
                context: modelContext
            )
        } catch {
            errorMessage = error.localizedDescription
            if case ServerProfileWriterError.missingPassword = error {
                focusedField = .password
            }
            return
        }
        dismiss()
    }

    private func serverDraft() -> OnboardingServerDraft {
        let portValue = Int(port.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let keyIDs = ServerKeySelection.ordered(
            selectedKeyIDs,
            stored: server?.preferredKeyIDs ?? [],
            listed: keys.map(\.keychainID)
        )
        return ServerProfileDraftBuilder(
            name: name,
            hostname: hostname,
            port: String(portValue),
            username: username,
            password: password,
            authMode: authMode,
            selectedKeyIDs: keyIDs,
            selectedCertificateIDs: Array(selectedCertificateIDs),
            identitiesOnly: identitiesOnly,
            portForwards: portForwards,
            jumpHost: .existing(selectedJumpHostID),
            usePersistentTmux: usePersistentTmux,
            tmuxWorkingDirectory: tmuxWorkingDirectory,
            startupCommand: startupCommand,
            startupSnippetIDs: Array(startupSnippetIDs),
            startupSnippetCommands: startupSnippetSelection.commands(for: startupSnippetIDs),
            environmentVariables: StartupCommandPlan.parseEnvironmentLines(environmentText),
            connectionTransport: connectionTransport,
            terminalTypeOverride: terminalTypeOverride,
            textEncoding: textEncoding,
            mouseReportingOverride: mouseReporting,
            optionAsMetaOverride: optionAsMeta,
            deleteSendsBackspaceOverride: deleteSendsBackspace,
            forceLineModeOverride: forceLineMode,
            allowClipboardWritingOverride: allowClipboardWriting,
            closeOnDisconnectOverride: storedCloseOnDisconnect,
            keepAliveIntervalOverride: Int(keepAliveIntervalOverride.trimmingCharacters(in: .whitespacesAndNewlines)),
            sshfpCheckOverride: sshfpCheck,
            agentForwardingOverride: agentForwarding
        ).makeDraft() ?? OnboardingServerDraft(
            name: name,
            hostname: hostname,
            port: portValue,
            username: username,
            password: password,
            authMode: authMode,
            preferredKeyIDs: keyIDs,
            preferredCertificateIDs: Array(selectedCertificateIDs),
            identitiesOnly: identitiesOnly,
            portForwards: portForwards,
            jumpHostID: selectedJumpHostID,
            startupSnippetIDs: Array(startupSnippetIDs),
            startupSnippetCommands: startupSnippetSelection.commands(for: startupSnippetIDs),
            environmentVariables: StartupCommandPlan.parseEnvironmentLines(environmentText)
        )
    }

    private func loadConfigHosts() {
        Task {
            do {
                // Ensure IO happens off main thread
                let hosts = try await Task.detached(priority: .userInitiated) {
                    try ConfigStore.resolveHosts()
                }.value

                await MainActor.run {
                    configHosts = hosts
                    configError = nil
                }
            } catch {
                await MainActor.run {
                    configHosts = []
                    configError = UserFacingMessage.config(error)
                }
            }
        }
    }

    private func applyConfigHost(_ host: ResolvedHostConfig) {
        let result = configImport.apply(
            host,
            to: SSHConfigFormFields(
                name: name,
                hostname: hostname,
                port: port,
                username: username,
                authMode: authMode,
                keyIDs: selectedKeyIDs,
                identitiesOnly: identitiesOnly,
                portForwards: portForwards,
                jumpHostID: selectedJumpHostID
            ),
            availableServers: availableJumpHosts,
            keys: keys
        )
        name = result.fields.name
        hostname = result.fields.hostname
        port = result.fields.port
        username = result.fields.username
        authMode = result.fields.authMode
        selectedKeyIDs = result.fields.keyIDs
        identitiesOnly = result.fields.identitiesOnly
        portForwards = result.fields.portForwards
        selectedJumpHostID = result.fields.jumpHostID
        errorMessage = result.jumpHostMessage
        jumpHostChoiceMessage = result.jumpHostMessage
    }

    private func clearJumpHostChoice() {
        if errorMessage == jumpHostChoiceMessage {
            errorMessage = nil
        }
        jumpHostChoiceMessage = nil
    }

    private func toggleKeySelection(_ id: String) {
        if selectedKeyIDs.contains(id) {
            selectedKeyIDs.remove(id)
        } else {
            selectedKeyIDs.insert(id)
        }
    }

    private func toggleCertificateSelection(_ id: UUID) {
        if selectedCertificateIDs.contains(id) {
            selectedCertificateIDs.remove(id)
        } else {
            selectedCertificateIDs.insert(id)
        }
    }

    /// Startup cannot ask for `{{placeholder}}` values, so a snippet that needs them cannot be chosen.
    /// One chosen earlier can still be cleared.
    private func startupSnippetRow(_ snippet: Snippet) -> some View {
        let isSelected = startupSnippetIDs.contains(snippet.id)
        let placeholders = SnippetPlaceholders.names(in: snippet.command)
        return Button {
            toggleStartupSnippet(snippet.id)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(snippet.displayName)
                    Text(snippet.command)
                        .font(TermexDesign.Typography.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !placeholders.isEmpty {
                        Text("Not sent at startup: needs values for \(placeholders.joined(separator: ", ")). Enter the finished command above instead.")
                            .font(TermexDesign.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
            }
        }
        .disabled(!placeholders.isEmpty && !isSelected)
    }

    private func toggleStartupSnippet(_ id: UUID) {
        if startupSnippetIDs.contains(id) {
            startupSnippetIDs.remove(id)
        } else {
            startupSnippetIDs.insert(id)
        }
    }

    private var startupSnippetSelection: StartupSnippetSelection {
        StartupSnippetSelection(
            storedIDs: Set(server?.startupSnippetIDs ?? []),
            storedCommands: server?.startupSnippetCommands ?? [],
            local: snippets
                .sorted {
                    if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                    return $0.createdAt < $1.createdAt
                }
                .map { (id: $0.id, command: $0.command) }
        )
    }

    private static func environmentText(from variables: [ServerEnvironmentVariable]) -> String {
        variables
            .filter(\.enabled)
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "\n")
    }

    private var selectedKeys: [KeyRecord] {
        keys.filter { selectedKeyIDs.contains($0.keychainID) }
    }

    private func beginKeyImport() {
        errorMessage = nil

        if let fixture = UITestBootstrap.keyFixture {
            importKey(name: fixture.name, text: fixture.text)
            return
        }

        activeDocumentImport = .key
    }

    private func beginCertificateImport() {
        errorMessage = nil

        if let fixture = UITestBootstrap.certificateFixture {
            importCertificate(name: fixture.name, text: fixture.text)
            return
        }

        activeDocumentImport = .certificate
    }

    private func attachedCertificateNames(for key: KeyRecord) -> [String] {
        let lookup = Dictionary(certificates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return key.certificateIDs.compactMap { lookup[$0]?.displayName }
    }

    private func deletePortForward(at offsets: IndexSet) {
        portForwards.remove(atOffsets: offsets)
    }

    private func importKeyFile(_ url: URL) {
        do {
            importKey(
                name: url.deletingPathExtension().lastPathComponent,
                text: try readUTF8TextFile(from: url, logger: Log.keyImport)
            )
        } catch {
            errorMessage = UserFacingMessage.keyImport(error)
        }
    }

    private func importCertificateFile(_ url: URL) {
        do {
            importCertificate(
                name: url.deletingPathExtension().lastPathComponent,
                text: try readUTF8TextFile(from: url, logger: Log.certImport)
            )
        } catch {
            errorMessage = UserFacingMessage.certificateImport(error)
        }
    }

    private func importKey(name: String, text: String) {
        do {
            let imported = try KeyImportService.importKey(
                name: name,
                keyText: text,
                modelContext: modelContext
            )
            selectedKeyIDs.insert(imported.keychainID)
            errorMessage = nil
        } catch {
            errorMessage = UserFacingMessage.keyImport(error)
        }
    }

    private func importCertificate(name: String, text: String) {
        do {
            let imported = try CertificateImportService.importCertificate(
                name: name,
                certText: text,
                modelContext: modelContext
            )
            selectedCertificateIDs.insert(imported.id)
            errorMessage = nil
        } catch {
            errorMessage = UserFacingMessage.certificateImport(error)
        }
    }

    private func readUTF8TextFile(from url: URL, logger: Logger) throws -> String {
        logger.debug(" inline import file selected: \(url.lastPathComponent, privacy: .public)")
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "Termex.FileImport", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Imported file must be UTF-8 text."
            ])
        }
        return text
    }

    /// Servers available as jump hosts (excludes self to prevent circular reference)
    private var availableJumpHosts: [ServerProfile] {
        allServers.filter { $0.id != server?.id }
    }

    private var jumpHostValidationMessage: String? {
        guard selectedJumpHostID != nil else { return nil }
        if ServerGraphValidator.createsCycle(serverID: server?.id, selectedJumpHostID: selectedJumpHostID, in: allServers) {
            return "This jump host creates a connection loop."
        }
        return nil
    }
}

struct PortForwardRow: View {
    @Binding var forward: PortForwardConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Type", selection: $forward.type) {
                ForEach(PortForwardType.allCases) { type in
                    Text(type.label).tag(type)
                }
            }
            .pickerStyle(.segmented)

            HStack {
                TextField("Bind Address", text: $forward.bindAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.none)
                TextField("Port", value: $forward.bindPort, format: .number.grouping(.never))
                    .keyboardType(.numberPad)
                    .textContentType(.none)
                    .frame(width: 80)
            }

            if forward.type != .dynamic {
                HStack {
                    TextField("Target Address", text: $forward.targetAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.none)
                    TextField("Port", value: $forward.targetPort, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                        .textContentType(.none)
                        .frame(width: 80)
                }
            }

            Text(forward.summary)
                .font(TermexDesign.Typography.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}
