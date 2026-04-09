import ConfigKit
import os
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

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

struct EditServerView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]
    @Query(sort: \CertificateRecord.name) private var certificates: [CertificateRecord]
    @Query(sort: \ServerProfile.name) private var allServers: [ServerProfile]

    private let server: ServerProfile?
    private let seed: ServerDraftSeed?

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
    @State private var selectedJumpHostID: UUID?
    @State private var activeDocumentImport: EditServerDocumentImportRequest?
    @State private var showingConfigImport = false

    init(server: ServerProfile?, seed: ServerDraftSeed? = nil) {
        self.server = server
        self.seed = seed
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
        _selectedJumpHostID = State(initialValue: server?.jumpHostID)
    }

    var body: some View {
        NavigationStack {
            Form {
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
                                        .font(.headline)
                                    Text("\(host.user ?? "?")@\(host.hostName):\(host.port ?? 22)")
                                        .font(.subheadline)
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
                Section("Server") {
                    TextField("Name", text: $name)
                        .textContentType(.none)
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)  // Legacy modifier sometimes helps

                    TextField("Host", text: $hostname)
                        .textContentType(.none)
                        .keyboardType(.asciiCapable)  // Critical for avoiding emoji/smart keyboard lag
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)

                    TextField("Port", text: $port)
                        .textContentType(.none)
                        .keyboardType(.numberPad)

                    TextField("Username", text: $username)
                        .textContentType(.none)
                        .keyboardType(.asciiCapable)
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)
                }

                Section("Authentication") {
                    Picker("Auth Mode", selection: $authMode) {
                        Text("Password").tag(AuthMode.password)
                        Text("Key").tag(AuthMode.key)
                        Text("Auto").tag(AuthMode.auto)
                    }
                    .pickerStyle(.segmented)

                    if authMode != .key {
                        SecureField("Password", text: $password)
                            .textContentType(.none)
                            .autocorrectionDisabled()
                        if server?.passwordKeychainID != nil {
                            Text("Leave blank to keep existing password.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if authMode != .password {
                        Toggle("IdentitiesOnly", isOn: $identitiesOnly)
                        if keys.isEmpty {
                            Button {
                                beginKeyImport()
                            } label: {
                                Label("Import a Key", systemImage: "square.and.arrow.down")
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
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if selectedKeyIDs.contains(key.keychainID) {
                                            Image(systemName: "checkmark.circle.fill")
                                        } else {
                                            Image(systemName: "circle")
                                        }
                                    }
                                }
                            }
                            Button {
                                beginKeyImport()
                            } label: {
                                Label("Import Another Key", systemImage: "square.and.arrow.down")
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityIdentifier("editServer.importKey")
                        }
                    }
                }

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
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if selectedCertificateIDs.contains(cert.id) {
                                            Image(systemName: "checkmark.circle.fill")
                                        } else {
                                            Image(systemName: "circle")
                                        }
                                    }
                                }
                            }
                        }
                        Button {
                            beginCertificateImport()
                        } label: {
                            Label(
                                certificates.isEmpty ? "Import a Certificate" : "Import Another Certificate",
                                systemImage: "checkmark.seal"
                            )
                            .foregroundStyle(certificates.isEmpty ? .primary : .secondary)
                        }
                        .accessibilityIdentifier("editServer.importCertificate")
                    }
                }

                Section("Persistent tmux Session") {
                    Toggle("Keep one session alive", isOn: $usePersistentTmux)

                    if usePersistentTmux {
                        TextField("Start directory (optional)", text: $tmuxWorkingDirectory)
                            .textContentType(.none)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                        Text("When enabled, Termex creates or reuses one tmux session per server. Leave directory blank to start at your home directory.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Terminal Startup Command") {
                    TextField("Startup command (optional)", text: $startupCommand)
                        .textContentType(.none)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("Command is sent after shell startup. Keep to one line for compatibility.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if authMode != .password, !selectedKeyIDs.isEmpty {
                    Section("Key Certificates") {
                        ForEach(selectedKeys) { key in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(key.displayName)
                                    .font(.subheadline)
                                if attachedCertificateNames(for: key).isEmpty {
                                    Text("No certificates attached.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text(attachedCertificateNames(for: key).joined(separator: ", "))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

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
                        Label("Add Port Forward", systemImage: "plus")
                    }
                }

                Section("Jump Host") {
                    Picker("Connect via", selection: $selectedJumpHostID) {
                        Text("Direct Connection").tag(nil as UUID?)
                        ForEach(availableJumpHosts) { host in
                            Text(host.displayName).tag(host.id as UUID?)
                        }
                    }

                    if let jumpHostValidationMessage {
                        Label(jumpHostValidationMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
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
                    .disabled(jumpHostValidationMessage != nil)
                }
            }
            .onAppear {
                loadConfigHosts()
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

    private func save() {
        errorMessage = nil

        let trimmedHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let portValue = Int(port.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 22

        guard !trimmedHost.isEmpty, !trimmedUser.isEmpty else {
            errorMessage = "Host and username are required."
            return
        }
        guard (1...65_535).contains(portValue) else {
            errorMessage = "Port must be between 1 and 65535."
            return
        }
        if let jumpHostValidationMessage {
            errorMessage = jumpHostValidationMessage
            return
        }

        var passwordID = server?.passwordKeychainID
        if authMode != .key {
            if !password.isEmpty {
                do {
                    let id = UUID().uuidString
                    try LocalSecureStore.save(id: id, data: Data(password.utf8))
                    if let existing = passwordID {
                        LocalSecureStore.delete(id: existing)
                    }
                    passwordID = id
                } catch {
                    errorMessage = "Failed to store password."
                    return
                }
            } else if server == nil && authMode == .password {
                errorMessage = "Password is required."
                return
            }
        }

        if let validationError = validateAuthenticationInputs(passwordKeychainID: passwordID) {
            errorMessage = validationError
            return
        }

        if let server {
            server.name = trimmedName
            server.hostname = trimmedHost
            server.port = portValue
            server.username = trimmedUser
            server.passwordKeychainID = passwordID
            server.authMode = authMode
            server.preferredKeyIDs = Array(selectedKeyIDs)
            server.preferredCertificateIDs = Array(selectedCertificateIDs)
            server.identitiesOnly = identitiesOnly
            server.portForwards = portForwards
            server.usePersistentTmux = usePersistentTmux
            server.tmuxWorkingDirectory = tmuxWorkingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : tmuxWorkingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            server.startupCommand = startupCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : startupCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            server.jumpHostID = selectedJumpHostID
        } else {
            let profile = ServerProfile(
                name: trimmedName,
                hostname: trimmedHost,
                port: portValue,
                username: trimmedUser,
                passwordKeychainID: passwordID,
                authModeRaw: authMode.rawValue,
                preferredKeyIDsData: try? JSONEncoder().encode(Array(selectedKeyIDs)),
                preferredCertificateIDsData: try? JSONEncoder().encode(
                    Array(selectedCertificateIDs)),
                identitiesOnly: identitiesOnly,
                portForwardsData: try? JSONEncoder().encode(portForwards),
                jumpHostID: selectedJumpHostID,
                usePersistentTmux: usePersistentTmux,
                tmuxWorkingDirectory: tmuxWorkingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? nil
                    : tmuxWorkingDirectory.trimmingCharacters(in: .whitespacesAndNewlines),
                startupCommand: startupCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? nil
                    : startupCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            modelContext.insert(profile)
        }

        do {
            try modelContext.save()
        } catch {
            errorMessage = "Failed to save server: \(error.localizedDescription)"
            return
        }
        dismiss()
    }

    private func validateAuthenticationInputs(passwordKeychainID: String?) -> String? {
        let hasPassword = !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || passwordKeychainID != nil
        let hasSelectedKeys = !selectedKeyIDs.isEmpty || !resolvedConfigKeyIDs().isEmpty

        switch authMode {
        case .password:
            return hasPassword ? nil : "Password auth requires a saved password."
        case .key:
            return hasSelectedKeys ? nil : "Key auth requires at least one imported key that matches this server."
        case .auto:
            return (hasPassword || hasSelectedKeys) ? nil : "Auto auth requires a password or at least one imported key."
        }
    }

    private func resolvedConfigKeyIDs() -> [String] {
        let snapshot = ServerSnapshot(
            id: server?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            hostname: hostname.trimmingCharacters(in: .whitespacesAndNewlines),
            port: Int(port.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 22,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            passwordKeychainID: server?.passwordKeychainID,
            authMode: authMode,
            preferredKeyIDs: Array(selectedKeyIDs),
            preferredCertificateIDs: Array(selectedCertificateIDs),
            identitiesOnly: identitiesOnly,
            portForwards: portForwards,
            jumpHostID: selectedJumpHostID
        )
        guard let config = try? resolveConfig(for: snapshot) else {
            return []
        }
        return preferredKeyIDs(from: config, server: snapshot, records: keys)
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
        let alias = host.hostAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        if !alias.isEmpty {
            name = alias
        }
        hostname = host.hostName
        if let hostPort = host.port {
            port = String(hostPort)
        }
        if let hostUser = host.user {
            username = hostUser
        }
        if let configIdentitiesOnly = host.identitiesOnly {
            identitiesOnly = configIdentitiesOnly
        }

        let configForwards = SSHConfigImportSupport.portForwards(from: host)
        if !configForwards.isEmpty {
            portForwards = configForwards
        }

        if let jumpID = SSHConfigImportSupport.resolveJumpHostID(
            from: host.proxyJump,
            availableServers: availableJumpHosts
        ) {
            selectedJumpHostID = jumpID
        }

        if !host.identityFiles.isEmpty, authMode == .password {
            authMode = .key
        }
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
        let lookup = Dictionary(uniqueKeysWithValues: certificates.map { ($0.id, $0) })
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
            errorMessage = "Couldn't import the certificate. \(error.localizedDescription)"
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
            errorMessage = "Couldn't import the certificate. \(error.localizedDescription)"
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
                TextField("Port", value: $forward.bindPort, format: .number)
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
                    TextField("Port", value: $forward.targetPort, format: .number)
                        .keyboardType(.numberPad)
                        .textContentType(.none)
                        .frame(width: 80)
                }
            }

            Text(forward.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}
