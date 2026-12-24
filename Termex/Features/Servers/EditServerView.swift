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
    /// The forwards of the SSH config that filled this form.
    @State private var configForwards: [PortForwardConfig] = []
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
    /// Nil follows the default in Settings.
    @State private var allowClipboardWriting: Bool?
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
    /// Names the environment line that kept the form from being saved.
    @State private var environmentMessage: String?
    @State private var connectionTest = ServerConnectionTestModel()
    /// The form as it was opened, to notice changes that closing it would lose.
    @State private var startingValues: [AnyHashable]?
    @State private var isConfirmingDiscard = false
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
        _usePersistentTmux = State(initialValue: server?.usePersistentTmux ?? true)
        _tmuxWorkingDirectory = State(initialValue: server?.tmuxWorkingDirectory ?? "")
        _startupCommand = State(initialValue: server?.startupCommand ?? "")
        _startupSnippetIDs = State(initialValue: Set(server?.startupSnippetIDs ?? []))
        _environmentText = State(initialValue: StartupCommandPlan.environmentText(from: server?.environmentVariables ?? []))
        _connectionTransport = State(initialValue: server?.connectionTransport ?? .ssh)
        _terminalTypeOverride = State(initialValue: server?.terminalTypeOverride ?? "")
        _textEncoding = State(initialValue: server?.textEncoding)
        _mouseReporting = State(initialValue: server?.mouseReportingOverride ?? true)
        _optionAsMeta = State(initialValue: server?.optionAsMetaOverride ?? true)
        _deleteSendsBackspace = State(initialValue: server?.deleteSendsBackspaceOverride ?? false)
        _forceLineMode = State(initialValue: server?.forceLineModeOverride ?? false)
        _allowClipboardWriting = State(initialValue: server?.allowClipboardWritingOverride)
        _keepAliveIntervalOverride = State(initialValue: server?.keepAliveIntervalOverride.map(String.init) ?? "")
        _sshfpCheck = State(initialValue: server?.sshfpCheckOverride ?? false)
        _agentForwarding = State(initialValue: server?.agentForwardingOverride ?? false)
        _selectedJumpHostID = State(initialValue: server?.jumpHostID)
    }

    var body: some View {
        NavigationStack {
            Form {
                serverSection

                Section("Connection") {
                    Picker("Transport", selection: $connectionTransport) {
                        ForEach(ConnectionTransport.offered(savedTransport: server?.connectionTransport)) { transport in
                            Text(transportLabel(for: transport))
                                .tag(transport)
                                .disabled(!transport.isSelectable())
                        }
                    }
                    .accessibilityIdentifier("editServer.transport")

                    if let transportUnavailableMessage {
                        Text(transportUnavailableMessage)
                            .font(TermexDesign.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                    if connectionTransport == .mosh {
                        Text(MoshLicence.notice)
                            .font(TermexDesign.Typography.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("editServer.moshLicence")
                    }
                    if !capabilities.showsRemoteEndpoint {
                        Text("Local runs on this device. It has no host, login, jump host, port forwarding or tmux.")
                            .font(TermexDesign.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if capabilities.showsAuthentication {
                    authenticationSection
                    if authMode != .password {
                        certificatesSection
                    }
                    connectionTestSection
                }

                if capabilities.showsPersistentTmux {
                    Section("Persistent tmux Session") {
                        Toggle("Keep One Session Alive", isOn: $usePersistentTmux)
                            .accessibilityIdentifier("editServer.tmux.enabled")

                        if usePersistentTmux {
                            LabeledContent("Directory") {
                                TextField("Optional", text: $tmuxWorkingDirectory)
                                    .textContentType(.none)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                    .focused($focusedField, equals: .tmuxWorkingDirectory)
                                    .submitLabel(.done)
                                    .onSubmit { focusedField = nil }
                            }
                            Text("When enabled, Termex creates or reuses one tmux session per server. Leave directory blank to start at your home directory. If tmux is not installed on the server, Termex offers to connect without it.")
                                .font(TermexDesign.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Terminal Startup Command") {
                    LabeledContent("Command") {
                        TextField("Optional", text: $startupCommand)
                            .textContentType(.none)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .startupCommand)
                            .submitLabel(.done)
                            .onSubmit { focusedField = nil }
                            .accessibilityIdentifier("editServer.startupCommand")
                    }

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

                Section {
                    TextEditor(text: $environmentText)
                        .font(TermexDesign.Typography.body.monospaced())
                        .frame(minHeight: 86)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("editServer.environment")
                        .onChange(of: environmentText) { _, _ in environmentMessage = nil }
                    if let environmentMessage {
                        Label(environmentMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(TermexDesign.Typography.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("Startup Environment")
                } footer: {
                    Text("One NAME=value for each line. A # in front switches a variable off. A tmux session gets these values when it is created. A session that already runs keeps its old ones. iCloud sync copies these values, so do not keep secrets here.")
                }

                Section {
                    DisclosureGroup("Advanced terminal options", isExpanded: $showAdvancedTerminal) {
                        LabeledContent("TERM") {
                            TextField("xterm-256color", text: $terminalTypeOverride)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .accessibilityIdentifier("editServer.terminalType")
                        }

                        // The local shell runs inside the app and always uses UTF-8.
                        if capabilities.showsSSHOnlyTerminalOptions {
                            Picker("Encoding", selection: $textEncoding) {
                                Text("Default").tag(nil as TerminalTextEncoding?)
                                ForEach(TerminalTextEncoding.allCases) { encoding in
                                    Text(encoding.displayName).tag(encoding as TerminalTextEncoding?)
                                }
                            }
                        }

                        Toggle("Mouse Reporting", isOn: $mouseReporting)
                        Toggle("Option as Meta", isOn: $optionAsMeta)
                        Toggle("Delete Sends ^H", isOn: $deleteSendsBackspace)
                        Toggle("Force Line Mode", isOn: $forceLineMode)
                        Picker("Allow Clipboard Writing", selection: $allowClipboardWriting) {
                            Text("Default").tag(nil as Bool?)
                            Text("On").tag(true as Bool?)
                            Text("Off").tag(false as Bool?)
                        }

                        if capabilities.showsSSHOnlyTerminalOptions {
                            Toggle("SSHFP Check", isOn: $sshfpCheck)
                            Text("Before Termex asks you to trust a new host key, it compares the key with the server's SSHFP record in DNS and tells you the result. You still decide. The lookup sends the server's host name to Cloudflare's DNS service (cloudflare-dns.com).")
                                .font(TermexDesign.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                        if capabilities.showsAgentForwarding {
                            Toggle("Agent Forwarding", isOn: $agentForwarding)
                            Text("When on, the server can ask this device to sign with your keys. Forwarded-agent requests are signed without asking you each time, so only enable it for servers you trust. Secure Enclave keys are never forwarded. The connection report lists the forwarded keys.")
                                .font(TermexDesign.Typography.caption)
                                .foregroundStyle(.secondary)
                        }

                        if capabilities.showsSSHOnlyTerminalOptions {
                            LabeledContent("Keepalive seconds") {
                                TextField("Global default", text: $keepAliveIntervalOverride)
                                    .keyboardType(.numberPad)
                                    .onChange(of: keepAliveIntervalOverride) { _, newValue in
                                        let digits = ServerPortInput.digitsOnly(newValue)
                                        if digits != newValue { keepAliveIntervalOverride = digits }
                                    }
                                    .accessibilityIdentifier("editServer.keepAliveInterval")
                            }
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
                            if let missingID = missingJumpHostID {
                                Text("Missing Server").tag(missingID as UUID?)
                            }
                            ForEach(availableJumpHosts) { host in
                                Text(host.displayName).tag(host.id as UUID?)
                            }
                        }

                        if connectionTransport == .mosh, selectedJumpHostID != nil {
                            Text("Mosh cannot go through a jump host. Set the transport to SSH to use one.")
                                .font(TermexDesign.Typography.caption)
                                .foregroundStyle(.secondary)
                        }

                        if let choiceMessage = jumpHostChoiceMessage {
                            Label(choiceMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(TermexDesign.Typography.caption)
                                .foregroundStyle(.orange)
                            Button("Connect Directly") { clearJumpHostChoice() }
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
            .plainPunctuationInCommandFields()
            .connectionTestPassphrasePrompt(connectionTest)
            .onChange(of: testFingerprint) { _, fingerprint in
                connectionTest.draftChanged(to: fingerprint)
            }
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasUnsavedChanges {
                            isConfirmingDiscard = true
                        } else {
                            dismiss()
                        }
                    }
                    .confirmationDialog(
                        "Discard Changes?",
                        isPresented: $isConfirmingDiscard,
                        titleVisibility: .visible
                    ) {
                        Button("Discard Changes", role: .destructive) { dismiss() }
                        Button("Keep Editing", role: .cancel) {}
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
                if startingValues == nil { startingValues = formValues }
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
                        // Names what the config changes for saved servers and what Termex does not use.
                        errorMessage = try ConfigStore.importConfig(from: url, in: modelContext)
                        loadConfigHosts()
                    } catch {
                        errorMessage = UserFacingMessage.config(error)
                    }
                case .failure(let error):
                    errorMessage = UserFacingMessage.config(error)
                }
            }
        }
        .interactiveDismissDisabled(hasUnsavedChanges)
        .onDisappear { connectionTest.cancel() }
    }

    private var serverSection: some View {
        Section("Server") {
            LabeledContent("Name") {
                TextField("Server Name", text: $name)
                    .textContentType(.none)
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)
                    .focused($focusedField, equals: .name)
                    .submitLabel(.next)
                    .onSubmit { focusedField = capabilities.showsRemoteEndpoint ? .hostname : nil }
                    .accessibilityIdentifier("editServer.name")
            }

            if capabilities.showsRemoteEndpoint {
                LabeledContent("Host") {
                    TextField("server.example.com", text: $hostname)
                        .textContentType(.none)
                        .keyboardType(.asciiCapable)  // Critical for avoiding emoji/smart keyboard lag
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)
                        .focused($focusedField, equals: .hostname)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .port }
                        .accessibilityIdentifier("editServer.host")
                }

                LabeledContent("Port") {
                    TextField("22", text: $port)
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
                }

                LabeledContent("Username") {
                    TextField("root", text: $username)
                        .textContentType(.username)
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

                sshConfigRow
            }
        }
    }

    /// Hidden while no SSH config is imported. One that cannot be read can be imported again here.
    @ViewBuilder
    private var sshConfigRow: some View {
        if !configHosts.isEmpty {
            NavigationLink("Fill from SSH Config") {
                SSHConfigHostPicker(hosts: configHosts, onSelect: applyConfigHost)
            }
            .accessibilityIdentifier("editServer.sshConfig")
            Text("These values win over an imported SSH config. The config is used for the port while it is 22 here, for the address when the host is one of its aliases, and for the jump host when none is chosen.")
                .font(TermexDesign.Typography.caption)
                .foregroundStyle(.secondary)
        } else if let configError {
            Text(configError)
                .font(TermexDesign.Typography.caption)
                .foregroundStyle(.secondary)
            Button("Import SSH Config") {
                showingConfigImport = true
            }
        }
    }

    private var authenticationSection: some View {
        Section("Authentication") {
            Picker("Auth Mode", selection: Binding(
                get: { authMode },
                set: { chooseAuthMode($0) }
            )) {
                Text("Password").tag(AuthMode.password)
                Text("Key").tag(AuthMode.key)
                Text("Auto").tag(AuthMode.auto)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("editServer.authMode")

            if authMode != .key {
                LabeledContent("Password") {
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .password)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                        .accessibilityIdentifier("editServer.password")
                }
                if server?.passwordKeychainID != nil {
                    Text(storedPasswordHint)
                        .font(TermexDesign.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if authMode != .password {
                Toggle("IdentitiesOnly", isOn: $identitiesOnly)
                Text("When on, only the keys selected here are offered. When off and no key is selected, Termex offers up to four of your keys.")
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
                ForEach(keys) { key in
                    selectionToggle(
                        title: key.displayName,
                        subtitle: key.keyType,
                        isOn: selectionBinding(key.keychainID, in: $selectedKeyIDs)
                    )
                }
                Button("Import Key") {
                    beginKeyImport()
                }
                .accessibilityIdentifier("editServer.importKey")
                GenerateKeyRows(accessibilityIdentifier: "editServer.generateKey") { key in
                    selectedKeyIDs.insert(key.keychainID)
                }
            }
        }
    }

    private var certificatesSection: some View {
        Section("Certificates") {
            if certificates.isEmpty {
                Text("No certificates imported yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(certificates) { certificate in
                    selectionToggle(
                        title: certificate.displayName,
                        subtitle: certificate.certType,
                        isOn: selectionBinding(certificate.id, in: $selectedCertificateIDs)
                    )
                }
            }
            Button("Import Certificate") {
                beginCertificateImport()
            }
            .accessibilityIdentifier("editServer.importCertificate")
        }
    }

    private var connectionTestSection: some View {
        Section {
            ServerConnectionTestRows(
                status: connectionTest.status(for: testFingerprint),
                accessibilityIdentifier: "editServer.testConnection",
                onTest: testConnection
            )
        } header: {
            Text("Test")
        } footer: {
            Text("Optional. Signs in with the details of this form, without saving them.")
        }
    }

    private func selectionToggle(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func selectionBinding<ID: Hashable>(_ id: ID, in selection: Binding<Set<ID>>) -> Binding<Bool> {
        Binding(
            get: { selection.wrappedValue.contains(id) },
            set: { isSelected in
                if isSelected {
                    selection.wrappedValue.insert(id)
                } else {
                    selection.wrappedValue.remove(id)
                }
            }
        )
    }

    private func chooseAuthMode(_ mode: AuthMode) {
        authMode = mode
        selectedKeyIDs = ServerKeySelection.preselecting(
            AppSettings.shared.defaultKeyID,
            in: selectedKeyIDs,
            authMode: mode,
            isNewServer: server == nil,
            listed: keys.map(\.keychainID)
        )
    }

    private var hasUnsavedChanges: Bool {
        guard let startingValues else { return false }
        return startingValues != formValues
    }

    /// Everything that this form can change.
    private var formValues: [AnyHashable] {
        var values: [AnyHashable] = [name, hostname, port, username, password, authMode]
        values += [selectedKeyIDs, selectedCertificateIDs, identitiesOnly, portForwards] as [AnyHashable]
        values += [usePersistentTmux, tmuxWorkingDirectory, startupCommand, startupSnippetIDs, environmentText] as [AnyHashable]
        values += [connectionTransport, terminalTypeOverride, AnyHashable(textEncoding), mouseReporting] as [AnyHashable]
        values += [optionAsMeta, deleteSendsBackspace, forceLineMode, AnyHashable(allowClipboardWriting)] as [AnyHashable]
        values += [keepAliveIntervalOverride, sshfpCheck, agentForwarding, AnyHashable(selectedJumpHostID)] as [AnyHashable]
        return values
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

    private var transportUnavailableMessage: String? {
        connectionTransport.unavailableReason()
    }

    private func transportLabel(for transport: ConnectionTransport) -> String {
        guard !transport.isSelectable() else { return transport.displayName }
        return "\(transport.displayName) (Unavailable)"
    }

    /// Checks what both saving and testing need. Says what is wrong and returns false otherwise.
    private func validateFields() -> Bool {
        errorMessage = nil

        if let transportUnavailableMessage {
            errorMessage = transportUnavailableMessage
            return false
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
                return false
            }
            if let message = ServerEssentialsValidation.message(hostname: hostname, username: username, port: port) {
                let isBlank = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                errorMessage = message
                focusedField = isBlank(hostname) ? .hostname : isBlank(username) ? .username : .port
                return false
            }
            if let message = ServerKeepAliveInput.message(
                keepAliveIntervalOverride,
                stored: server?.keepAliveIntervalOverride
            ) {
                errorMessage = message
                showAdvancedTerminal = true
                return false
            }
            if let jumpHostChoiceMessage {
                errorMessage = jumpHostChoiceMessage
                return false
            }
            if let jumpHostValidationMessage {
                errorMessage = jumpHostValidationMessage
                return false
            }
        }

        return true
    }

    private func save() {
        guard validateFields() else { return }
        if let message = StartupCommandPlan.environmentProblem(in: environmentText) {
            environmentMessage = message
            errorMessage = message
            return
        }

        guard let draft = serverDraft() else { return }
        do {
            let serverID = try ServerProfileWriter.save(
                draft,
                mode: server.map(ServerProfileWriterMode.update) ?? .insert,
                context: modelContext
            )
            // One that was removed here must not come back from the SSH config.
            ForwardingCoordinator.noteForwardsTakenOver(configForwards, serverID: serverID)
        } catch {
            errorMessage = error.localizedDescription
            if case ServerProfileWriterError.missingPassword = error {
                focusedField = .password
            }
            return
        }
        dismiss()
    }

    /// Nil while the host or the user name of a remote server is empty.
    private func serverDraft() -> OnboardingServerDraft? {
        let keyIDs = ServerKeySelection.ordered(
            selectedKeyIDs,
            stored: server?.preferredKeyIDs ?? [],
            listed: keys.map(\.keychainID)
        )
        return ServerProfileDraftBuilder(
            name: name,
            hostname: hostname,
            port: port,
            username: username,
            password: password,
            authMode: authMode,
            selectedKeyIDs: keyIDs,
            selectedCertificateIDs: Array(selectedCertificateIDs),
            identitiesOnly: identitiesOnly,
            portForwards: portForwards,
            jumpHost: .existing(selectedJumpHostID),
            usePersistentTmux: usePersistentTmux && capabilities.showsPersistentTmux,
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
        ).makeDraft()
    }

    private var testFingerprint: OnboardingProbeFingerprint? {
        capabilities.showsRemoteEndpoint ? serverDraft().map(OnboardingProbeFingerprint.init) : nil
    }

    private func testConnection() {
        guard validateFields(), let draft = serverDraft() else { return }
        dismissKeyboard()
        connectionTest.start(
            draft,
            serverID: server?.id,
            savedPasswordID: server?.passwordKeychainID,
            container: modelContext.container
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
            } catch ConfigStoreError.missingBookmark {
                configHosts = []
                configError = nil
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
        configForwards = SSHConfigImportSupport.portForwards(from: host)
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

    /// Startup cannot ask for `{{placeholder}}` values, so a snippet that needs them cannot be chosen.
    /// One chosen earlier can still be cleared.
    private func startupSnippetRow(_ snippet: Snippet) -> some View {
        let isSelected = startupSnippetIDs.contains(snippet.id)
        let placeholders = SnippetPlaceholders.names(in: snippet.command)
        return Toggle(isOn: selectionBinding(snippet.id, in: $startupSnippetIDs)) {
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
        }
        .disabled(!placeholders.isEmpty && !isSelected)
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

    /// The selected jump host when no saved server has its identifier any more.
    private var missingJumpHostID: UUID? {
        guard let selectedJumpHostID, !allServers.contains(where: { $0.id == selectedJumpHostID }) else { return nil }
        return selectedJumpHostID
    }

    private var jumpHostValidationMessage: String? {
        guard selectedJumpHostID != nil else { return nil }
        if missingJumpHostID != nil {
            return ServerGraphValidator.missingJumpHostMessage
        }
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

            addressRow("Bind Address", text: $forward.bindAddress)
            portRow("Bind Port", value: $forward.bindPort)
            ForwardExposureWarning(bindAddress: forward.bindAddress, listensOnServer: forward.type == .remote)

            if forward.type != .dynamic {
                addressRow("Target Address", text: $forward.targetAddress)
                portRow("Target Port", value: $forward.targetPort)
            }

            if forward.type == .dynamic {
                Text(ForwardsView.socksHint(bindAddress: forward.bindAddress, bindPort: String(forward.bindPort)))
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
            }

            Text(forward.summary)
                .font(TermexDesign.Typography.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func addressRow(_ title: String, text: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField("127.0.0.1", text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.none)
                .multilineTextAlignment(.trailing)
        }
    }

    private func portRow(_ title: String, value: Binding<Int>) -> some View {
        LabeledContent(title) {
            TextField("Port", value: value, format: .number.grouping(.never))
                .keyboardType(.numberPad)
                .textContentType(.none)
                .multilineTextAlignment(.trailing)
        }
    }
}
