import ConfigKit
import SSHCore
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import os
@preconcurrency import NIOSSH

struct OnboardingJumpHostDraft {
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

struct OnboardingServerDraft {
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
    var customJumpHost: OnboardingJumpHostDraft?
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
        case .key(let target):
            return "key-\(target.debugName)"
        case .certificate(let target):
            return "certificate-\(target.debugName)"
        }
    }
}

/// Guided onboarding + first server setup shown on first app launch.
struct OnboardingView: View {
    let onComplete: (OnboardingServerDraft?) -> Void
    let onDemoMode: (() -> Void)?

    @Environment(\.modelContext) private var modelContext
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

    @State private var jumpHostMode: JumpHostMode = .direct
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
            case .key(let target):
                DocumentImportSheet(
                    title: "Import Key",
                    contentTypes: [.data, .plainText],
                    onPick: { url in
                        importKeyFile(url, target: target)
                    }
                )
            case .certificate(let target):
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
        .onChange(of: jumpHostMode) { _, newValue in
            if newValue != .existing {
                selectedJumpHostID = nil
            } else if selectedJumpHostID == nil {
                selectedJumpHostID = availableJumpHosts.first?.id
            }
        }
        .onChange(of: activeDocumentImport) { _, request in
            switch request {
            case .key(let target):
                Log.keyImport.debug("onboarding activeDocumentImport=key target=\(target.debugName, privacy: .public)")
            case .certificate(let target):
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
        case .connection:
            connectionStep
        case .authentication:
            authenticationStep
        case .jumpHost:
            jumpHostStep
        case .forwarding:
            forwardingStep
        case .review:
            reviewStep
        }
    }

    private var welcomeStep: some View {
        ScrollView {
            VStack(spacing: 24) {
                Image("AppIconOnboarding")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 88, height: 88)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 6)

                Text("Welcome to Termex")
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .multilineTextAlignment(.center)

                VStack(spacing: 14) {
                    FeatureRow(
                        icon: "server.rack",
                        title: "Connection, auth, and keys",
                        description: "Guided pages for the essentials"
                    )
                    FeatureRow(
                        icon: "key.horizontal.fill",
                        title: "Import keys and certificates inline",
                        description: "No dead-end picker. Add and select identities here"
                    )
                    FeatureRow(
                        icon: "point.3.connected.trianglepath.dotted",
                        title: "Configure jump host and tunnels",
                        description: "Direct, existing, or create a new jump host now"
                    )
                }
                .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity, minHeight: 520, alignment: .center)
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
    }

    private var connectionStep: some View {
        onboardingStepScroll(title: OnboardingStep.connection.title) {
            VStack(spacing: 16) {
                OnboardingSection(title: "Server Connection") {
                    OnboardingField(
                        title: "Name",
                        placeholder: "Server Name",
                        text: $name,
                        accessibilityID: "onboarding.connection.name",
                        focusedField: $focusedField,
                        focusValue: .name
                    )

                    OnboardingField(
                        title: "Host",
                        placeholder: "server.example.com",
                        text: $hostname,
                        accessibilityID: "onboarding.connection.host",
                        focusedField: $focusedField,
                        focusValue: .host
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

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

                OnboardingSection(title: "SSH Config") {
                    if !configHosts.isEmpty {
                        ForEach(configHosts) { host in
                            Button {
                                applyConfigHost(host)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(host.hostAlias)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("\(host.user ?? "?")@\(host.hostName):\(host.port ?? 22)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    } else if let configError {
                        Text(configError)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Button("Refresh Config Hosts") {
                        loadConfigHosts()
                    }
                    .font(.subheadline.weight(.semibold))

                    Button("Import SSH Config") {
                        showingConfigImport = true
                    }
                    .font(.subheadline.weight(.semibold))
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

    private var authenticationStep: some View {
        onboardingStepScroll(title: OnboardingStep.authentication.title) {
            VStack(spacing: 16) {
                OnboardingSection(title: "Authentication Mode") {
                    Picker("Auth Mode", selection: $authMode) {
                        Text("Password").tag(AuthMode.password)
                        Text("Key").tag(AuthMode.key)
                    }
                    .pickerStyle(.segmented)

                    if authMode == .password {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Password")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            SecureField("Enter password", text: $password)
                                .textContentType(.none)
                                .textInputAutocapitalization(.never)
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

                    if authMode == .key {
                        Toggle("IdentitiesOnly", isOn: $identitiesOnly)
                    }
                }

                if authMode == .key {
                    OnboardingSection(title: "Keys") {
                        HStack {
                            Text("Import and select keys")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                beginKeyImport(for: .destination)
                            } label: {
                                Text("Import Key")
                            }
                            .font(.subheadline.weight(.semibold))
                            .accessibilityIdentifier("onboarding.importKey.destination")
                        }

                        if keys.isEmpty {
                            Text("No keys imported yet.")
                                .font(.footnote)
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

                    OnboardingSection(title: "Certificates") {
                        HStack {
                            Text("Import and select certificates")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                beginCertificateImport(for: .destination)
                            } label: {
                                Text("Import Certificate")
                            }
                            .font(.subheadline.weight(.semibold))
                            .accessibilityIdentifier("onboarding.importCertificate.destination")
                        }

                        if certificates.isEmpty {
                            Text("No certificates imported yet.")
                                .font(.footnote)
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

                    if !selectedKeyIDs.isEmpty {
                        OnboardingSection(title: "Key Certificate Mapping") {
                            ForEach(selectedKeys) { key in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(key.displayName)
                                        .font(.subheadline.weight(.semibold))
                                    let attached = attachedCertificateNames(for: key)
                                    if attached.isEmpty {
                                        Text("No certificates attached to this key.")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text(attached.joined(separator: ", "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
        }
    }

    private var jumpHostStep: some View {
        onboardingStepScroll(title: OnboardingStep.jumpHost.title) {
            VStack(spacing: 16) {
                OnboardingSection(title: "Connection Path") {
                    ForEach(jumpHostModeOptions) { mode in
                        JumpHostModeCard(
                            mode: mode,
                            isSelected: jumpHostMode == mode,
                            subtitle: mode.subtitle
                        ) {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                                jumpHostMode = mode
                            }
                        }
                    }

                    switch jumpHostMode {
                    case .direct:
                        Text("Termex connects straight to the target host.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                    case .existing:
                        if availableJumpHosts.isEmpty {
                            Text("No existing servers found. Choose Create Jump Host.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("Use Existing Server", selection: $selectedJumpHostID) {
                                ForEach(availableJumpHosts) { host in
                                    Text(host.displayName).tag(host.id as UUID?)
                                }
                            }
                            .pickerStyle(.menu)

                            if let existingJumpHostValidationMessage {
                                Label(existingJumpHostValidationMessage, systemImage: "exclamationmark.triangle.fill")
                                    .font(.footnote)
                                    .foregroundStyle(.orange)
                            }
                        }

                    case .custom:
                        Text("Create a new jump host profile now.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if jumpHostMode == .custom {
                    customJumpHostDetailsSection
                    customJumpHostAuthenticationSection
                }
            }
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
                    .font(.footnote)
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
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        SecureField("Enter jump-host password", text: $jumpPassword)
                            .textContentType(.none)
                            .textInputAutocapitalization(.never)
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
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("onboarding.importKey.jumpHost")

                        Spacer()

                        Button {
                            beginCertificateImport(for: .jumpHost)
                        } label: {
                            Text("Import Certificate")
                        }
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("onboarding.importCertificate.jumpHost")
                    }

                    if keys.isEmpty {
                        Text("No keys imported yet.")
                            .font(.footnote)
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
                            .font(.footnote)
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
                                    .font(.caption.weight(.semibold))
                                let attached = attachedCertificateNames(for: key)
                                if attached.isEmpty {
                                    Text("No certificates attached to this key.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text(attached.joined(separator: ", "))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var forwardingStep: some View {
        onboardingStepScroll(title: OnboardingStep.forwarding.title) {
            VStack(spacing: 16) {
                OnboardingSection(title: "Port Forwarding") {
                    Text("Optional.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    if portForwards.isEmpty {
                        Text("No port forwards configured.")
                            .font(.footnote)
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
                                    .font(.caption.weight(.semibold))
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

                    Button {
                        portForwards.append(PortForwardConfig())
                    } label: {
                        Text("Add Port Forward")
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
        }
    }

    private var reviewStep: some View {
        onboardingStepScroll(title: OnboardingStep.review.title) {
            VStack(spacing: 12) {
                OnboardingSection(title: "Connection", style: .compact) {
                    SummaryRow(label: "Name", value: name.trimmingCharacters(in: .whitespacesAndNewlines).ifEmpty("—"))
                    SummaryRow(label: "Host", value: hostname.trimmingCharacters(in: .whitespacesAndNewlines))
                    SummaryRow(label: "Port", value: port.trimmingCharacters(in: .whitespacesAndNewlines))
                    SummaryRow(label: "Username", value: username.trimmingCharacters(in: .whitespacesAndNewlines))
                }

                OnboardingSection(title: "Access", style: .compact) {
                    SummaryRow(label: "Auth Mode", value: authMode.rawValue.capitalized)

                    ReviewMetricStrip(
                        metrics: [
                            ReviewMetric(label: "Keys", value: "\(selectedKeyIDs.count)"),
                            ReviewMetric(label: "Certs", value: "\(selectedCertificateIDs.count)"),
                            ReviewMetric(label: "Forwards", value: "\(portForwards.count)"),
                        ]
                    )

                    SummaryRow(label: "Jump Host", value: jumpHostSummary)

                    SummaryRow(
                        label: "Startup Command",
                        value: startupCommand.trimmingCharacters(in: .whitespacesAndNewlines).ifEmpty("—")
                    )
                    if jumpHostMode == .custom {
                        SummaryRow(label: "Jump Auth", value: jumpAuthSummary)
                    }
                }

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
        }
    }

    private func onboardingStepScroll<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                OnboardingStepHeader(title: title)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 6)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
    }

    private var footer: some View {
        TermexPinnedCTA {
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            }

            Button {
                if step == .review {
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
                HStack(spacing: 12) {
                    if step == .welcome {
                        if let onDemoMode {
                            Button(isDemoModeEnabled ? "Demo Mode Enabled" : "Enable Demo Mode") {
                                onDemoMode()
                            }
                            .buttonStyle(TermexSecondaryButtonStyle(isEmphasized: isDemoModeEnabled))
                        }
                    } else {
                        Button("Back") {
                            retreat()
                        }
                        .buttonStyle(TermexSecondaryButtonStyle())
                    }

                    Button("Add Later") {
                        onComplete(nil)
                    }
                    .buttonStyle(TermexSecondaryButtonStyle())
                    .accessibilityIdentifier("onboarding.addLater")
                }
            }
        }
    }

    private func setStep(_ newStep: OnboardingStep, forward: Bool, focus: Field? = nil) {
        isAdvancing = forward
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
            setStep(.connection, forward: true, focus: .name)
        case .connection:
            guard validateConnection() else { return }
            setStep(.authentication, forward: true)
        case .authentication:
            guard validateAuthentication() else { return }
            setStep(.jumpHost, forward: true)
        case .jumpHost:
            guard validateJumpHost() else { return }
            setStep(.forwarding, forward: true)
        case .forwarding:
            guard validatePortForwards() else { return }
            setStep(.review, forward: true)
        case .review:
            submitServer()
        }
    }

    private func retreat() {
        errorMessage = nil
        switch step {
        case .welcome:
            break
        case .connection:
            setStep(.welcome, forward: false)
        case .authentication:
            setStep(.connection, forward: false)
        case .jumpHost:
            setStep(.authentication, forward: false)
        case .forwarding:
            setStep(.jumpHost, forward: false)
        case .review:
            setStep(.forwarding, forward: false)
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
        guard let portValue = Int(trimmedPort), (1...65_535).contains(portValue) else {
            errorMessage = "Port must be a number between 1 and 65535."
            return false
        }
        return true
    }

    private func validateAuthentication() -> Bool {
        if authMode == .password, password.isEmpty {
            errorMessage = "Password is required for Password auth mode."
            return false
        }
        return true
    }

    private func validateJumpHost() -> Bool {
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
        guard let portValue = Int(portString), (1...65_535).contains(portValue) else {
            errorMessage = "Jump-host port must be 1...65535."
            return false
        }

        let effectiveAuthMode = jumpReuseMainAuthentication ? authMode : jumpAuthMode
        let effectivePassword = jumpReuseMainAuthentication ? password : jumpPassword
        if effectiveAuthMode == .password, effectivePassword.isEmpty {
            errorMessage = "Jump-host password is required for Password auth mode."
            return false
        }

        _ = portValue
        return true
    }

    private func validatePortForwards() -> Bool {
        for forward in portForwards {
            guard (1...65_535).contains(forward.bindPort) else {
                errorMessage = "Each bind port must be between 1 and 65535."
                return false
            }

            if forward.type != .dynamic {
                let trimmedTarget = forward.targetAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedTarget.isEmpty else {
                    errorMessage = "Each local/remote forward needs a target address."
                    return false
                }
                guard (1...65_535).contains(forward.targetPort) else {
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

    private var isDemoModeEnabled: Bool {
        SubscriptionManager.isDemoModeEnabled()
    }

    private func buildServerDraft() -> OnboardingServerDraft? {
        let trimmedHost = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, !trimmedUser.isEmpty else {
            errorMessage = "Host and username are required."
            return nil
        }

        let portValue = Int(port.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 22

        var customJump: OnboardingJumpHostDraft?
        if jumpHostMode == .custom {
            let jumpPortValue = Int(jumpPort.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 22
            let useMainAuth = jumpReuseMainAuthentication
            let resolvedAuthMode = useMainAuth ? authMode : jumpAuthMode
            let resolvedPassword = useMainAuth ? password : jumpPassword
            let resolvedKeyIDs = useMainAuth ? Array(selectedKeyIDs) : Array(jumpSelectedKeyIDs)
            let resolvedCertificateIDs = useMainAuth
                ? Array(selectedCertificateIDs)
                : Array(jumpSelectedCertificateIDs)
            let resolvedIdentitiesOnly = useMainAuth ? identitiesOnly : jumpIdentitiesOnly

            customJump = OnboardingJumpHostDraft(
                name: jumpName.trimmingCharacters(in: .whitespacesAndNewlines),
                hostname: jumpHostname.trimmingCharacters(in: .whitespacesAndNewlines),
                port: jumpPortValue,
                username: jumpUsername.trimmingCharacters(in: .whitespacesAndNewlines),
                password: resolvedPassword,
                authMode: resolvedAuthMode,
                preferredKeyIDs: resolvedKeyIDs,
                preferredCertificateIDs: resolvedCertificateIDs,
                identitiesOnly: resolvedIdentitiesOnly
            )
        }

        return OnboardingServerDraft(
            name: trimmedName,
            hostname: trimmedHost,
            port: portValue,
            username: trimmedUser,
            password: password,
            authMode: authMode,
            preferredKeyIDs: Array(selectedKeyIDs),
            preferredCertificateIDs: Array(selectedCertificateIDs),
            identitiesOnly: identitiesOnly,
            portForwards: portForwards,
            jumpHostID: jumpHostMode == .existing ? selectedJumpHostID : nil,
            usePersistentTmux: usePersistentTmux,
            tmuxWorkingDirectory: tmuxWorkingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : tmuxWorkingDirectory.trimmingCharacters(in: .whitespacesAndNewlines),
            startupCommand: startupCommand,
            customJumpHost: customJump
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

        if let jumpID = SSHConfigImportSupport.resolveJumpHostID(
            from: host.proxyJump,
            availableServers: availableJumpHosts
        ) {
            jumpHostMode = .existing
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
            importKey(
                name: url.deletingPathExtension().lastPathComponent,
                text: try readUTF8TextFile(from: url, logger: Log.keyImport),
                target: target
            )
        } catch {
            errorMessage = UserFacingMessage.keyImport(error)
        }
    }

    private func importCertificateFile(_ url: URL, target: IdentityImportTarget) {
        Log.certImport.debug("onboarding importCertificateFile target=\(target.debugName, privacy: .public)")
        do {
            importCertificate(
                name: url.deletingPathExtension().lastPathComponent,
                text: try readUTF8TextFile(from: url, logger: Log.certImport),
                target: target
            )
        } catch {
            errorMessage = "Couldn't import the certificate. \(error.localizedDescription)"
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
            errorMessage = "Couldn't import the certificate. \(error.localizedDescription)"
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
                NSLocalizedDescriptionKey: "Imported file must be UTF-8 text."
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
        let lookup = Dictionary(uniqueKeysWithValues: certificates.map { ($0.id, $0) })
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

    private var footerPrimaryButtonTitle: String {
        return step == .review ? "Create Server & Continue" : (step == .welcome ? "Start Setup" : "Continue")
    }

    private var primaryButtonAccessibilityIdentifier: String {
        switch step {
        case .welcome:
            return "onboarding.startSetup"
        case .connection:
            return "onboarding.connection.continue"
        case .review:
            return "onboarding.createServer"
        default:
            return "onboarding.continue"
        }
    }
}

private enum OnboardingStep: Hashable, CaseIterable {
    case welcome
    case connection
    case authentication
    case jumpHost
    case forwarding
    case review

    var title: String {
        switch self {
        case .welcome: return "Welcome to Termex"
        case .connection: return "Connection"
        case .authentication: return "Authentication"
        case .jumpHost: return "Jump Host"
        case .forwarding: return "Port Forwarding"
        case .review: return "Review"
        }
    }
}

private enum JumpHostMode: String, CaseIterable, Identifiable {
    case direct
    case existing
    case custom

    var id: String { rawValue }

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
            return .headline
        case .compact:
            return .subheadline.weight(.semibold)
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
                .font(.caption.weight(.semibold))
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
                .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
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
                .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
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
        TermexGlassCard(padding: style.padding) {
            VStack(alignment: .leading, spacing: style.spacing) {
                Text(title)
                    .font(style.titleFont)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.system(.title, design: .rounded).weight(.bold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 4)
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
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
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
        .font(.footnote)
    }
}

private struct ReviewMetric: Identifiable {
    let label: String
    let value: String

    var id: String { label }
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
                .font(.system(.footnote, design: .rounded).weight(.semibold))
                .foregroundStyle(.primary)
            Text(metric.label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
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

private struct ReviewToggleRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.footnote.weight(.semibold))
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
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(description)
                        .font(.caption)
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
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isSelected ? selectedForeground : .secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.label)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isSelected ? selectedForeground : .primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(isSelected ? selectedForeground.opacity(0.84) : .secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? selectedBackground : Color(.systemBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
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

private extension String {
    func ifEmpty(_ fallback: String) -> String {
        isEmpty ? fallback : self
    }
}

#Preview {
    OnboardingView(onComplete: { _ in })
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
