import ConfigKit
import SSHCore
import SwiftData
import SwiftUI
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
    var customJumpHost: OnboardingJumpHostDraft?
}

/// Guided onboarding + first server setup shown on first app launch.
struct OnboardingView: View {
    let onComplete: (OnboardingServerDraft?) -> Void
    let onDemoMode: (() -> Void)?
    private let demoModeKey = "com.magrathean.Termex.demoMode"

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

    @State private var showingKeyImport = false
    @State private var showingCertificateImport = false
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
        .sheet(isPresented: $showingKeyImport) {
            NavigationStack {
                KeyImportView()
            }
        }
        .sheet(isPresented: $showingCertificateImport) {
            NavigationStack {
                CertificateImportView()
            }
        }
        .background(KnownHostsPromptPresenter(coordinator: .shared))
        .onChange(of: jumpHostMode) { _, newValue in
            if newValue != .existing {
                selectedJumpHostID = nil
            } else if selectedJumpHostID == nil {
                selectedJumpHostID = availableJumpHosts.first?.id
            }
        }
    }

    private var backgroundLayer: some View {
        LinearGradient(
            colors: [
                Color(uiColor: .systemBackground),
                Color(uiColor: .secondarySystemBackground).opacity(0.38),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(step.title)
                .font(.system(.title2, design: .rounded).weight(.bold))
                .contentTransition(.opacity)
            Text(step.subtitle)
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.2), value: step)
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
                Color(uiColor: .secondarySystemBackground),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color(uiColor: .separator), lineWidth: 1)
            )
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var connectionStep: some View {
        ScrollView {
            VStack(spacing: 16) {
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
                }

                OnboardingSection(title: "Server Connection") {
                    OnboardingField(
                        title: "Name",
                        placeholder: "Server Name",
                        text: $name
                    )

                    OnboardingField(
                        title: "Host",
                        placeholder: "server.example.com",
                        text: $hostname
                    )
                    .focused($focusedField, equals: .host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                    HStack(spacing: 12) {
                        OnboardingField(
                            title: "Port",
                            placeholder: "22",
                            text: $port
                        )
                        .keyboardType(.numberPad)
                        .frame(width: 90)

                        OnboardingField(
                            title: "Username",
                            placeholder: "root",
                            text: $username
                        )
                        .focused($focusedField, equals: .username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    }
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
                                    Color(uiColor: .systemBackground),
                                    in: RoundedRectangle(cornerRadius: 12)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12)
                                        .stroke(Color(uiColor: .separator), lineWidth: 1)
                                )
                        }
                    }

                    if authMode != .password {
                        Toggle("IdentitiesOnly", isOn: $identitiesOnly)
                        Text("When enabled, only selected keys are offered.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Key and certificate selection is on the next page.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
                            showingKeyImport = true
                        } label: {
                            Label("Import Key", systemImage: "plus")
                        }
                        .font(.subheadline.weight(.semibold))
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
                            showingCertificateImport = true
                        } label: {
                            Label("Import Certificate", systemImage: "plus")
                        }
                        .font(.subheadline.weight(.semibold))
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
                                Color(uiColor: .systemBackground),
                                in: RoundedRectangle(cornerRadius: 12)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color(uiColor: .separator), lineWidth: 1)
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
                            showingKeyImport = true
                        } label: {
                            Label("Import Key", systemImage: "plus")
                        }
                        .font(.subheadline.weight(.semibold))

                        Spacer()

                        Button {
                            showingCertificateImport = true
                        } label: {
                            Label("Import Certificate", systemImage: "plus")
                        }
                        .font(.subheadline.weight(.semibold))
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
                                Color(uiColor: .systemBackground),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Color(uiColor: .separator), lineWidth: 1)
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

            HStack {
                if step == .welcome {
                    if let onDemoMode {
                        Button(isDemoModeEnabled ? "Demo Mode Enabled" : "Enable Demo Mode") {
                            onDemoMode()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isDemoModeEnabled ? .green : .secondary)
                        .disabled(isTestingConnection)
                    }
                } else {
                    Button("Back") {
                        retreat()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .disabled(isTestingConnection)
                }

                Spacer()

                Button("Add Later") {
                    onComplete(nil)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .disabled(isTestingConnection)
            }
            .padding(.horizontal, 4)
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
            setStep(.connection, forward: true, focus: .host)
        case .connection:
            guard validateConnection() else { return }
            setStep(.authentication, forward: true)
        case .authentication:
            guard validateAuthentication() else { return }
            setStep(.identities, forward: true)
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
            setStep(.identities, forward: false)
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
        UserDefaults.standard.bool(forKey: demoModeKey)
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
            customJumpHost: customJump
        )
    }

    private func verifyConnection(for draft: OnboardingServerDraft) async throws {
        let targetHost = SSHHost(
            hostname: draft.hostname,
            port: draft.port,
            username: draft.username
        )
        let targetAuth = try authentication(
            authMode: draft.authMode,
            password: draft.password,
            preferredKeyIDs: draft.preferredKeyIDs,
            preferredCertificateIDs: draft.preferredCertificateIDs,
            identitiesOnly: draft.identitiesOnly,
            label: draft.name.ifEmpty(draft.hostname)
        )
        let proxyHops = try proxyHops(for: draft)

        let session = try await SSHClient.shared.openShell(
            on: targetHost,
            auth: targetAuth,
            proxyHops: proxyHops,
            timeout: 10
        )
        await session.close()
        await SSHClient.shared.disconnect(host: targetHost, proxyHops: proxyHops)
    }

    private func proxyHops(for draft: OnboardingServerDraft) throws -> [SSHProxyHop] {
        if let jumpHostID = draft.jumpHostID {
            guard let profile = availableJumpHosts.first(where: { $0.id == jumpHostID }) else {
                throw OnboardingConnectionError.jumpHostNotFound
            }
            let auth = try authentication(
                authMode: profile.authMode,
                password: loadPassword(keychainID: profile.passwordKeychainID) ?? "",
                preferredKeyIDs: profile.preferredKeyIDs,
                preferredCertificateIDs: profile.preferredCertificateIDs,
                identitiesOnly: profile.identitiesOnly,
                label: profile.displayName
            )
            let host = SSHHost(hostname: profile.hostname, port: profile.port, username: profile.username)
            return [SSHProxyHop(host: host, authentication: auth, forwardAgent: false)]
        }

        if let custom = draft.customJumpHost {
            let auth = try authentication(
                authMode: custom.authMode,
                password: custom.password,
                preferredKeyIDs: custom.preferredKeyIDs,
                preferredCertificateIDs: custom.preferredCertificateIDs,
                identitiesOnly: custom.identitiesOnly,
                label: custom.name.ifEmpty(custom.hostname)
            )
            let host = SSHHost(hostname: custom.hostname, port: custom.port, username: custom.username)
            return [SSHProxyHop(host: host, authentication: auth, forwardAgent: false)]
        }

        return []
    }

    private func authentication(
        authMode: AuthMode,
        password: String,
        preferredKeyIDs: [String],
        preferredCertificateIDs: [UUID],
        identitiesOnly: Bool,
        label: String
    ) throws -> SSHAuthentication {
        let materials = keyMaterials(
            preferredKeyIDs: preferredKeyIDs,
            preferredCertificateIDs: preferredCertificateIDs,
            identitiesOnly: identitiesOnly
        )
        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)

        switch authMode {
        case .password:
            guard !trimmedPassword.isEmpty else {
                throw OnboardingConnectionError.missingPassword(label)
            }
            return .password(trimmedPassword)
        case .key:
            guard !materials.isEmpty else {
                throw OnboardingConnectionError.missingKeys(label)
            }
            return .keys(materials)
        case .auto:
            if !materials.isEmpty, !trimmedPassword.isEmpty {
                return .keysThenPassword(keys: materials, password: trimmedPassword)
            }
            if !materials.isEmpty {
                return .keys(materials)
            }
            if !trimmedPassword.isEmpty {
                return .password(trimmedPassword)
            }
            throw OnboardingConnectionError.missingCredentials(label)
        }
    }

    private func keyMaterials(
        preferredKeyIDs: [String],
        preferredCertificateIDs: [UUID],
        identitiesOnly: Bool
    ) -> [SSHKeyMaterial] {
        let certLookup = Dictionary(uniqueKeysWithValues: certificates.map { ($0.id, $0) })
        let selected: [KeyRecord]
        if preferredKeyIDs.isEmpty {
            selected = identitiesOnly ? [] : Array(keys.prefix(4))
        } else {
            let lookup = Dictionary(uniqueKeysWithValues: keys.map { ($0.keychainID, $0) })
            selected = preferredKeyIDs.compactMap { lookup[$0] }
        }

        var materials: [SSHKeyMaterial] = []
        for key in selected {
            guard let keyData = LocalSecureStore.read(id: key.keychainID) else {
                continue
            }
            let passphrase = loadPassword(keychainID: key.passphraseKeychainID)

            let certIDs =
                preferredCertificateIDs.isEmpty
                ? key.certificateIDs
                : key.certificateIDs.filter { preferredCertificateIDs.contains($0) }
            let certifiedKeys = certIDs
                .compactMap { certLookup[$0] }
                .compactMap(makeCertifiedKey(from:))

            if certifiedKeys.isEmpty {
                materials.append(SSHKeyMaterial(keyData: keyData, passphrase: passphrase))
                continue
            }

            for certificate in certifiedKeys {
                materials.append(
                    SSHKeyMaterial(
                        keyData: keyData,
                        passphrase: passphrase,
                        certifiedKey: certificate
                    )
                )
            }
            materials.append(SSHKeyMaterial(keyData: keyData, passphrase: passphrase))
        }
        return materials
    }

    private func makeCertifiedKey(from record: CertificateRecord) -> NIOSSHCertifiedPublicKey? {
        let encoded = record.publicKeyData.base64EncodedString()
        let line = ([record.certType, encoded, record.comment].compactMap { $0 }).joined(separator: " ")
        guard let publicKey = try? NIOSSHPublicKey(openSSHPublicKey: line) else {
            return nil
        }
        return NIOSSHCertifiedPublicKey(publicKey)
    }

    private func loadPassword(keychainID: String?) -> String? {
        guard let keychainID,
            let data = LocalSecureStore.read(id: keychainID),
            let value = String(data: data, encoding: .utf8),
            !value.isEmpty
        else {
            return nil
        }
        return value
    }

    private func friendlyConnectionErrorMessage(_ error: Error, for draft: OnboardingServerDraft) -> String {
        if let knownHostsError = error as? KnownHostsError {
            switch knownHostsError {
            case .trustDenied(let hostname, let port):
                return "Connection blocked: host \(hostname):\(port) is not trusted yet. Retry and approve the host key prompt."
            case .keyMismatch(let hostname, let port, _, let received):
                return "Security warning for \(hostname):\(port). Host key changed (\(received)). Check the server identity before continuing."
            }
        }

        if let onboardingError = error as? OnboardingConnectionError {
            return onboardingError.errorDescription ?? "Connection setup is incomplete."
        }

        let description = error.localizedDescription.lowercased()
        if description.contains("timed out") || description.contains("timeout") {
            return "Connection timed out. Verify hostname, port, and network reachability."
        }
        if description.contains("connection lost") {
            return "Connection dropped during setup. Check server availability and try again."
        }
        if description.contains("host key validator unavailable") {
            return "Host key validation is not ready yet. Wait a moment and try again."
        }
        if description.contains("live ssh is disabled") || description.contains("connections are disabled") {
            return "Live SSH connections are disabled in Demo Mode."
        }
        if description.contains("permission denied") || description.contains("authentication") {
            return "Authentication failed. Check username, password, selected keys, and certificates."
        }
        if description.contains("refused") {
            return "Connection refused. Verify the SSH port and that sshd is running."
        }
        if description.contains("timed out") {
            return "Connection timed out. Verify hostname, port, and network path."
        }
        if description.contains("name or service not known") || description.contains("dns") {
            return "Host lookup failed. Check the server hostname."
        }

        let serverName = draft.name.ifEmpty(draft.hostname)
        return "Couldn't connect to \(serverName): \(error.localizedDescription)"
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
                    configError = error.localizedDescription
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

        let configForwards = (host.localForwards + host.remoteForwards + host.dynamicForwards)
            .compactMap(mapPortForward)
        if !configForwards.isEmpty {
            portForwards = configForwards
        }

        if let jumpID = resolveJumpHostID(from: host.proxyJump) {
            jumpHostMode = .existing
            selectedJumpHostID = jumpID
        }

        if !host.identityFiles.isEmpty, authMode == .password {
            authMode = .key
        }
    }

    private func mapPortForward(_ forward: SSHForwardSpec) -> PortForwardConfig? {
        switch forward.kind {
        case .local:
            guard let targetHost = forward.targetHost, let targetPort = forward.targetPort else {
                return nil
            }
            return PortForwardConfig(
                type: .local,
                bindAddress: forward.bindAddress,
                bindPort: forward.bindPort,
                targetAddress: targetHost,
                targetPort: targetPort
            )
        case .remote:
            guard let targetHost = forward.targetHost, let targetPort = forward.targetPort else {
                return nil
            }
            return PortForwardConfig(
                type: .remote,
                bindAddress: forward.bindAddress,
                bindPort: forward.bindPort,
                targetAddress: targetHost,
                targetPort: targetPort
            )
        case .dynamic:
            return PortForwardConfig(
                type: .dynamic,
                bindAddress: forward.bindAddress,
                bindPort: forward.bindPort
            )
        }
    }

    private func resolveJumpHostID(from proxyJump: [String]) -> UUID? {
        guard let firstHop = proxyJump.first?.trimmingCharacters(in: .whitespacesAndNewlines),
            !firstHop.isEmpty
        else {
            return nil
        }
        let needle = firstHop.lowercased()
        return availableJumpHosts.first(where: {
            $0.name.lowercased() == needle
                || $0.displayName.lowercased() == needle
                || $0.hostname.lowercased() == needle
        })?.id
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
}

private enum OnboardingStep: Hashable {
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
    case host
    case username
}

private enum OnboardingConnectionError: LocalizedError {
    case missingPassword(String)
    case missingKeys(String)
    case missingCredentials(String)
    case jumpHostNotFound

    var errorDescription: String? {
        switch self {
        case .missingPassword(let label):
            return "Missing password for \(label). Add a password or switch auth mode."
        case .missingKeys(let label):
            return "No usable keys found for \(label). Import/select at least one key."
        case .missingCredentials(let label):
            return "No credentials configured for \(label). Add a password, key, or certificate-backed key."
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            TextField(placeholder, text: $text)
                .textContentType(.none)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color(uiColor: .separator), lineWidth: 1)
                )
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
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(uiColor: .separator), lineWidth: 1)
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
                    Color(uiColor: .systemBackground),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color(uiColor: .separator), lineWidth: 1)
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
                    .fill(isSelected ? selectedBackground : Color(uiColor: .systemBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(isSelected ? selectedBorder : Color(uiColor: .separator), lineWidth: 1)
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
