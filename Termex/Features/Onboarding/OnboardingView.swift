import ConfigKit
@preconcurrency import NIOSSH
import os
import SSHCore
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct OnboardingJumpHostDraft: Equatable {
    var name: String
    var hostname: String
    var port: Int
    var username: String
    var password: String
    var authMode: AuthMode
    var preferredKeyIDs: [String]
    var preferredCertificateIDs: [UUID]
    var identitiesOnly: Bool
}

struct OnboardingServerDraft: Equatable {
    var name: String
    var hostname: String
    var port: Int
    var username: String
    var password: String
    var authMode: AuthMode
    var preferredKeyIDs: [String]
    var preferredCertificateIDs: [UUID]
    var identitiesOnly: Bool
    var portForwards: [PortForwardConfig]
    var jumpHostID: UUID?
    var usePersistentTmux: Bool = false
    var tmuxWorkingDirectory: String? = nil
    var startupCommand: String = ""
    var startupSnippetIDs: [UUID] = []
    var startupSnippetCommands: [String] = []
    var environmentVariables: [ServerEnvironmentVariable] = []
    var connectionTransport: ConnectionTransport = .ssh
    var terminalTypeOverride: String? = nil
    var textEncoding: TerminalTextEncoding? = nil
    var mouseReportingOverride: Bool? = nil
    var optionAsMetaOverride: Bool? = nil
    var deleteSendsBackspaceOverride: Bool? = nil
    var forceLineModeOverride: Bool? = nil
    var allowClipboardWritingOverride: Bool? = nil
    var closeOnDisconnectOverride: Bool? = nil
    var keepAliveIntervalOverride: Int? = nil
    var sshfpCheckOverride: Bool? = nil
    var agentForwardingOverride: Bool? = nil
    var customJumpHost: OnboardingJumpHostDraft?
}

enum OnboardingAuthenticationValidation {
    static func message(authMode: AuthMode, password: String, selectedKeyIDs: [String]) -> String? {
        let hasPassword = !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasKey = !selectedKeyIDs.isEmpty
        switch authMode {
        case .password where !hasPassword:
            return "Password is required for Password auth mode."
        case .key where !hasKey:
            return "Key auth requires at least one selected or imported key."
        case .auto where !hasPassword && !hasKey:
            return "Auto auth requires a password or at least one selected/imported key."
        default:
            return nil
        }
    }
}

private enum IdentityImportTarget {
    case destination
    case jumpHost

    var debugName: String {
        switch self {
        case .destination:
            return "destination"
        case .jumpHost:
            return "jumpHost"
        }
    }
}

private enum OnboardingDocumentImportRequest: Identifiable, Equatable {
    case key(IdentityImportTarget)
    case certificate(IdentityImportTarget)

    var id: String {
        switch self {
        case let .key(target):
            return "key-\(target.debugName)"
        case let .certificate(target):
            return "certificate-\(target.debugName)"
        }
    }
}

/// Guided onboarding + first server setup shown on first app launch.
struct OnboardingView: View {
    let onComplete: (OnboardingServerDraft?) -> Void
    let onDemoMode: (() -> Void)?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]
    @Query(sort: \CertificateRecord.name) private var certificates: [CertificateRecord]
    @Query(sort: \ServerProfile.name) private var allServers: [ServerProfile]

    @State private var step: OnboardingStep = .welcome
    @State private var isAdvancing = true

    @State private var name = ""
    @State private var hostname = ""
    @State private var port = "22"
    @State private var username = ""

    @State private var password = ""
    @State private var authMode: AuthMode = .password

    @State private var selectedKeyIDs: Set<String> = []
    @State private var selectedCertificateIDs: Set<UUID> = []
    @State private var identitiesOnly = false

    @State private var portForwards: [PortForwardConfig] = []

    /// Set by an unresolved ProxyJump import; cleared only by an explicit jump-host choice (D35).
    @State private var jumpHostChoiceMessage: String?
    @State private var jumpHostMode: JumpHostMode = UITestBootstrap.autoOpenJumpHostSetup ? .custom : .direct
    @State private var selectedJumpHostID: UUID?
    @State private var usePersistentTmux = false
    @State private var tmuxWorkingDirectory = ""
    @State private var startupCommand = ""
    @State private var jumpName = ""
    @State private var jumpHostname = ""
    @State private var jumpPort = "22"
    @State private var jumpUsername = ""
    @State private var jumpReuseMainAuthentication = true
    @State private var jumpAuthMode: AuthMode = .password
    @State private var jumpPassword = ""
    @State private var jumpSelectedKeyIDs: Set<String> = []
    @State private var jumpSelectedCertificateIDs: Set<UUID> = []
    @State private var jumpIdentitiesOnly = false

    @State private var configHosts: [ResolvedHostConfig] = []
    @State private var configError: String?
    @State private var didLoadConfigHosts = false

    @State private var activeDocumentImport: OnboardingDocumentImportRequest?
    @State private var showingConfigImport = false
    @State private var errorMessage: String?
    @State private var isKeyboardVisible = false
    @State private var showSSHConfig = false
    @State private var showJumpHost = UITestBootstrap.autoOpenJumpHostSetup
    @State private var showPortForwarding = false
    @State private var sshProbeStatus: OnboardingSSHProbeStatus = .idle
    @State private var sshProbeTask: Task<Void, Never>?
    @FocusState private var focusedField: Field?

    init(
        onComplete: @escaping (OnboardingServerDraft?) -> Void,
        onDemoMode: (() -> Void)? = nil
    ) {
        self.onComplete = onComplete
        self.onDemoMode = onDemoMode
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = OnboardingLayoutMetrics(size: proxy.size)

            ZStack {
                backgroundLayer
                animatedContent
                    .frame(maxWidth: metrics.maxContentWidth, maxHeight: .infinity, alignment: .top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                footer
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(item: $activeDocumentImport) { request in
            switch request {
            case let .key(target):
                DocumentImportSheet(
                    title: "Import Key",
                    contentTypes: [.data, .plainText],
                    onPick: { url in
                        importKeyFile(url, target: target)
                    }
                )
            case let .certificate(target):
                DocumentImportSheet(
                    title: "Import Certificate",
                    contentTypes: [.data, .plainText],
                    onPick: { url in
                        importCertificateFile(url, target: target)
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
            case let .success(urls):
                guard let url = urls.first else { return }
                do {
                    try ConfigStore.saveBookmark(for: url)
                    loadConfigHosts()
                } catch {
                    errorMessage = UserFacingMessage.config(error)
                }
            case let .failure(error):
                errorMessage = UserFacingMessage.config(error)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            withAnimation(.snappy(duration: 0.18)) {
                isKeyboardVisible = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.snappy(duration: 0.18)) {
                isKeyboardVisible = false
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    focusedField = nil
                }
                .accessibilityIdentifier("onboarding.keyboardDone")
            }
        }
        .onChange(of: jumpHostMode) { _, newValue in
            if newValue != .existing {
                selectedJumpHostID = nil
            } else if selectedJumpHostID == nil {
                selectedJumpHostID = availableJumpHosts.first?.id
            }
        }
        .onChange(of: activeDocumentImport) { _, request in
            switch request {
            case let .key(target):
                Log.keyImport.debug("onboarding activeDocumentImport=key target=\(target.debugName, privacy: .public)")
            case let .certificate(target):
                Log.certImport.debug("onboarding activeDocumentImport=certificate target=\(target.debugName, privacy: .public)")
            case nil:
                Log.general.debug("onboarding activeDocumentImport cleared")
            }
        }
    }

    private var backgroundLayer: some View {
        LinearGradient(
            colors: [
                Color(.systemBackground),
                Color(.secondarySystemBackground).opacity(0.38),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }

    private var animatedContent: some View {
        ZStack {
            stepContent
                .id(step)
                .transition(stepTransition)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
    }

    private var stepTransition: AnyTransition {
        let insertEdge: Edge = isAdvancing ? .trailing : .leading
        let removeEdge: Edge = isAdvancing ? .leading : .trailing

        let insertion = AnyTransition.move(edge: insertEdge).combined(with: .opacity)
        let removal = AnyTransition.move(edge: removeEdge).combined(with: .opacity)
        return .asymmetric(insertion: insertion, removal: removal)
    }

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .welcome:
            welcomeStep
        case .server:
            serverStep
        case .finish:
            finishStep
        }
    }

    private var currentProgress: (current: Int, total: Int)? {
        OnboardingFlowPolicy.progress(for: step)
    }

    private var welcomeStep: some View {
        onboardingStepScroll(
            title: "Termex",
            subtitle: "Set up one server now, or jump into demo mode."
        ) {
            VStack(spacing: 18) {
                Image("AppIconOnboarding")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 82, height: 82)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 6)
                    .background {
                        Circle()
                            .fill(TermexDesign.Brand.accent.opacity(0.28))
                            .frame(width: 150, height: 150)
                            .blur(radius: 44)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)

                TermexGlassCard(padding: 0) {
                    VStack(spacing: 0) {
                        IntroFactRow(
                            icon: "terminal.fill",
                            tint: .blue,
                            title: "SSH terminal",
                            text: "Connect to your own servers with password or key auth."
                        )
                        Divider().padding(.leading, 64)
                        IntroFactRow(
                            icon: "key.horizontal.fill",
                            tint: .green,
                            title: "Local keys",
                            text: "Private keys, certificates, and passwords stay on this device."
                        )
                        Divider().padding(.leading, 64)
                        IntroFactRow(
                            icon: "rectangle.connected.to.line.below",
                            tint: .purple,
                            title: "tmux resume",
                            text: "Keep work alive across disconnects and app relaunches."
                        )
                    }
                }
            }
        }
    }

    private var serverStep: some View {
        onboardingStepScroll(
            title: OnboardingStep.server.title,
            subtitle: "Connection and access in one place."
        ) {
            VStack(spacing: 14) {
                serverConnectionSection
                authenticationSection

                OnboardingDisclosureSection(
                    title: "SSH Config",
                    subtitle: sshConfigSummary,
                    systemImage: "doc.text.magnifyingglass",
                    accessibilityID: "onboarding.section.sshConfig",
                    isExpanded: $showSSHConfig
                ) {
                    sshConfigContent
                }

                OnboardingDisclosureSection(
                    title: "Jump Host",
                    subtitle: jumpHostSummary,
                    systemImage: "point.3.connected.trianglepath.dotted",
                    accessibilityID: "onboarding.section.jumpHost",
                    isExpanded: $showJumpHost
                ) {
                    jumpHostContent
                }

                OnboardingDisclosureSection(
                    title: "Port Forwarding",
                    subtitle: portForwards.isEmpty ? "No tunnels" : "\(portForwards.count) tunnel(s)",
                    systemImage: "arrow.left.and.right",
                    accessibilityID: "onboarding.section.portForwarding",
                    isExpanded: $showPortForwarding
                ) {
                    portForwardingContent
                }
            }
        }
        .onAppear {
            if !didLoadConfigHosts {
                didLoadConfigHosts = true
                loadConfigHosts()
            }
        }
    }

    private var finishStep: some View {
        onboardingStepScroll(
            title: OnboardingStep.finish.title,
            subtitle: "Check the setup, optionally test it, then create the server."
        ) {
            VStack(spacing: 12) {
                reviewSummarySection
                terminalSection
                testConnectionSection
            }
        }
    }

    private var serverConnectionSection: some View {
        OnboardingSection(title: "Server", style: .compact) {
            OnboardingField(
                title: "Name",
                placeholder: "Server Name",
                text: $name,
                accessibilityID: "onboarding.connection.name",
                focusedField: $focusedField,
                focusValue: .name,
                submitLabel: .next
            ) {
                focusedField = .host
            }

            OnboardingField(
                title: "Host",
                placeholder: "server.example.com",
                text: $hostname,
                accessibilityID: "onboarding.connection.host",
                focusedField: $focusedField,
                focusValue: .host,
                submitLabel: .next
            ) {
                focusedField = .username
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)

            HStack(spacing: 12) {
                OnboardingField(
                    title: "Port",
                    placeholder: "22",
                    text: $port,
                    accessibilityID: "onboarding.connection.port"
                )
                .keyboardType(.numberPad)
                .frame(width: 90)

                OnboardingField(
                    title: "Username",
                    placeholder: "root",
                    text: $username,
                    accessibilityID: "onboarding.connection.username",
                    focusedField: $focusedField,
                    focusValue: .username
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
        }
    }

    private var authenticationSection: some View {
        OnboardingSection(title: "Access", style: .compact) {
            Picker("Auth Mode", selection: $authMode) {
                Text("Password").tag(AuthMode.password)
                Text("Key").tag(AuthMode.key)
            }
            .pickerStyle(.segmented)

            if authMode == .password {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Password")
                        .font(TermexDesign.Typography.badge)
                        .foregroundStyle(.secondary)
                    SecureField("Enter password", text: $password)
                        .textContentType(.oneTimeCode)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            Color(.systemBackground),
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(Color(.separator), lineWidth: 1)
                        )
                        .accessibilityIdentifier("onboarding.password")
                }
            }

            if authMode == .key {
                Toggle("IdentitiesOnly", isOn: $identitiesOnly)
                destinationKeyContent
                destinationCertificateContent
                selectedKeyCertificateSummary
            }
        }
    }

    @ViewBuilder
    private var destinationKeyContent: some View {
        HStack {
            Text("Keys")
                .font(TermexDesign.Typography.action)
            Spacer()
            Button("Import Key") {
                beginKeyImport(for: .destination)
            }
            .font(TermexDesign.Typography.action)
            .accessibilityIdentifier("onboarding.importKey.destination")
        }

        if keys.isEmpty {
            Text("No keys imported yet.")
                .font(TermexDesign.Typography.caption)
                .foregroundStyle(.secondary)
        } else {
            ForEach(keys) { key in
                SelectionRow(
                    title: key.displayName,
                    subtitle: key.keyType,
                    selected: selectedKeyIDs.contains(key.keychainID)
                ) {
                    toggleKeySelection(key.keychainID)
                }
            }
        }
    }

    @ViewBuilder
    private var destinationCertificateContent: some View {
        HStack {
            Text("Certificates")
                .font(TermexDesign.Typography.action)
            Spacer()
            Button("Import Certificate") {
                beginCertificateImport(for: .destination)
            }
            .font(TermexDesign.Typography.action)
            .accessibilityIdentifier("onboarding.importCertificate.destination")
        }

        if certificates.isEmpty {
            Text("No certificates imported yet.")
                .font(TermexDesign.Typography.caption)
                .foregroundStyle(.secondary)
        } else {
            ForEach(certificates) { certificate in
                SelectionRow(
                    title: certificate.displayName,
                    subtitle: certificate.certType,
                    selected: selectedCertificateIDs.contains(certificate.id)
                ) {
                    toggleCertificateSelection(certificate.id)
                }
            }
        }
    }

    @ViewBuilder
    private var selectedKeyCertificateSummary: some View {
        if !selectedKeyIDs.isEmpty {
            ForEach(selectedKeys) { key in
                VStack(alignment: .leading, spacing: 4) {
                    Text(key.displayName)
                        .font(TermexDesign.Typography.badge)
                    let attached = attachedCertificateNames(for: key)
                    Text(attached.isEmpty ? "No certificates attached." : attached.joined(separator: ", "))
                        .font(TermexDesign.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var sshConfigContent: some View {
        if !configHosts.isEmpty {
            ForEach(configHosts) { host in
                Button {
                    applyConfigHost(host)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "server.rack")
                            .foregroundStyle(.secondary)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(host.hostAlias)
                                .font(TermexDesign.Typography.action)
                                .foregroundStyle(.primary)
                            Text("\(host.user ?? "?")@\(host.hostName):\(host.port ?? 22)")
                                .font(TermexDesign.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        } else if let configError {
            OnboardingInlineNotice(text: configError, kind: .info)
        } else {
            Text("Import or refresh your SSH config to fill this form.")
                .font(TermexDesign.Typography.caption)
                .foregroundStyle(.secondary)
        }

        HStack(spacing: 10) {
            Button {
                loadConfigHosts()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)

            Button {
                showingConfigImport = true
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
    }

    @ViewBuilder
    private var jumpHostContent: some View {
        ForEach(jumpHostModeOptions) { mode in
            JumpHostModeCard(
                mode: mode,
                isSelected: jumpHostMode == mode,
                subtitle: mode.subtitle
            ) {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                    jumpHostMode = mode
                }
                // Direct and Create are explicit choices; Existing waits for the picker below.
                if mode != .existing { jumpHostChoiceMessage = nil }
            }
        }

        if let jumpHostChoiceMessage {
            OnboardingInlineNotice(text: jumpHostChoiceMessage, kind: .warning)
        }

        switch jumpHostMode {
        case .direct:
            Text("Termex connects straight to the target host.")
                .font(TermexDesign.Typography.caption)
                .foregroundStyle(.secondary)

        case .existing:
            if availableJumpHosts.isEmpty {
                OnboardingInlineNotice(text: "No existing servers found. Choose Create.", kind: .warning)
            } else {
                Picker("Use Existing Server", selection: Binding(
                    get: { selectedJumpHostID },
                    set: { selectedJumpHostID = $0; jumpHostChoiceMessage = nil }
                )) {
                    ForEach(availableJumpHosts) { host in
                        Text(host.displayName).tag(host.id as UUID?)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("onboarding.jump.existing")

                if let existingJumpHostValidationMessage {
                    OnboardingInlineNotice(text: existingJumpHostValidationMessage, kind: .warning)
                }
            }

        case .custom:
            customJumpHostDetailsSection
            customJumpHostAuthenticationSection
        }
    }

    private var customJumpHostDetailsSection: some View {
        OnboardingSection(title: "Jump Host Details") {
            OnboardingField(
                title: "Jump Host Name",
                placeholder: "Bastion",
                text: $jumpName,
                accessibilityID: "onboarding.jump.name",
                focusedField: $focusedField,
                focusValue: .jumpName,
                submitLabel: .next
            ) {
                focusedField = .jumpHost
            }

            OnboardingField(
                title: "Jump Host",
                placeholder: "bastion.example.com",
                text: $jumpHostname,
                accessibilityID: "onboarding.jump.host",
                focusedField: $focusedField,
                focusValue: .jumpHost,
                submitLabel: .next
            ) {
                focusedField = .jumpPort
            }

            HStack(spacing: 12) {
                OnboardingField(
                    title: "Port",
                    placeholder: "22",
                    text: $jumpPort,
                    accessibilityID: "onboarding.jump.port",
                    focusedField: $focusedField,
                    focusValue: .jumpPort,
                    submitLabel: .next
                ) {
                    focusedField = .jumpUsername
                }
                .keyboardType(.numberPad)
                .frame(width: 90)

                OnboardingField(
                    title: "Username",
                    placeholder: "ubuntu",
                    text: $jumpUsername,
                    accessibilityID: "onboarding.jump.username",
                    focusedField: $focusedField,
                    focusValue: .jumpUsername,
                    submitLabel: .done
                ) {
                    focusedField = nil
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
        }
    }

    private var customJumpHostAuthenticationSection: some View {
        OnboardingSection(title: "Jump Host Authentication") {
            Toggle("Use same auth + identities as destination", isOn: $jumpReuseMainAuthentication)

            if jumpReuseMainAuthentication {
                Text(jumpReuseSummary)
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
            } else {
                Picker("Jump Auth Mode", selection: $jumpAuthMode) {
                    Text("Password").tag(AuthMode.password)
                    Text("Key").tag(AuthMode.key)
                }
                .pickerStyle(.segmented)

                if jumpAuthMode == .password {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Jump Password")
                            .font(TermexDesign.Typography.badge)
                            .foregroundStyle(.secondary)
                        SecureField("Enter jump-host password", text: $jumpPassword)
                            .textContentType(.oneTimeCode)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                Color(.systemBackground),
                                in: RoundedRectangle(cornerRadius: 12)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color(.separator), lineWidth: 1)
                            )
                    }
                }

                if jumpAuthMode == .key {
                    Toggle("Jump IdentitiesOnly", isOn: $jumpIdentitiesOnly)

                    HStack {
                        Button {
                            beginKeyImport(for: .jumpHost)
                        } label: {
                            Text("Import Key")
                        }
                        .font(TermexDesign.Typography.action)
                        .accessibilityIdentifier("onboarding.importKey.jumpHost")

                        Spacer()

                        Button {
                            beginCertificateImport(for: .jumpHost)
                        } label: {
                            Text("Import Certificate")
                        }
                        .font(TermexDesign.Typography.action)
                        .accessibilityIdentifier("onboarding.importCertificate.jumpHost")
                    }

                    if keys.isEmpty {
                        Text("No keys imported yet.")
                            .font(TermexDesign.Typography.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(keys) { key in
                            SelectionRow(
                                title: key.displayName,
                                subtitle: key.keyType,
                                selected: jumpSelectedKeyIDs.contains(key.keychainID)
                            ) {
                                toggleJumpKeySelection(key.keychainID)
                            }
                        }
                    }

                    if certificates.isEmpty {
                        Text("No certificates imported yet.")
                            .font(TermexDesign.Typography.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(certificates) { certificate in
                            SelectionRow(
                                title: certificate.displayName,
                                subtitle: certificate.certType,
                                selected: jumpSelectedCertificateIDs.contains(certificate.id)
                            ) {
                                toggleJumpCertificateSelection(certificate.id)
                            }
                        }
                    }

                    if !jumpSelectedKeyIDs.isEmpty {
                        ForEach(jumpSelectedKeys) { key in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(key.displayName)
                                    .font(TermexDesign.Typography.badge)
                                let attached = attachedCertificateNames(for: key)
                                if attached.isEmpty {
                                    Text("No certificates attached to this key.")
                                        .font(TermexDesign.Typography.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text(attached.joined(separator: ", "))
                                        .font(TermexDesign.Typography.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var portForwardingContent: some View {
        if portForwards.isEmpty {
            Text("No port forwards configured.")
                .font(TermexDesign.Typography.caption)
                .foregroundStyle(.secondary)
        } else {
            ForEach($portForwards) { $forward in
                VStack(alignment: .leading, spacing: 8) {
                    PortForwardRow(forward: $forward)
                    HStack {
                        Spacer()
                        Button(role: .destructive) {
                            deletePortForward(id: forward.id)
                        } label: {
                            Text("Remove")
                        }
                        .font(TermexDesign.Typography.badge)
                    }
                }
                .padding(12)
                .background(
                    Color(.systemBackground),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color(.separator), lineWidth: 1)
                )
            }
        }

        Button("Add Port Forward") {
            portForwards.append(PortForwardConfig())
        }
        .font(TermexDesign.Typography.action)
        .accessibilityIdentifier("onboarding.forward.add")
    }

    private var reviewSummarySection: some View {
        OnboardingSection(title: "Review", style: .compact) {
            SummaryRow(label: "Name", value: name.trimmingCharacters(in: .whitespacesAndNewlines).ifEmpty("No name"))
            SummaryRow(label: "Host", value: "\(hostname.trimmingCharacters(in: .whitespacesAndNewlines)):\(port.trimmingCharacters(in: .whitespacesAndNewlines))")
            SummaryRow(label: "Username", value: username.trimmingCharacters(in: .whitespacesAndNewlines))
            SummaryRow(label: "Auth", value: authMode.rawValue.capitalized)
            SummaryRow(label: "Jump Host", value: jumpHostSummary)

            ReviewMetricStrip(
                metrics: [
                    ReviewMetric(label: "Keys", value: "\(selectedKeyIDs.count)"),
                    ReviewMetric(label: "Certs", value: "\(selectedCertificateIDs.count)"),
                    ReviewMetric(label: "Tunnels", value: "\(portForwards.count)"),
                ]
            )
        }
    }

    private var terminalSection: some View {
        OnboardingSection(title: "Terminal", style: .compact) {
            ReviewToggleRow(title: "Persistent tmux", isOn: $usePersistentTmux)
                .accessibilityIdentifier("onboarding.tmux.enabled")

            if usePersistentTmux {
                OnboardingField(
                    title: "Directory",
                    placeholder: "~/",
                    text: $tmuxWorkingDirectory,
                    accessibilityID: "onboarding.tmux.directory"
                )
            }

            OnboardingField(
                title: "Startup Command",
                placeholder: "Optional",
                text: $startupCommand,
                accessibilityID: "onboarding.startupCommand"
            )
        }
    }

    private var testConnectionSection: some View {
        OnboardingSection(title: "Test", style: .compact) {
            switch sshProbeStatus {
            case .idle:
                Text("Optional. You can create the server without testing.")
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
            case .testing:
                OnboardingInlineNotice(text: "Testing SSH connection", kind: .info)
            case let .success(message):
                OnboardingInlineNotice(text: message, kind: .success)
            case let .failure(message):
                OnboardingInlineNotice(text: message, kind: .error)
            }

            Button {
                testSSHConnection()
            } label: {
                HStack(spacing: 8) {
                    if sshProbeStatus.isTesting {
                        ProgressView()
                            .scaleEffect(0.8)
                    }
                    Text(sshProbeStatus.isTesting ? "Testing" : "Test Connection")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(TermexSecondaryButtonStyle())
            .disabled(sshProbeStatus.isTesting)
            .accessibilityIdentifier("onboarding.testConnection")
        }
    }

    private func onboardingStepScroll<Content: View>(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                OnboardingStepHeader(title: title, subtitle: subtitle, progress: currentProgress)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 150)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
    }

    private var footer: some View {
        TermexPinnedCTA {
            if let errorMessage {
                Text(errorMessage)
                    .font(TermexDesign.Typography.badge)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            }

            Button {
                if step == .finish {
                    submitServer()
                } else {
                    advance()
                }
            } label: {
                Text(footerPrimaryButtonTitle)
            }
            .buttonStyle(TermexPrimaryButtonStyle())
            .accessibilityIdentifier(primaryButtonAccessibilityIdentifier)

            if !isKeyboardVisible {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    if step == .welcome {
                        if let onDemoMode {
                            Button(isDemoModeEnabled ? "Demo Enabled" : "Try Demo") {
                                onDemoMode()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                            .tint(isDemoModeEnabled ? .green : TermexDesign.Brand.accent)
                            .accessibilityIdentifier("onboarding.demoMode")
                        }
                    } else {
                        Button("Back") {
                            retreat()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                    }

                    Button("Add Later") {
                        onComplete(nil)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.regular)
                    .accessibilityIdentifier("onboarding.addLater")

                    if !dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private func setStep(_ newStep: OnboardingStep, forward: Bool, focus: Field? = nil) {
        isAdvancing = forward
        if focus == nil {
            focusedField = nil
        }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.88, blendDuration: 0.15)) {
            step = newStep
        }
        if let focus {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                focusedField = focus
            }
        }
    }

    private func advance() {
        errorMessage = nil

        switch step {
        case .welcome:
            setStep(.server, forward: true, focus: .name)
        case .server:
            guard validateConnection(), validateAuthentication(), validateJumpHost(), validatePortForwards() else { return }
            setStep(.finish, forward: true)
        case .finish:
            submitServer()
        }
    }

    private func retreat() {
        errorMessage = nil
        switch step {
        case .welcome:
            break
        case .server:
            setStep(.welcome, forward: false)
        case .finish:
            setStep(.server, forward: false)
        }
    }

    private func validateConnection() -> Bool {
        let trimmedHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPort = port.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedHost.isEmpty, !trimmedUser.isEmpty else {
            errorMessage = "Host and username are required."
            return false
        }
        guard let portValue = Int(trimmedPort), (1 ... 65535).contains(portValue) else {
            errorMessage = "Port must be a number between 1 and 65535."
            return false
        }
        return true
    }

    private func validateAuthentication() -> Bool {
        if let message = OnboardingAuthenticationValidation.message(
            authMode: authMode,
            password: password,
            selectedKeyIDs: Array(selectedKeyIDs)
        ) {
            errorMessage = message
            return false
        }
        return true
    }

    private func validateJumpHost() -> Bool {
        if let jumpHostChoiceMessage {
            errorMessage = jumpHostChoiceMessage
            return false
        }
        switch jumpHostMode {
        case .direct:
            return true
        case .existing:
            guard !availableJumpHosts.isEmpty else {
                errorMessage = "No existing servers available for jump host."
                return false
            }
            if selectedJumpHostID == nil {
                selectedJumpHostID = availableJumpHosts.first?.id
            }
            guard selectedJumpHostID != nil else {
                errorMessage = "Select a jump host server."
                return false
            }
            if let existingJumpHostValidationMessage {
                errorMessage = existingJumpHostValidationMessage
                return false
            }
            return true
        case .custom:
            return validateCustomJumpHost()
        }
    }

    private func validateCustomJumpHost() -> Bool {
        let host = jumpHostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = jumpUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        let portString = jumpPort.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !host.isEmpty, !user.isEmpty else {
            errorMessage = "Jump host and username are required."
            return false
        }
        guard let portValue = Int(portString), (1 ... 65535).contains(portValue) else {
            errorMessage = "Jump-host port must be from 1 to 65535."
            return false
        }

        let effectiveAuthMode = jumpReuseMainAuthentication ? authMode : jumpAuthMode
        let effectivePassword = jumpReuseMainAuthentication ? password : jumpPassword
        let effectiveKeyIDs = jumpReuseMainAuthentication ? Array(selectedKeyIDs) : Array(jumpSelectedKeyIDs)
        if let message = OnboardingAuthenticationValidation.message(
            authMode: effectiveAuthMode,
            password: effectivePassword,
            selectedKeyIDs: effectiveKeyIDs
        ) {
            errorMessage = message.replacingOccurrences(of: " auth", with: " jump-host auth")
            return false
        }

        _ = portValue
        return true
    }

    private func validatePortForwards() -> Bool {
        for forward in portForwards {
            guard (1 ... 65535).contains(forward.bindPort) else {
                errorMessage = "Each bind port must be between 1 and 65535."
                return false
            }

            if forward.type != .dynamic {
                let trimmedTarget = forward.targetAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedTarget.isEmpty else {
                    errorMessage = "Each local/remote forward needs a target address."
                    return false
                }
                guard (1 ... 65535).contains(forward.targetPort) else {
                    errorMessage = "Each target port must be between 1 and 65535."
                    return false
                }
            }
        }
        return true
    }

    private func submitServer() {
        guard validateConnection(), validateAuthentication(), validateJumpHost(), validatePortForwards() else {
            return
        }
        guard let draft = buildServerDraft() else {
            return
        }

        errorMessage = nil
        onComplete(draft)
    }

    private func testSSHConnection() {
        errorMessage = nil
        guard validateConnection(), validateAuthentication(), validateJumpHost() else { return }
        guard let draft = buildServerDraft() else { return }

        if OnboardingSSHProbe.usesFastUITestProbeFailure {
            sshProbeStatus = .failure("Connection test failed. UI test simulated failure.")
            return
        }

        sshProbeTask?.cancel()
        sshProbeStatus = .testing
        sshProbeTask = Task { @MainActor in
            do {
                try await OnboardingSSHProbe.run(draft: draft, modelContext: modelContext)
                sshProbeStatus = .success("Connected to \(draft.username)@\(draft.hostname):\(draft.port).")
            } catch is CancellationError {
                sshProbeStatus = .idle
            } catch {
                sshProbeStatus = .failure("Connection test failed. \(UserFacingMessage.ssh(error))")
            }
        }
    }

    private var isDemoModeEnabled: Bool {
        subscriptionManager.isDemoMode
    }

    private func buildServerDraft() -> OnboardingServerDraft? {
        guard let draft = serverDraftBuilder.makeDraft() else {
            errorMessage = "Host and username are required."
            return nil
        }
        return draft
    }

    private var serverDraftBuilder: ServerProfileDraftBuilder {
        let jumpHost: ServerProfileDraftBuilder.JumpHost
        switch jumpHostMode {
        case .direct:
            jumpHost = .direct
        case .existing:
            jumpHost = .existing(selectedJumpHostID)
        case .custom:
            let useMainAuth = jumpReuseMainAuthentication
            jumpHost = .custom(ServerProfileDraftBuilder.JumpHostFields(
                name: jumpName,
                hostname: jumpHostname,
                port: jumpPort,
                username: jumpUsername,
                password: useMainAuth ? password : jumpPassword,
                authMode: useMainAuth ? authMode : jumpAuthMode,
                selectedKeyIDs: useMainAuth ? Array(selectedKeyIDs) : Array(jumpSelectedKeyIDs),
                selectedCertificateIDs: useMainAuth ? Array(selectedCertificateIDs) : Array(jumpSelectedCertificateIDs),
                identitiesOnly: useMainAuth ? identitiesOnly : jumpIdentitiesOnly
            ))
        }

        return ServerProfileDraftBuilder(
            name: name,
            hostname: hostname,
            port: port,
            username: username,
            password: password,
            authMode: authMode,
            selectedKeyIDs: Array(selectedKeyIDs),
            selectedCertificateIDs: Array(selectedCertificateIDs),
            identitiesOnly: identitiesOnly,
            portForwards: portForwards,
            jumpHost: jumpHost,
            usePersistentTmux: usePersistentTmux,
            tmuxWorkingDirectory: tmuxWorkingDirectory,
            startupCommand: startupCommand
        )
    }

    private func loadConfigHosts() {
        Task {
            do {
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

        let jumpResolution = SSHConfigImportSupport.jumpHostResolution(
            from: host.proxyJump,
            availableServers: availableJumpHosts
        )
        switch jumpResolution {
        case .resolved(let jumpID):
            jumpHostMode = .existing
            selectedJumpHostID = jumpID
            jumpHostChoiceMessage = nil
        case .unresolved:
            // Never keep the previous jump host for a config that names another one. Direct, not
            // an empty existing selection: validateJumpHost would fill that with the first server.
            jumpHostMode = .direct
            selectedJumpHostID = nil
            errorMessage = jumpResolution.unresolvedMessage
            jumpHostChoiceMessage = jumpResolution.unresolvedMessage
        case .noProxyJump:
            jumpHostChoiceMessage = nil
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

    private func toggleJumpKeySelection(_ id: String) {
        if jumpSelectedKeyIDs.contains(id) {
            jumpSelectedKeyIDs.remove(id)
        } else {
            jumpSelectedKeyIDs.insert(id)
        }
    }

    private func toggleJumpCertificateSelection(_ id: UUID) {
        if jumpSelectedCertificateIDs.contains(id) {
            jumpSelectedCertificateIDs.remove(id)
        } else {
            jumpSelectedCertificateIDs.insert(id)
        }
    }

    private func deletePortForward(id: UUID) {
        portForwards.removeAll { $0.id == id }
    }

    private func beginKeyImport(for target: IdentityImportTarget) {
        errorMessage = nil
        Log.keyImport.debug("onboarding beginKeyImport target=\(target.debugName, privacy: .public)")

        if let fixture = UITestBootstrap.keyFixture {
            importKey(
                name: fixture.name,
                text: fixture.text,
                target: target
            )
            return
        }

        activeDocumentImport = .key(target)
    }

    private func beginCertificateImport(for target: IdentityImportTarget) {
        errorMessage = nil
        Log.certImport.debug("onboarding beginCertificateImport target=\(target.debugName, privacy: .public)")

        if let fixture = UITestBootstrap.certificateFixture {
            importCertificate(
                name: fixture.name,
                text: fixture.text,
                target: target
            )
            return
        }

        activeDocumentImport = .certificate(target)
    }

    private func importKeyFile(_ url: URL, target: IdentityImportTarget) {
        Log.keyImport.debug("onboarding importKeyFile target=\(target.debugName, privacy: .public)")
        do {
            try importKey(
                name: url.deletingPathExtension().lastPathComponent,
                text: readUTF8TextFile(from: url, logger: Log.keyImport),
                target: target
            )
        } catch {
            errorMessage = UserFacingMessage.keyImport(error)
        }
    }

    private func importCertificateFile(_ url: URL, target: IdentityImportTarget) {
        Log.certImport.debug("onboarding importCertificateFile target=\(target.debugName, privacy: .public)")
        do {
            try importCertificate(
                name: url.deletingPathExtension().lastPathComponent,
                text: readUTF8TextFile(from: url, logger: Log.certImport),
                target: target
            )
        } catch {
            errorMessage = UserFacingMessage.certificateImport(error)
        }
    }

    private func importKey(name: String, text: String, target: IdentityImportTarget) {
        do {
            let imported = try KeyImportService.importKey(
                name: name,
                keyText: text,
                modelContext: modelContext
            )
            switch target {
            case .destination:
                selectedKeyIDs.insert(imported.keychainID)
            case .jumpHost:
                jumpSelectedKeyIDs.insert(imported.keychainID)
            }
            errorMessage = nil
        } catch {
            errorMessage = UserFacingMessage.keyImport(error)
        }
    }

    private func importCertificate(name: String, text: String, target: IdentityImportTarget) {
        do {
            let imported = try CertificateImportService.importCertificate(
                name: name,
                certText: text,
                modelContext: modelContext
            )
            switch target {
            case .destination:
                selectedCertificateIDs.insert(imported.id)
            case .jumpHost:
                jumpSelectedCertificateIDs.insert(imported.id)
            }
            errorMessage = nil
        } catch {
            errorMessage = UserFacingMessage.certificateImport(error)
        }
    }

    private func readUTF8TextFile(from url: URL, logger: Logger) throws -> String {
        logger.debug(" inline onboarding import file selected: \(url.lastPathComponent, privacy: .public)")
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "Termex.FileImport", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Imported file must be UTF-8 text.",
            ])
        }
        return text
    }

    private var selectedKeys: [KeyRecord] {
        keys.filter { selectedKeyIDs.contains($0.keychainID) }
    }

    private var jumpSelectedKeys: [KeyRecord] {
        keys.filter { jumpSelectedKeyIDs.contains($0.keychainID) }
    }

    private func attachedCertificateNames(for key: KeyRecord) -> [String] {
        let lookup = Dictionary(certificates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return key.certificateIDs.compactMap { lookup[$0]?.displayName }
    }

    private var availableJumpHosts: [ServerProfile] {
        allServers
    }

    private var existingJumpHostValidationMessage: String? {
        guard jumpHostMode == .existing, selectedJumpHostID != nil else { return nil }
        if ServerGraphValidator.createsCycle(serverID: nil, selectedJumpHostID: selectedJumpHostID, in: allServers) {
            return "This jump host creates a connection loop."
        }
        return nil
    }

    private var jumpHostModeOptions: [JumpHostMode] {
        if availableJumpHosts.isEmpty {
            return [.direct, .custom]
        }
        return [.direct, .existing, .custom]
    }

    private var jumpReuseSummary: String {
        "Jump host will use \(authMode.rawValue.capitalized) auth with \(selectedKeyIDs.count) keys and \(selectedCertificateIDs.count) certificates selected on this server."
    }

    private var jumpHostSummary: String {
        switch jumpHostMode {
        case .direct:
            return "Direct connection"
        case .existing:
            if let id = selectedJumpHostID,
               let server = availableJumpHosts.first(where: { $0.id == id })
            {
                return "Existing: \(server.displayName)"
            }
            return "Existing server"
        case .custom:
            let host = jumpHostname.trimmingCharacters(in: .whitespacesAndNewlines)
            if host.isEmpty {
                return "Custom jump host"
            }
            return jumpReuseMainAuthentication ? "Custom: \(host) (same auth)" : "Custom: \(host)"
        }
    }

    private var jumpAuthSummary: String {
        if jumpReuseMainAuthentication {
            return "Same as destination (\(authMode.rawValue.capitalized))"
        }
        return jumpAuthMode.rawValue.capitalized
    }

    private var sshConfigSummary: String {
        if !configHosts.isEmpty {
            return "\(configHosts.count) host(s) found"
        }
        if configError != nil {
            return "Needs attention"
        }
        return "Import or refresh"
    }

    private var footerPrimaryButtonTitle: String {
        switch step {
        case .welcome:
            return "Set up server"
        case .server:
            return "Continue"
        case .finish:
            return "Create Server & Continue"
        }
    }

    private var primaryButtonAccessibilityIdentifier: String {
        switch step {
        case .welcome:
            return "onboarding.startSetup"
        case .server:
            return "onboarding.connection.continue"
        case .finish:
            return "onboarding.createServer"
        }
    }
}

enum OnboardingFlowPolicy {
    static let baseSteps: [OnboardingStep] = [.welcome, .server, .finish]

    static func next(after step: OnboardingStep) -> OnboardingStep? {
        guard let index = baseSteps.firstIndex(of: step), index < baseSteps.index(before: baseSteps.endIndex) else {
            return nil
        }
        return baseSteps[baseSteps.index(after: index)]
    }

    static func previous(before step: OnboardingStep) -> OnboardingStep? {
        guard let index = baseSteps.firstIndex(of: step), index > baseSteps.startIndex else {
            return nil
        }
        return baseSteps[baseSteps.index(before: index)]
    }

    static func progress(for step: OnboardingStep) -> (current: Int, total: Int)? {
        guard let index = baseSteps.firstIndex(of: step) else { return nil }
        return (current: index + 1, total: baseSteps.count)
    }
}

enum OnboardingStep: Hashable, CaseIterable {
    case welcome
    case server
    case finish

    var title: String {
        switch self {
        case .welcome: return "Welcome to Termex"
        case .server: return "Server"
        case .finish: return "Finish"
        }
    }
}

private enum JumpHostMode: String, CaseIterable, Identifiable {
    case direct
    case existing
    case custom

    var id: String {
        rawValue
    }

    var label: String {
        switch self {
        case .direct: return "Direct"
        case .existing: return "Existing"
        case .custom: return "Create"
        }
    }

    var subtitle: String {
        switch self {
        case .direct:
            return "Connect straight to this server"
        case .existing:
            return "Route through an existing server profile"
        case .custom:
            return "Add a new jump host during onboarding"
        }
    }
}

private enum Field: Hashable {
    case name
    case host
    case username
    case jumpName
    case jumpHost
    case jumpPort
    case jumpUsername
}

private struct OnboardingLayoutMetrics {
    let horizontalPadding: CGFloat
    let topPadding: CGFloat
    let bottomPadding: CGFloat
    let stackSpacing: CGFloat
    let maxContentWidth: CGFloat

    init(size: CGSize) {
        let isWide = size.width >= 700
        horizontalPadding = isWide ? 40 : 20
        topPadding = isWide ? 36 : 20
        bottomPadding = isWide ? 24 : 16
        stackSpacing = isWide ? 22 : 16
        maxContentWidth = isWide ? 860 : .infinity
    }
}

private enum OnboardingSectionStyle {
    case regular
    case compact

    var spacing: CGFloat {
        switch self {
        case .regular:
            return 12
        case .compact:
            return 10
        }
    }

    var padding: CGFloat {
        switch self {
        case .regular:
            return 16
        case .compact:
            return 14
        }
    }

    var titleFont: Font {
        switch self {
        case .regular:
            return TermexDesign.Typography.rowTitle
        case .compact:
            return TermexDesign.Typography.action
        }
    }
}

private struct OnboardingField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    let accessibilityID: String?
    let focusedField: FocusState<Field?>.Binding?
    let focusValue: Field?
    let submitLabel: SubmitLabel
    let onSubmit: (() -> Void)?

    init(
        title: String,
        placeholder: String,
        text: Binding<String>,
        accessibilityID: String? = nil,
        focusedField: FocusState<Field?>.Binding? = nil,
        focusValue: Field? = nil,
        submitLabel: SubmitLabel = .done,
        onSubmit: (() -> Void)? = nil
    ) {
        self.title = title
        self.placeholder = placeholder
        _text = text
        self.accessibilityID = accessibilityID
        self.focusedField = focusedField
        self.focusValue = focusValue
        self.submitLabel = submitLabel
        self.onSubmit = onSubmit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(TermexDesign.Typography.badge)
                .foregroundStyle(.secondary)

            field
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture().onEnded {
                guard let focusedField, let focusValue else { return }
                focusedField.wrappedValue = focusValue
            }
        )
    }

    @ViewBuilder
    private var field: some View {
        if let focusedField, let focusValue {
            TextField(placeholder, text: $text)
                .textContentType(.none)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: TermexDesign.Radius.field))
                .overlay(
                    RoundedRectangle(cornerRadius: TermexDesign.Radius.field)
                        .stroke(Color(.separator), lineWidth: 1)
                )
                .accessibilityIdentifier(accessibilityID ?? placeholder)
                .focused(focusedField, equals: focusValue)
                .submitLabel(submitLabel)
                .onSubmit {
                    onSubmit?()
                }
                .simultaneousGesture(
                    TapGesture().onEnded {
                        focusedField.wrappedValue = focusValue
                    }
                )
        } else {
            TextField(placeholder, text: $text)
                .textContentType(.none)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: TermexDesign.Radius.field))
                .overlay(
                    RoundedRectangle(cornerRadius: TermexDesign.Radius.field)
                        .stroke(Color(.separator), lineWidth: 1)
                )
                .accessibilityIdentifier(accessibilityID ?? placeholder)
                .submitLabel(submitLabel)
                .onSubmit {
                    onSubmit?()
                }
        }
    }
}

private struct OnboardingSection<Content: View>: View {
    let title: String
    let style: OnboardingSectionStyle
    @ViewBuilder let content: () -> Content

    @State private var isVisible = false

    init(
        title: String,
        style: OnboardingSectionStyle = .regular,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.style = style
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: style.spacing) {
            Text(title)
                .font(style.titleFont)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(style.padding)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous)
                .stroke(Color(.separator).opacity(0.22), lineWidth: 1)
        )
        .opacity(isVisible ? 1 : 0.001)
        .offset(y: isVisible ? 0 : 10)
        .onAppear {
            withAnimation(.easeOut(duration: 0.28)) {
                isVisible = true
            }
        }
    }
}

private struct OnboardingStepHeader: View {
    let title: String
    let subtitle: String?
    let progress: (current: Int, total: Int)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let progress {
                HStack(spacing: 6) {
                    ForEach(1 ... progress.total, id: \.self) { index in
                        Capsule()
                            .fill(index <= progress.current ? Color.primary : Color.secondary.opacity(0.24))
                            .frame(height: 4)
                    }
                }
                .padding(.bottom, 4)
            }

            Text(title)
                .font(TermexDesign.Typography.display)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let subtitle {
                Text(subtitle)
                    .font(TermexDesign.Typography.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 4)
    }
}

private struct OnboardingDisclosureSection<Content: View>: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let accessibilityID: String?
    @Binding var isExpanded: Bool
    let content: () -> Content

    init(
        title: String,
        subtitle: String,
        systemImage: String,
        accessibilityID: String? = nil,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.accessibilityID = accessibilityID
        _isExpanded = isExpanded
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(TermexDesign.Typography.chromeTitle)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(TermexDesign.Typography.chromeMeta)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.down")
                    .font(TermexDesign.Typography.badge)
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
            }
            .contentShape(Rectangle())
            .onTapGesture {
                toggleExpansion()
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(accessibilityID ?? title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                toggleExpansion()
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    content()
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous)
                .stroke(Color(.separator).opacity(0.22), lineWidth: 1)
        )
    }

    private func toggleExpansion() {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            isExpanded.toggle()
        }
    }
}

private struct OnboardingInlineNotice: View {
    enum Kind {
        case error
        case success
        case info
        case warning
    }

    let text: String
    let kind: Kind

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: iconName)
                .font(TermexDesign.Typography.action)
            Text(text)
                .font(TermexDesign.Typography.helper)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(foregroundColor)
        .padding(12)
        .background(
            foregroundColor.opacity(0.1),
            in: RoundedRectangle(cornerRadius: TermexDesign.Radius.control, style: .continuous)
        )
    }

    private var iconName: String {
        switch kind {
        case .error:
            return "exclamationmark.triangle.fill"
        case .success:
            return "checkmark"
        case .info:
            return "info"
        case .warning:
            return "exclamationmark.triangle.fill"
        }
    }

    private var foregroundColor: Color {
        switch kind {
        case .error:
            return .red
        case .success:
            return .green
        case .info:
            return .blue
        case .warning:
            return .orange
        }
    }
}

private struct IntroFactRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let icon: String
    let tint: Color
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: TermexDesign.Icon.feature, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: TermexDesign.Control.minTapSize, height: TermexDesign.Control.minTapSize)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: TermexDesign.Radius.control, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(TermexDesign.Typography.rowTitle)
                Text(text)
                    .font(TermexDesign.Typography.rowSubtitle)
                    .foregroundStyle(colorScheme == .light ? Color.primary.opacity(0.78) : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
    }
}

private struct SelectionRow: View {
    let title: String
    let subtitle: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(TermexDesign.Typography.rowTitle)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(TermexDesign.Typography.helper)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(selected ? Color.primary : .secondary)
            }
        }
        .buttonStyle(.plain)
    }
}

private struct SummaryRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
        }
        .font(TermexDesign.Typography.helper)
    }
}

private struct ReviewMetric: Identifiable {
    let label: String
    let value: String

    var id: String {
        label
    }
}

private struct ReviewMetricStrip: View {
    let metrics: [ReviewMetric]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(metrics) { metric in
                ReviewMetricPill(metric: metric)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ReviewMetricPill: View {
    let metric: ReviewMetric

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(metric.value)
                .font(TermexDesign.Typography.helper.weight(.semibold))
                .foregroundStyle(.primary)
            Text(metric.label)
                .font(TermexDesign.Typography.chromeMeta.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            Color(.systemBackground),
            in: RoundedRectangle(cornerRadius: TermexDesign.Radius.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: TermexDesign.Radius.control, style: .continuous)
                .stroke(Color(.separator), lineWidth: 1)
        )
    }
}

private struct ReviewToggleRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(TermexDesign.Typography.helper.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
        }
    }
}

private struct FeatureRow: View {
    let icon: String
    let title: String
    let description: String

    var body: some View {
        TermexGlassCard(padding: TermexDesign.Spacing.m) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: TermexDesign.Icon.chrome, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: TermexDesign.Control.compactPillMinHeight, height: TermexDesign.Control.compactPillMinHeight)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(TermexDesign.Typography.chromeTitle)
                        .foregroundStyle(.primary)
                    Text(description)
                        .font(TermexDesign.Typography.chromeMeta)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

private struct JumpHostModeCard: View {
    let mode: JumpHostMode
    let isSelected: Bool
    let subtitle: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: TermexDesign.Icon.chrome, weight: .semibold))
                    .foregroundStyle(isSelected ? selectedForeground : .secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.label)
                        .font(TermexDesign.Typography.chromeTitle)
                        .foregroundStyle(isSelected ? selectedForeground : .primary)
                    Text(subtitle)
                        .font(TermexDesign.Typography.chromeMeta)
                        .foregroundStyle(isSelected ? selectedForeground.opacity(0.84) : .secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: TermexDesign.Radius.control, style: .continuous)
                    .fill(isSelected ? selectedBackground : Color(.systemBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: TermexDesign.Radius.control, style: .continuous)
                    .stroke(isSelected ? selectedBorder : Color(.separator), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.26, dampingFraction: 0.84), value: isSelected)
        .accessibilityIdentifier("onboarding.jump.mode.\(mode.rawValue)")
    }

    private var selectedBackground: Color {
        colorScheme == .dark ? Color.white : Color.black
    }

    private var selectedForeground: Color {
        colorScheme == .dark ? Color.black : Color.white
    }

    private var selectedBorder: Color {
        colorScheme == .dark ? Color.white : Color.black
    }
}

enum OnboardingSSHProbeStatus: Equatable {
    case idle
    case testing
    case success(String)
    case failure(String)

    var isTesting: Bool {
        if case .testing = self {
            return true
        }
        return false
    }
}

private enum OnboardingSSHProbe {
    static var usesFastUITestProbeFailure: Bool {
        ProcessInfo.processInfo.environment["TERMEX_UI_TEST_FAST_SSH_PROBE_FAILURE"] == "1"
            || ProcessInfo.processInfo.arguments.contains("-TERMEX_UI_TEST_FAST_SSH_PROBE_FAILURE")
    }

    @MainActor
    static func run(
        draft: OnboardingServerDraft,
        modelContext: ModelContext,
        transport: SSHTransportAdapter = .live
    ) async throws {
        try Task.checkCancellation()
        let fastUITestProbe = usesFastUITestProbeFailure
        if fastUITestProbe {
            throw URLError(.cannotConnectToHost)
        }
        let securityKeyProvider = SecurityKeySignProviderFactory.makeProvider()
        let keyResolver = KeyMaterialResolver(securityKeyProvider: securityKeyProvider) { prompt in
            await MainActor.run {
                KeyUnlockCache.shared.passphrase(for: prompt.keychainID)
            }
        }

        let snapshot = ServerSnapshot(
            id: UUID(),
            name: draft.name,
            hostname: draft.hostname,
            port: draft.port,
            username: draft.username,
            passwordKeychainID: nil,
            authMode: draft.authMode,
            preferredKeyIDs: draft.preferredKeyIDs,
            preferredCertificateIDs: draft.preferredCertificateIDs,
            identitiesOnly: draft.identitiesOnly,
            portForwards: [],
            jumpHostID: draft.jumpHostID,
            usePersistentTmux: false
        )

        let config = try resolveConfig(for: snapshot)
        let authOutcome = try await resolveAuthentication(
            server: snapshot,
            config: config,
            context: modelContext,
            keyResolver: keyResolver,
            passwordOverride: draft.password
        )
        var proxyHops = try await resolveProxyHops(
            from: config,
            server: snapshot,
            context: modelContext,
            keyResolver: keyResolver
        ).hops

        if let customJumpHost = draft.customJumpHost {
            let jumpAuth = try await authentication(
                mode: customJumpHost.authMode,
                password: customJumpHost.password,
                preferredKeyIDs: customJumpHost.preferredKeyIDs,
                preferredCertificateIDs: customJumpHost.preferredCertificateIDs,
                identitiesOnly: customJumpHost.identitiesOnly,
                modelContext: modelContext,
                keyResolver: keyResolver
            )
            proxyHops.append(
                SSHProxyHop(
                    host: SSHHost(
                        hostname: customJumpHost.hostname,
                        port: customJumpHost.port,
                        username: customJumpHost.username
                    ),
                    authentication: jumpAuth
                )
            )
        }

        let host = SSHHost(
            hostname: config?.hostName ?? draft.hostname,
            port: config?.port ?? draft.port,
            username: config?.user ?? draft.username
        )
        let timeouts = SSHConnectionTimeouts(
            transportConnect: fastUITestProbe ? 1 : 5,
            interactiveHandshake: fastUITestProbe ? 2 : 20,
            shellChannelOpen: fastUITestProbe ? 2 : 10
        )
        let session = try await transport.openShell(
            host,
            authOutcome.auth,
            proxyHops,
            false,
            nil,
            timeouts,
            nil,
            80,
            24,
            nil
        )
        await session.close()
        await transport.disconnect(session)
    }

    @MainActor
    private static func authentication(
        mode: AuthMode,
        password: String,
        preferredKeyIDs: [String],
        preferredCertificateIDs: [UUID],
        identitiesOnly: Bool,
        modelContext: ModelContext,
        keyResolver: KeyMaterialResolver
    ) async throws -> SSHAuthentication {
        let keys = (try? modelContext.fetch(FetchDescriptor<KeyRecord>(sortBy: [SortDescriptor(\.name)]))) ?? []
        let certificates =
            (try? modelContext.fetch(FetchDescriptor<CertificateRecord>(sortBy: [SortDescriptor(\.name)]))) ?? []
        let certificateLookup = Dictionary(certificates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let keyResult = await keyResolver.loadKeyMaterials(
            records: keys,
            certificateLookup: certificateLookup,
            identitiesOnly: identitiesOnly,
            preferredKeyIDs: preferredKeyIDs,
            preferredCertificateIDs: preferredCertificateIDs
        )
        let materials = keyResult.materials
        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)

        switch mode {
        case .password:
            guard !trimmedPassword.isEmpty else { throw AuthResolutionError.missingPassword }
            return .password(password)
        case .key:
            guard !materials.isEmpty else { throw AuthResolutionError.missingKeys }
            return .keys(materials)
        case .auto:
            if !materials.isEmpty, !trimmedPassword.isEmpty {
                return .keysThenPassword(keys: materials, password: password)
            }
            if !materials.isEmpty {
                return .keys(materials)
            }
            guard !trimmedPassword.isEmpty else { throw AuthResolutionError.missingPassword }
            return .password(password)
        }
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String {
        isEmpty ? fallback : self
    }
}

#Preview {
    OnboardingView(onComplete: { _ in })
        .environment(SubscriptionManager.shared)
        .modelContainer(
            for: [
                ServerProfile.self,
                KeyRecord.self,
                CertificateRecord.self,
                KnownHostRecord.self,
                Workplace.self,
                Snippet.self,
            ],
            inMemory: true
        )
}
