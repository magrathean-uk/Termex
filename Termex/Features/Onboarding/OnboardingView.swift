import ConfigKit
import SSHCore
import SwiftData
import SwiftUI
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
    @State private var statusMessage: String?
    @State private var isTestingConnection = false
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

            VStack(spacing: metrics.stackSpacing) {
                header
                animatedContent

                if let statusMessage {
                    HStack(spacing: 8) {
                        if isTestingConnection {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(statusMessage)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .transition(.opacity)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.opacity)
                }

                footer
            }
            .frame(maxWidth: metrics.maxContentWidth, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, metrics.horizontalPadding)
            .padding(.top, metrics.topPadding)
            .padding(.bottom, metrics.bottomPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(backgroundLayer)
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
        .overlay(KnownHostsPromptPresenter(coordinator: .shared))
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

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(progressLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Text(step.progressTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                ForEach(OnboardingStep.allCases, id: \.self) { candidate in
                    Capsule()
                        .fill(candidate.progressIndex <= step.progressIndex ? Color.primary : Color.primary.opacity(0.12))
                        .frame(maxWidth: .infinity)
                        .frame(height: 6)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(step.title)
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .contentTransition(.opacity)
                Text(step.subtitle)
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.2), lineWidth: 1)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.22), value: step)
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
        case .identities:
            identitiesStep
        case .jumpHost:
            jumpHostStep
        case .forwarding:
            forwardingStep
        case .review:
            reviewStep
        }
    }

    private var welcomeStep: some View {
        VStack(spacing: 20) {
            Image("AppIconOnboarding")
                .resizable()
                .scaledToFit()
                .frame(width: 88, height: 88)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 6)

            VStack(spacing: 10) {
                FeatureRow(
                    icon: "server.rack",
                    title: "Set up your first server",
                    description: "Guided pages for connection, auth, and identities"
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
            .padding(16)
            .background(
                Color(.secondarySystemBackground),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color(.separator), lineWidth: 1)
            )
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var connectionStep: some View {
        ScrollView {
            VStack(spacing: 16) {
                OnboardingSection(title: "Server Connection") {
                    OnboardingField(
                        title: "Name",
                        placeholder: "Server Name",
                        text: $name,
                        accessibilityID: "onboarding.connection.name"
                    )
                    .focused($focusedField, equals: .name)

                    OnboardingField(
                        title: "Host",
                        placeholder: "server.example.com",
                        text: $hostname,
                        accessibilityID: "onboarding.connection.host"
                    )
                    .focused($focusedField, equals: .host)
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
                            accessibilityID: "onboarding.connection.username"
                        )
                        .focused($focusedField, equals: .username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    }
                }

                OnboardingSection(title: "SSH Config") {
                    if configHosts.isEmpty {
                        Text(configError ?? "No ssh_config hosts found.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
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
            .padding(.bottom, 6)
        }
        .scrollIndicators(.hidden)
        .onAppear {
            if !didLoadConfigHosts {
                didLoadConfigHosts = true
                loadConfigHosts()
            }
        }
    }

    private var authenticationStep: some View {
        ScrollView {
            VStack(spacing: 16) {
                OnboardingSection(title: "Authentication Mode") {
                    Picker("Auth Mode", selection: $authMode) {
                        Text("Password").tag(AuthMode.password)
                        Text("Key").tag(AuthMode.key)
                        Text("Auto").tag(AuthMode.auto)
                    }
                    .pickerStyle(.segmented)

                    if authMode != .key {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Password\(authMode == .password ? "" : " (Optional)")")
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

                    if authMode != .password {
                        Toggle("IdentitiesOnly", isOn: $identitiesOnly)
                        Text("When enabled, only selected keys are offered.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Switch to Key or Auto to add keys and certificates here.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if authMode != .password {
                    OnboardingSection(title: "Keys") {
                        HStack {
                            Text("Import and select keys")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                beginKeyImport(for: .destination)
                            } label: {
                                Label("Import Key", systemImage: "plus")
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
                                Label("Import Certificate", systemImage: "plus")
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
            .padding(.bottom, 6)
        }
        .scrollIndicators(.hidden)
    }

    private var identitiesStep: some View {
        ScrollView {
            VStack(spacing: 16) {
                OnboardingSection(title: "Keys") {
                    HStack {
                        Text("Import and select keys")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            beginKeyImport(for: .destination)
                        } label: {
                            Label("Import Key", systemImage: "plus")
                        }
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("onboarding.importKey.destination.legacy")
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
                            Label("Import Certificate", systemImage: "plus")
                        }
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("onboarding.importCertificate.destination.legacy")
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
            .padding(.bottom, 6)
        }
        .scrollIndicators(.hidden)
    }

    private var jumpHostStep: some View {
        ScrollView {
            VStack(spacing: 16) {
                OnboardingSection(title: "Connection Path") {
                    Text("Pick how this server should be reached.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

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
            .padding(.bottom, 6)
        }
        .scrollIndicators(.hidden)
    }

    private var customJumpHostDetailsSection: some View {
        OnboardingSection(title: "Jump Host Details") {
            OnboardingField(
                title: "Jump Host Name",
                placeholder: "Bastion",
                text: $jumpName
            )

            OnboardingField(
                title: "Jump Host",
                placeholder: "bastion.example.com",
                text: $jumpHostname
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            HStack(spacing: 12) {
                OnboardingField(
                    title: "Port",
                    placeholder: "22",
                    text: $jumpPort
                )
                .keyboardType(.numberPad)
                .frame(width: 90)

                OnboardingField(
                    title: "Username",
                    placeholder: "ubuntu",
                    text: $jumpUsername
                )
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
                    Text("Auto").tag(AuthMode.auto)
                }
                .pickerStyle(.segmented)

                if jumpAuthMode != .key {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Jump Password\(jumpAuthMode == .password ? "" : " (Optional)")")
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

                if jumpAuthMode != .password {
                    Toggle("Jump IdentitiesOnly", isOn: $jumpIdentitiesOnly)
                    Text("When enabled, only selected jump-host keys are offered.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Button {
                            beginKeyImport(for: .jumpHost)
                        } label: {
                            Label("Import Key", systemImage: "plus")
                        }
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("onboarding.importKey.jumpHost")

                        Spacer()

                        Button {
                            beginCertificateImport(for: .jumpHost)
                        } label: {
                            Label("Import Certificate", systemImage: "plus")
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
                } else {
                    Text("Switch to Key or Auto to assign jump-host keys and certificates.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var forwardingStep: some View {
        ScrollView {
            VStack(spacing: 16) {
                OnboardingSection(title: "Port Forwarding") {
                    Text("Optional. Add forwards now or edit them later from server settings.")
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
                                        Label("Remove", systemImage: "trash")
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
                        Label("Add Port Forward", systemImage: "plus")
                    }
                    .font(.subheadline.weight(.semibold))
                }

                OnboardingSection(title: "Terminal Behavior") {
                    Toggle("Persistent tmux", isOn: $usePersistentTmux)
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("onboarding.tmux.enabled")

                    if usePersistentTmux {
                        Text("Requires tmux to be installed on the server.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        OnboardingField(
                            title: "Directory",
                            placeholder: "~/",
                            text: $tmuxWorkingDirectory,
                            accessibilityID: "onboarding.tmux.directory"
                        )
                    }
                }
            }
            .padding(.bottom, 6)
        }
        .scrollIndicators(.hidden)
    }

    private var reviewStep: some View {
        ScrollView {
            VStack(spacing: 16) {
                OnboardingSection(title: "Server Summary") {
                    SummaryRow(label: "Name", value: name.trimmingCharacters(in: .whitespacesAndNewlines).ifEmpty("—"))
                    SummaryRow(label: "Host", value: hostname.trimmingCharacters(in: .whitespacesAndNewlines))
                    SummaryRow(label: "Port", value: port.trimmingCharacters(in: .whitespacesAndNewlines))
                    SummaryRow(label: "Username", value: username.trimmingCharacters(in: .whitespacesAndNewlines))
                    SummaryRow(label: "Auth Mode", value: authMode.rawValue.capitalized)
                    SummaryRow(label: "Selected Keys", value: "\(selectedKeyIDs.count)")
                    SummaryRow(label: "Selected Certificates", value: "\(selectedCertificateIDs.count)")
                    SummaryRow(label: "Port Forwards", value: "\(portForwards.count)")
                    SummaryRow(label: "Persistent tmux", value: usePersistentTmux ? "Enabled" : "Disabled")
                    if usePersistentTmux {
                        SummaryRow(
                            label: "Directory",
                            value: tmuxWorkingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? "Default (~)"
                                : tmuxWorkingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                    }
                    SummaryRow(label: "Jump Host", value: jumpHostSummary)
                    if jumpHostMode == .custom {
                        SummaryRow(label: "Jump Auth", value: jumpAuthSummary)
                    }
                }

                OnboardingSection(title: "Next") {
                    Text("Termex will create this server profile and finish onboarding.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 6)
        }
        .scrollIndicators(.hidden)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Button {
                if step == .review {
                    submitServerAfterConnectionCheck()
                } else {
                    advance()
                }
            } label: {
                Text(footerPrimaryButtonTitle)
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(OnboardingPrimaryButtonStyle())
            .disabled(isTestingConnection)
            .accessibilityIdentifier(primaryButtonAccessibilityIdentifier)

            HStack(spacing: 12) {
                if step == .welcome {
                    if let onDemoMode {
                        Button(isDemoModeEnabled ? "Demo Mode Enabled" : "Enable Demo Mode") {
                            onDemoMode()
                        }
                        .buttonStyle(OnboardingSecondaryButtonStyle(isEmphasized: isDemoModeEnabled))
                        .disabled(isTestingConnection)
                    }
                } else {
                    Button("Back") {
                        retreat()
                    }
                    .buttonStyle(OnboardingSecondaryButtonStyle())
                    .disabled(isTestingConnection)
                }

                Spacer()

                Button("Add Later") {
                    onComplete(nil)
                }
                .buttonStyle(OnboardingSecondaryButtonStyle())
                .disabled(isTestingConnection)
                .accessibilityIdentifier("onboarding.addLater")
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.2), lineWidth: 1)
        )
    }

    private var progressLabel: String {
        "Step \(step.progressIndex) of \(OnboardingStep.allCases.count)"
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
        case .identities:
            setStep(.jumpHost, forward: true)
        case .jumpHost:
            guard validateJumpHost() else { return }
            setStep(.forwarding, forward: true)
        case .forwarding:
            guard validatePortForwards() else { return }
            setStep(.review, forward: true)
        case .review:
            submitServerAfterConnectionCheck()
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
        case .identities:
            setStep(.authentication, forward: false)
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

    private func submitServerAfterConnectionCheck() {
        guard validateConnection(), validateAuthentication(), validateJumpHost(), validatePortForwards() else {
            return
        }
        guard let draft = buildServerDraft() else {
            return
        }

        errorMessage = nil
        statusMessage = isDemoModeEnabled ? "Demo Mode: using mocked SSH connection." : "Testing SSH connection…"
        isTestingConnection = true

        if isDemoModeEnabled {
            Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                await MainActor.run {
                    isTestingConnection = false
                    statusMessage = nil
                    onComplete(draft)
                }
            }
            return
        }

        Task {
            do {
                try await verifyConnection(for: draft)
                await MainActor.run {
                    isTestingConnection = false
                    statusMessage = nil
                    onComplete(draft)
                }
            } catch {
                await MainActor.run {
                    isTestingConnection = false
                    statusMessage = nil
                    errorMessage = friendlyConnectionErrorMessage(error, for: draft)
                }
            }
        }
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

    private func verifyConnection(for draft: OnboardingServerDraft) async throws {
        Log.sshDebug("onboarding verifyConnection start host=\(draft.hostname):\(draft.port) auth=\(draft.authMode.rawValue)")
        let context = modelContext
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
            portForwards: draft.portForwards,
            jumpHostID: draft.jumpHostID
        )
        let keyResolver = KeyMaterialResolver(requestPassphrase: { _ in nil })
        let config = try resolveConfig(for: snapshot)
        let targetHost = SSHHost(
            hostname: config?.hostName ?? snapshot.hostname,
            port: config?.port ?? snapshot.port,
            username: config?.user ?? snapshot.username
        )
        Log.sshDebug("onboarding verifyConnection resolved target host=\(targetHost.hostname):\(targetHost.port) user=\(targetHost.username)")
        let targetAuth = try await resolveAuthentication(
            server: snapshot,
            config: config,
            context: context,
            keyResolver: keyResolver,
            passwordOverride: draft.password
        )
        Log.sshDebug("onboarding verifyConnection resolved destination auth")
        var proxyHops = try await resolveProxyHops(
            from: config,
            server: snapshot,
            context: context,
            keyResolver: keyResolver
        ).hops
        Log.sshDebug("onboarding verifyConnection resolved config proxy hops count=\(proxyHops.count)")

        if let jumpHostID = draft.jumpHostID {
            let descriptor = FetchDescriptor<ServerProfile>(predicate: #Predicate { $0.id == jumpHostID })
            guard let profile = try? context.fetch(descriptor).first else {
                throw OnboardingConnectionError.jumpHostNotFound
            }
            let jumpSnapshot = ServerSnapshot(server: profile)
            let jumpConfig = try resolveConfig(for: jumpSnapshot)
            let jumpAuth = try await resolveAuthentication(
                server: jumpSnapshot,
                config: jumpConfig,
                context: context,
                keyResolver: keyResolver
            )
            let jumpHost = SSHHost(
                hostname: jumpConfig?.hostName ?? jumpSnapshot.hostname,
                port: jumpConfig?.port ?? jumpSnapshot.port,
                username: jumpConfig?.user ?? jumpSnapshot.username
            )
            proxyHops.insert(
                SSHProxyHop(
                    host: jumpHost,
                    authentication: jumpAuth.auth,
                    forwardAgent: jumpConfig?.forwardAgent ?? false
                ),
                at: 0
            )
            Log.sshDebug("onboarding verifyConnection inserted existing jump host \(jumpHost.hostname):\(jumpHost.port)")
        } else if let custom = draft.customJumpHost {
            let jumpSnapshot = ServerSnapshot(
                id: UUID(),
                name: custom.name,
                hostname: custom.hostname,
                port: custom.port,
                username: custom.username,
                passwordKeychainID: nil,
                authMode: custom.authMode,
                preferredKeyIDs: custom.preferredKeyIDs,
                preferredCertificateIDs: custom.preferredCertificateIDs,
                identitiesOnly: custom.identitiesOnly,
                portForwards: [],
                jumpHostID: nil
            )
            let jumpConfig = try resolveConfig(for: jumpSnapshot)
            let jumpAuth = try await resolveAuthentication(
                server: jumpSnapshot,
                config: jumpConfig,
                context: context,
                keyResolver: keyResolver,
                passwordOverride: custom.password
            )
            let jumpHost = SSHHost(
                hostname: jumpConfig?.hostName ?? jumpSnapshot.hostname,
                port: jumpConfig?.port ?? jumpSnapshot.port,
                username: jumpConfig?.user ?? jumpSnapshot.username
            )
            proxyHops.insert(
                SSHProxyHop(
                    host: jumpHost,
                    authentication: jumpAuth.auth,
                    forwardAgent: jumpConfig?.forwardAgent ?? false
                ),
                at: 0
            )
            Log.sshDebug("onboarding verifyConnection inserted custom jump host \(jumpHost.hostname):\(jumpHost.port)")
        }

        Log.sshDebug("onboarding verifyConnection opening shell")
        let session = try await SSHClient.shared.openShell(
            on: targetHost,
            auth: targetAuth.auth,
            proxyHops: proxyHops,
            timeout: 10
        )
        Log.sshDebug("onboarding verifyConnection openShell succeeded")
        Log.sshDebug("onboarding verifyConnection closing shell session")
        await session.close()
        Log.sshDebug("onboarding verifyConnection shell session closed")
        Log.sshDebug("onboarding verifyConnection disconnecting shared client")
        await SSHClient.shared.disconnect(host: targetHost, proxyHops: proxyHops)
        Log.sshDebug("onboarding verifyConnection disconnect finished")
    }

    private func friendlyConnectionErrorMessage(_ error: Error, for draft: OnboardingServerDraft) -> String {
        if let knownHostsError = error as? KnownHostsError {
            switch knownHostsError {
            case .trustDenied(let hostname, let port):
                return "Connection blocked: host \(hostname):\(port) is not trusted yet. Retry and approve the host key prompt."
            case .keyMismatch(let hostname, let port, _, let received):
                return "Security warning for \(hostname):\(port). Host key changed (\(received)). Check the server identity before continuing."
            case .persistenceFailed:
                return "Couldn't update the trusted-host record. Retry the connection and trust prompt."
            }
        }

        if let onboardingError = error as? OnboardingConnectionError {
            return onboardingError.errorDescription ?? "Connection setup is incomplete."
        }

        let serverName = draft.name.ifEmpty(draft.hostname)
        return UserFacingMessage.ssh(error, context: "Couldn't connect to \(serverName)")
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
        if isTestingConnection {
            return "Testing Connection…"
        }
        return step == .review ? "Create Server & Continue" : (step == .welcome ? "Start Setup" : "Continue")
    }

    private var primaryButtonAccessibilityIdentifier: String {
        switch step {
        case .welcome:
            return "onboarding.startSetup"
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
    case identities
    case jumpHost
    case forwarding
    case review

    var title: String {
        switch self {
        case .welcome: return "Welcome to Termex"
        case .connection: return "Connection"
        case .authentication: return "Authentication"
        case .identities: return "Keys & Certificates"
        case .jumpHost: return "Jump Host"
        case .forwarding: return "Port Forwarding"
        case .review: return "Review"
        }
    }

    var subtitle: String {
        switch self {
        case .welcome:
            return "Let's set up your first server."
        case .connection:
            return "Server details and optional ssh_config import."
        case .authentication:
            return "Choose how this server should authenticate."
        case .identities:
            return "Import and select keys and certificates in place."
        case .jumpHost:
            return "Direct, existing jump host, or create one now."
        case .forwarding:
            return "Configure tunnels if you need them."
        case .review:
            return "Confirm setup before creating the server profile."
        }
    }

    var progressIndex: Int {
        switch self {
        case .welcome:
            return 1
        case .connection:
            return 2
        case .authentication:
            return 3
        case .identities:
            return 4
        case .jumpHost:
            return 5
        case .forwarding:
            return 6
        case .review:
            return 7
        }
    }

    var progressTitle: String {
        switch self {
        case .welcome:
            return "Start"
        case .connection:
            return "Connection"
        case .authentication:
            return "Auth"
        case .identities:
            return "Keys"
        case .jumpHost:
            return "Jump"
        case .forwarding:
            return "Tunnels"
        case .review:
            return "Review"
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
}

private enum OnboardingConnectionError: LocalizedError {
    case jumpHostNotFound

    var errorDescription: String? {
        switch self {
        case .jumpHostNotFound:
            return "Selected jump host could not be loaded. Re-select it and try again."
        }
    }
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

private struct OnboardingField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    let accessibilityID: String?

    init(
        title: String,
        placeholder: String,
        text: Binding<String>,
        accessibilityID: String? = nil
    ) {
        self.title = title
        self.placeholder = placeholder
        _text = text
        self.accessibilityID = accessibilityID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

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
        }
    }
}

private struct OnboardingSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    @State private var isVisible = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            Color(.secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(.separator), lineWidth: 1)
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
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}

private struct FeatureRow: View {
    let icon: String
    let title: String
    let description: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .background(
                    Color(.systemBackground),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color(.separator), lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .foregroundStyle(.primary)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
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

private struct OnboardingPrimaryButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let background = colorScheme == .dark ? Color.white : Color.black
        let foreground = colorScheme == .dark ? Color.black : Color.white

        configuration.label
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .foregroundStyle(foreground)
            .background(
                background,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .opacity(configuration.isPressed ? 0.9 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct OnboardingSecondaryButtonStyle: ButtonStyle {
    let isEmphasized: Bool

    init(isEmphasized: Bool = false) {
        self.isEmphasized = isEmphasized
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isEmphasized ? Color.green : .primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
            )
            .opacity(configuration.isPressed ? 0.78 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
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
