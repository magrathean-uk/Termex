import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import CryptoKit
import TerminalScreen
import TerminalView
import DesignSystem

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ServerRecord.createdAt) private var servers: [ServerRecord]
    
    @State private var showingEditor = false
    @State private var editingServer: ServerRecord?
    
    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(
                    colors: [Color(hex: "0B0F1A"), Color(hex: "1A2335")],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()
                .overlay(
                    RadialGradient(
                        colors: [Color(hex: "E7C66A").opacity(0.25), .clear],
                        center: .topTrailing,
                        startRadius: 20,
                        endRadius: 260
                    )
                )

                VStack(alignment: .leading, spacing: 0) {
                    header
                        .padding(.top, DesignTokens.spacing[3])
                        .padding(.bottom, DesignTokens.spacing[2])
                        .padding(.horizontal, DesignTokens.spacing[3])

                    if servers.isEmpty {
                        emptyState
                    } else {
                        serverList
                    }

                    Spacer()
                }
            }
            .navigationTitle("")
        }
        .sheet(isPresented: $showingEditor) {
            ServerEditorSheet(server: editingServer) { config in
                if let existing = editingServer {
                    existing.update(from: config)
                } else {
                    modelContext.insert(ServerRecord(
                        name: config.displayName,
                        hostname: config.hostname,
                        port: config.port,
                        username: config.username,
                        authMethod: config.authMethod,
                        agentForwardingEnabled: config.agentForwardingEnabled,
                        jumpHostID: config.jumpHostID,
                        portForwardRules: config.portForwardRules,
                        publicKeyKeychainID: config.publicKeyKeychainID
                    ))
                }
                try? modelContext.save()
            }
        }
    }
    
    private var header: some View {
        HStack {
            TopTitleHeader(
                title: "Termex",
                subtitle: "Fast, focused SSH for iPhone and iPad."
            )
            Spacer()
        }
    }
    
    private var serverList: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(servers) { server in
                     NavigationLink {
                         TerminalScreen(server: server.hostConfig)
                     } label: {
                         GlassCard {
                             ServerRow(server: server)
                         }
                     }
                     .buttonStyle(.plain)
                }
                
                 Button {
                     showingEditor = true
                     editingServer = nil
                 } label: {
                     GlassCard {
                         Row {
                             Image(systemName: "plus.circle.fill")
                                 .font(.title3)
                                 .foregroundStyle(Color(hex: "4CD7C9"))
                         } content: {
                             VStack(alignment: .leading, spacing: 2) {
                                 Text("Add Server")
                                     .font(.header)
                                     .foregroundStyle(.white)
                                 Text("Quick setup for SSH, Mosh, and forwarding")
                                     .font(.caption)
                                     .foregroundStyle(.white.opacity(0.65))
                             }
                         }
                     }
                 }
                 .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .scrollContentBackground(.hidden)
    }
    
    private var emptyState: some View {
        VStack(spacing: DesignTokens.spacing[2]) {
            Image(systemName: "terminal")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(Color(hex: "4CD7C9"))

            Text("No servers yet")
                .font(.header)
                .foregroundStyle(.white)

            Text("Add your first SSH server to get started")
                .font(.body)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
        }
        .padding(DesignTokens.spacing[3])
        .frame(maxWidth: 280)
    }
}

struct ServerRow: View {
    let server: ServerRecord
    
    var body: some View {
        Row {
            Image(systemName: "checkmark.circle.fill")
                .font(.body)
                .foregroundStyle(Color(hex: "4CD7C9"))
        } content: {
            VStack(alignment: .leading, spacing: DesignTokens.spacing[0]) {
                Text(server.name.isEmpty ? server.hostname : server.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)

                HStack(spacing: DesignTokens.spacing[1]) {
                    Text("\(server.username)@\(server.hostname):\(server.port)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))

                    if let distro = server.distro {
                        Text(distro.displayName)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color(hex: "4CD7C9"))
                            .padding(.horizontal, DesignTokens.spacing[1])
                            .padding(.vertical, DesignTokens.spacing[0])
                            .background(Color.white.opacity(0.1))
                            .clipShape(Capsule())
                    }
                }
            }
        } trailing: {
            if server.agentForwardingEnabled {
                Image(systemName: "key.fill")
                    .font(.caption)
                    .foregroundStyle(Color(hex: "4CD7C9"))
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Edit") {

            }
            Button("Delete", role: .destructive) {

            }
        }
    }
}

struct ServerEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    
    let server: ServerRecord?
    var onSave: (HostConfig) -> Void
    
    @State private var name: String = ""
    @State private var hostname: String = ""
    @State private var port: String = "22"
    @State private var username: String = ""
    @State private var authSelection: Int = 0
    @State private var password: String = ""
    @State private var keyData: String = ""
    @State private var keyPassphrase: String = ""
    @State private var agentKeys: String = ""
    @State private var agentForwardingEnabled: Bool = true
    @State private var portForwardRules: [PortForwardRule] = []
    @State private var showKeyImporter: Bool = false
    @State private var existingAuthMethod: AuthMethod?
    
    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    if server != nil {
                        TextField("Name (optional)", text: $name)
                    } else {
                        Text("Name will default to host after connection. You can rename it later.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    TextField("IP Address", text: $hostname)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Port", text: $port)
                        .keyboardType(.numberPad)
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                
                Section("Authentication") {
                    PillSegmentedControl(options: ["Password", "Key", "Agent"], selection: $authSelection)
                    
                    if authSelection == 0 {
                        SecureField("Password", text: $password)
                    } else if authSelection == 1 {
                        Button("Import Private Key") { showKeyImporter = true }
                        TextEditor(text: $keyData)
                            .frame(minHeight: 100)
                            .font(.footnote)
                        SecureField("Key Passphrase (optional)", text: $keyPassphrase)
                        Text("Encrypted keys will be supported after agent channel work is complete.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        TextField("Keychain IDs (comma-separated)", text: $agentKeys)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    
                    Toggle("Agent Forwarding", isOn: $agentForwardingEnabled)
                }
                
                Section("Port Forwarding") {
                    ForEach($portForwardRules) { $rule in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Picker("Type", selection: $rule.kind) {
                                    Text("Local").tag(PortForwardRule.Kind.local)
                                    Text("Remote").tag(PortForwardRule.Kind.remote)
                                    Text("Dynamic").tag(PortForwardRule.Kind.dynamic)
                                }
                                .pickerStyle(.segmented)
                            }
                            TextField("Bind Address", text: $rule.bindAddress)
                            TextField("Bind Port", value: $rule.bindPort, formatter: NumberFormatter())
                            if rule.kind != .dynamic {
                                TextField("Target Host", text: $rule.targetHost)
                                TextField("Target Port", value: $rule.targetPort, formatter: NumberFormatter())
                            }
                            Toggle("Enabled", isOn: $rule.isEnabled)
                        }
                    }
                    
                    Button("Add Rule") {
                        portForwardRules.append(
                            PortForwardRule(kind: .local, bindPort: 2222, targetHost: "localhost", targetPort: 22)
                        )
                    }
                }
            }
            .navigationTitle(server == nil ? "New Server" : "Edit Server")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let authMethod = buildAuthMethod()
                        let config = HostConfig(
                            id: server?.id ?? UUID(),
                            displayName: name.isEmpty ? "" : name,
                            hostname: hostname,
                            port: Int(port) ?? 22,
                            username: username,
                            authMethod: authMethod,
                            agentForwardingEnabled: agentForwardingEnabled,
                            jumpHostID: nil,
                            portForwardRules: portForwardRules,
                            publicKeyKeychainID: nil,
                            publicKeyName: nil,
                            publicKeyFingerprint: nil,
                            distro: nil
                        )
                        onSave(config)
                        dismiss()
                    }
                    .disabled(hostname.isEmpty || username.isEmpty)
                }
            }
        }
        .onAppear {
            loadServerData()
        }
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 0) }
        .fileImporter(
            isPresented: $showKeyImporter,
            allowedContentTypes: [UTType.data, UTType.text, UTType.plainText],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first,
               let data = try? Data(contentsOf: url),
               let content = String(data: data, encoding: .utf8) {
                keyData = content
            }
        }
    }
    
    private func loadServerData() {
        if let server = server {
            name = server.name
            hostname = server.hostname
            port = String(server.port)
            username = server.username
            agentForwardingEnabled = server.agentForwardingEnabled
            portForwardRules = (try? JSONDecoder().decode([PortForwardRule].self, from: server.portForwardRulesData)) ?? []
            
            let auth = (try? JSONDecoder().decode(AuthMethod.self, from: server.authMethodData)) ?? .none
            existingAuthMethod = auth
            switch auth {
            case .password:
                authSelection = 0
            case .keyData:
                authSelection = 1
                keyPassphrase = ""
            case .agent:
                authSelection = 2
            case .keyFile:
                authSelection = 1
                keyPassphrase = ""
            case .none:
                authSelection = 0
            }
        } else {
            name = ""
            hostname = ""
            port = "22"
            username = ""
            authSelection = 0
            password = ""
            keyData = ""
            keyPassphrase = ""
            agentKeys = ""
            agentForwardingEnabled = true
            portForwardRules = []
            existingAuthMethod = nil
        }
    }
    
    private func buildAuthMethod() -> AuthMethod {
        switch authSelection {
        case 0:
            if password.isEmpty, let existing = existingAuthMethod, case .password = existing {
                return existing
            }
            let id = UUID().uuidString
            if let data = password.data(using: .utf8) {
                try? KeychainHelper.save(id: id, data: data)
            }
            return .password(keychainID: id)
        case 1:
            if keyData.isEmpty, let existing = existingAuthMethod {
                switch existing {
                case .keyData, .keyFile:
                    return existing
                default:
                    break
                }
            }
            let id = UUID().uuidString
            if let data = keyData.data(using: .utf8) {
                try? KeychainHelper.save(id: id, data: data)
            }
            let passphraseID = keyPassphrase.isEmpty ? nil : {
                let id = UUID().uuidString
                if let data = keyPassphrase.data(using: .utf8) {
                    try? KeychainHelper.save(id: id, data: data)
                }
                return id
            }()
            return .keyData(keychainID: id, passphraseKeychainID: passphraseID)
        case 2:
            if agentKeys.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let existing = existingAuthMethod,
               case .agent = existing {
                return existing
            }
            let ids = agentKeys
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return .agent(keychainIDs: ids)
        default:
            return .none
        }
    }
}
