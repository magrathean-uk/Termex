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

extension ServerProfileDraftBuilder {
    /// Whether the form holds something that the user would have to enter again. The port and the
    /// switches have a preset value, so they do not count on their own.
    var hasEnteredDetails: Bool {
        var texts = [name, hostname, username, password, tmuxWorkingDirectory, startupCommand]
        var hasSelection = !selectedKeyIDs.isEmpty || !selectedCertificateIDs.isEmpty || !portForwards.isEmpty
        switch jumpHost {
        case .direct:
            break
        case let .existing(id):
            hasSelection = hasSelection || id != nil
        case let .custom(fields):
            texts += [fields.name, fields.hostname, fields.username, fields.password]
            hasSelection = hasSelection || !fields.selectedKeyIDs.isEmpty || !fields.selectedCertificateIDs.isEmpty
        }
        return hasSelection || texts.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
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

/// The two ways to leave onboarding without saving the server in the form.
private enum OnboardingExit {
    case withoutServer
    case demoMode
}

/// Asks for key passphrases while a connection test runs. A request belongs to its test: when that
/// is cancelled or replaced, only its own prompt closes.
@MainActor @Observable
final class OnboardingPassphrasePrompter {
    struct Request: Identifiable {
        let id = UUID()
        let key: KeyPrompt

        var message: String {
            "Enter passphrase for \(key.displayName)"
        }
    }

    private(set) var request: Request?
    var entry = ""

    @ObservationIgnored private var continuation: CheckedContinuation<String?, Never>?
    @ObservationIgnored private var hasClosedAlert = false

    func passphrase(for key: KeyPrompt) async -> String? {
        if let cached = KeyUnlockCache.shared.passphrase(for: key.keychainID) {
            return cached
        }
        if hasClosedAlert {
            // The next alert only appears when the one for the previous key has left the screen.
            hasClosedAlert = false
            try? await Task.sleep(for: .milliseconds(600))
        }

        let request = Request(key: key)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                close(answer: nil)
                self.request = request
                self.continuation = continuation
            }
        } onCancel: {
            Task { @MainActor in
                self.cancel(request.id)
            }
        }
    }

    func submit() {
        close(answer: entry)
    }

    func cancel(_ id: UUID?) {
        guard let id, request?.id == id else { return }
        close(answer: nil)
    }

    private func close(answer: String?) {
        entry = ""
        guard request != nil else { return }
        request = nil
        hasClosedAlert = true
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(returning: answer)
    }
}

/// Guided onboarding + first server setup shown on first app launch.
struct OnboardingView: View {
    let onComplete: (OnboardingServerDraft?) -> Void
    let onDemoMode: (() -> Void)?

    @Environment(\.modelContext) private var modelContext
    @Environment(AppModeManager.self) private var appModeManager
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
    @State private var configImport = SSHConfigFormImport()
    @State private var jumpHostMode: JumpHostMode = UITestBootstrap.autoOpenJumpHostSetup ? .custom : .direct
    @State private var selectedJumpHostID: UUID?
    /// On for a new server, so that its session outlives a dropped connection.
    @State private var usePersistentTmux = true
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
    @State private var showSSHConfig = false
    @State private var showJumpHost = UITestBootstrap.autoOpenJumpHostSetup
    @State private var showPortForwarding = false
    @State private var probeTracker = OnboardingProbeTracker()
    @State private var sshProbeTask: Task<Void, Never>?
    @State private var passphrasePrompter = OnboardingPassphrasePrompter()
    @State private var pendingExit: OnboardingExit?
    @FocusState private var focusedField: Field?

    init(
        onComplete: @escaping (OnboardingServerDraft?) -> Void,
        onDemoMode: (() -> Void)? = nil
    ) {
        self.onComplete = onComplete
        self.onDemoMode = onDemoMode
    }

    var body: some View {
        flow
            .alert(
                "Discard This Server?",
                isPresented: Binding(
                    get: { pendingExit != nil },
                    set: { if !$0 { pendingExit = nil } }
                ),
                presenting: pendingExit
            ) { exit in
                Button("Discard", role: .destructive) {
                    leave(exit)
                }
                Button("Keep Editing", role: .cancel) {}
            } message: { _ in
                Text("The server details that you entered are not saved.")
            }
            .alert(
                "Passphrase Required",
                isPresented: passphrasePromptBinding,
                presenting: passphrasePrompter.request
            ) { request in
                SecureField("Passphrase", text: $passphrasePrompter.entry)
                    .textContentType(.none)
                Button("Unlock") {
                    passphrasePrompter.submit()
                }
                Button("Cancel", role: .cancel) {
                    passphrasePrompter.cancel(request.id)
                }
            } message: { request in
                Text(request.message)
            }
            .onDisappear {
                // A test must not go on, or wait for a passphrase, behind the next screen.
                sshProbeTask?.cancel()
            }
    }

    private var flow: some View {
        NavigationStack {
            animatedContent
                .frame(maxWidth: OnboardingLayoutMetrics.maxContentWidth, maxHeight: .infinity, alignment: .top)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    footer
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .background(Color(.systemGroupedBackground).ignoresSafeArea())
                // The welcome step shows its title below the icon.
                .navigationTitle(step == .welcome ? "" : step.title)
                .toolbarTitleDisplayMode(step == .welcome ? .inline : .inlineLarge)
                .toolbar {
                    // Navigation stays in the bar so it is reachable with the keyboard up.
                    if step != .welcome {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Back") {
                                retreat()
                            }
                            .accessibilityIdentifier("onboarding.back")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Set up later") {
                            requestExit(.withoutServer)
                        }
                        .accessibilityIdentifier("onboarding.addLater")
                    }
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") {
                            focusedField = nil
                        }
                        .accessibilityIdentifier("onboarding.keyboardDone")
                    }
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
        .onChange(of: currentProbeFingerprint) { _, fingerprint in
            // Any edit to the tested details drops the shown result and orphans a run in flight.
            let before = probeTracker.generation
            probeTracker.draftChanged(to: fingerprint)
            if probeTracker.generation != before {
                sshProbeTask?.cancel()
                sshProbeTask = nil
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

    /// Closes only the request that this alert was made for: the next one can be waiting already.
    private var passphrasePromptBinding: Binding<Bool> {
        let shownID = passphrasePrompter.request?.id
        return Binding(
            get: { passphrasePrompter.request != nil },
            set: { if !$0 { passphrasePrompter.cancel(shownID) } }
        )
    }

    private func requestExit(_ exit: OnboardingExit) {
        if serverDraftBuilder.hasEnteredDetails {
            focusedField = nil
            pendingExit = exit
        } else {
            leave(exit)
        }
    }

    private func leave(_ exit: OnboardingExit) {
        switch exit {
        case .withoutServer:
            onComplete(nil)
        case .demoMode:
            onDemoMode?()
        }
    }

    private var animatedContent: some View {
        ZStack {
            stepContent
                .id(step)
                .transition(stepTransition)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Clip the step transition to the column, but let the form run under the
        // status bar and the footer so the system scroll edge effect applies.
        .mask {
            Rectangle().ignoresSafeArea()
        }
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
        onboardingStepForm(
            heroTitle: "Termex",
            subtitle: "Set up one server now, or jump into demo mode.",
            showsAppIcon: true
        ) {
            Section {
                introFact(
                    icon: "terminal.fill",
                    tint: .blue,
                    title: "SSH terminal",
                    text: "Connect to your own servers with password or key auth."
                )
                introFact(
                    icon: "key.horizontal.fill",
                    tint: .green,
                    title: "Local keys",
                    text: "Private keys and passwords stay on this device. iCloud sync never uploads them."
                )
                introFact(
                    icon: "rectangle.connected.to.line.below",
                    tint: .purple,
                    title: "tmux resume",
                    text: "Keep work alive across disconnects and app relaunches."
                )
            }

            Section {
                NavigationLink {
                    OnboardingRestoreView {
                        requestExit(.withoutServer)
                    }
                } label: {
                    introFact(
                        icon: "arrow.down.circle.fill",
                        tint: .orange,
                        title: "I already use Termex",
                        text: "Bring your servers with an archive or iCloud sync."
                    )
                }
                .accessibilityIdentifier("onboarding.restore")

                if !allServers.isEmpty {
                    Button("Show My Servers") {
                        requestExit(.withoutServer)
                    }
                    .accessibilityIdentifier("onboarding.showServers")
                }
            }
        }
    }

    private func introFact(icon: String, tint: Color, title: String, text: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon)
                .imageScale(.large)
                .foregroundStyle(tint)
        }
    }

    private var serverStep: some View {
        onboardingStepForm(
            subtitle: "Connection and access in one place."
        ) {
            serverConnectionSection
            authenticationSection

            Section {
                disclosure(
                    title: "SSH Config",
                    subtitle: sshConfigSummary,
                    systemImage: "doc.text.magnifyingglass",
                    accessibilityID: "onboarding.section.sshConfig",
                    isExpanded: $showSSHConfig
                ) {
                    sshConfigContent
                }
            }

            Section {
                disclosure(
                    title: "Jump Host",
                    subtitle: jumpHostSummary,
                    systemImage: "point.3.connected.trianglepath.dotted",
                    accessibilityID: "onboarding.section.jumpHost",
                    isExpanded: $showJumpHost
                ) {
                    jumpHostContent
                }
            }

            Section {
                disclosure(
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
        onboardingStepForm(
            subtitle: "Check the setup, optionally test it, then save the server and connect."
        ) {
            reviewSummarySection
            terminalSection
            testConnectionSection
        }
    }

    private func disclosure<Content: View>(
        title: String,
        subtitle: String,
        systemImage: String,
        accessibilityID: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let disclosedContent = content()
        return DisclosureGroup(isExpanded: isExpanded) {
            disclosedContent
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: systemImage)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(accessibilityID)
        }
    }

    /// A labelled text field row for the grouped Form. Focus is wired only when `focus` is given.
    @ViewBuilder
    private func textRow(
        _ title: String,
        prompt: String,
        text: Binding<String>,
        id: String,
        focus: Field? = nil,
        submitLabel: SubmitLabel = .done,
        onSubmit: (() -> Void)? = nil
    ) -> some View {
        let field = TextField(prompt, text: text)
            .textContentType(.none)
            .accessibilityIdentifier(id)
            .submitLabel(submitLabel)
            .onSubmit { onSubmit?() }

        LabeledContent(title) {
            if let focus {
                field.focused($focusedField, equals: focus)
            } else {
                field
            }
        }
    }

    private func passwordRow(_ title: String, prompt: String, text: Binding<String>, id: String? = nil) -> some View {
        LabeledContent(title) {
            SecureField(prompt, text: text)
                .textContentType(.oneTimeCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier(id ?? prompt)
        }
    }

    private var serverConnectionSection: some View {
        Section("Server") {
            textRow(
                "Name",
                prompt: "Server Name",
                text: $name,
                id: "onboarding.connection.name",
                focus: .name,
                submitLabel: .next
            ) {
                focusedField = .host
            }

            textRow(
                "Host",
                prompt: "server.example.com",
                text: $hostname,
                id: "onboarding.connection.host",
                focus: .host,
                submitLabel: .next
            ) {
                focusedField = .port
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)

            textRow(
                "Port",
                prompt: "22",
                text: $port,
                id: "onboarding.connection.port",
                focus: .port,
                submitLabel: .next
            ) {
                focusedField = .username
            }
            .keyboardType(.numberPad)
            .onChange(of: port) { _, newValue in
                let digits = ServerPortInput.digitsOnly(newValue)
                if digits != newValue { port = digits }
            }

            textRow(
                "Username",
                prompt: "root",
                text: $username,
                id: "onboarding.connection.username",
                focus: .username
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }
    }

    private var authenticationSection: some View {
        Section("Access") {
            Picker("Auth Mode", selection: $authMode) {
                Text("Password").tag(AuthMode.password)
                Text("Key").tag(AuthMode.key)
            }
            .pickerStyle(.segmented)

            if authMode == .password {
                passwordRow("Password", prompt: "Enter password", text: $password, id: "onboarding.password")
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
        Button("Import Key", systemImage: "key.horizontal") {
            beginKeyImport(for: .destination)
        }
        .accessibilityIdentifier("onboarding.importKey.destination")

        if keys.isEmpty {
            Text("No keys imported yet.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            ForEach(keys) { key in
                selectionToggle(
                    title: key.displayName,
                    subtitle: key.keyType,
                    isOn: selectionBinding(key.keychainID, in: $selectedKeyIDs)
                )
            }
        }
    }

    @ViewBuilder
    private var destinationCertificateContent: some View {
        Button("Import Certificate", systemImage: "checkmark.seal") {
            beginCertificateImport(for: .destination)
        }
        .accessibilityIdentifier("onboarding.importCertificate.destination")

        if certificates.isEmpty {
            Text("No certificates imported yet.")
                .font(.footnote)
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
    }

    private func selectionToggle(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func selectionBinding<ID: Hashable>(_ id: ID, in set: Binding<Set<ID>>) -> Binding<Bool> {
        Binding(
            get: { set.wrappedValue.contains(id) },
            set: { isSelected in
                if isSelected {
                    set.wrappedValue.insert(id)
                } else {
                    set.wrappedValue.remove(id)
                }
            }
        )
    }

    @ViewBuilder
    private var selectedKeyCertificateSummary: some View {
        if !selectedKeyIDs.isEmpty {
            ForEach(selectedKeys) { key in
                let attached = attachedCertificateNames(for: key)
                LabeledContent(
                    key.displayName,
                    value: attached.isEmpty ? "No certificates attached." : attached.joined(separator: ", ")
                )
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
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(host.hostAlias)
                                .foregroundStyle(.primary)
                            Text("\(host.user ?? "?")@\(host.hostName):\(host.port ?? 22)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "server.rack")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } else if let configError {
            OnboardingInlineNotice(text: configError, kind: .info)
        } else {
            Text("Import or refresh your SSH config to fill this form.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        Button {
            loadConfigHosts()
        } label: {
            Label("Refresh", systemImage: "arrow.clockwise")
        }

        Button {
            showingConfigImport = true
        } label: {
            Label("Import", systemImage: "square.and.arrow.down")
        }
    }

    private var jumpHostModeBinding: Binding<JumpHostMode> {
        Binding(
            get: { jumpHostMode },
            set: { mode in
                withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                    jumpHostMode = mode
                }
                // Direct and Create are explicit choices; Existing waits for the picker below.
                if mode != .existing { jumpHostChoiceMessage = nil }
            }
        )
    }

    @ViewBuilder
    private var jumpHostContent: some View {
        Picker("Jump Host Mode", selection: jumpHostModeBinding) {
            ForEach(jumpHostModeOptions) { mode in
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.label)
                    Text(mode.subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("onboarding.jump.mode.\(mode.rawValue)")
                .tag(mode)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()

        if let jumpHostChoiceMessage {
            OnboardingInlineNotice(text: jumpHostChoiceMessage, kind: .warning)
        }

        switch jumpHostMode {
        case .direct:
            Text("Termex connects straight to the target host.")
                .font(.footnote)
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
            customJumpHostDetailsRows
            customJumpHostAuthenticationRows
        }
    }

    @ViewBuilder
    private var customJumpHostDetailsRows: some View {
        textRow(
            "Jump Host Name",
            prompt: "Bastion",
            text: $jumpName,
            id: "onboarding.jump.name",
            focus: .jumpName,
            submitLabel: .next
        ) {
            focusedField = .jumpHost
        }

        textRow(
            "Jump Host",
            prompt: "bastion.example.com",
            text: $jumpHostname,
            id: "onboarding.jump.host",
            focus: .jumpHost,
            submitLabel: .next
        ) {
            focusedField = .jumpPort
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(.URL)

        textRow(
            "Port",
            prompt: "22",
            text: $jumpPort,
            id: "onboarding.jump.port",
            focus: .jumpPort,
            submitLabel: .next
        ) {
            focusedField = .jumpUsername
        }
        .keyboardType(.numberPad)
        .onChange(of: jumpPort) { _, newValue in
            let digits = ServerPortInput.digitsOnly(newValue)
            if digits != newValue { jumpPort = digits }
        }

        textRow(
            "Username",
            prompt: "ubuntu",
            text: $jumpUsername,
            id: "onboarding.jump.username",
            focus: .jumpUsername,
            submitLabel: .done
        ) {
            focusedField = nil
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
    }

    @ViewBuilder
    private var customJumpHostAuthenticationRows: some View {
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
                passwordRow("Jump Password", prompt: "Enter jump-host password", text: $jumpPassword)
            }

            if jumpAuthMode == .key {
                Toggle("Jump IdentitiesOnly", isOn: $jumpIdentitiesOnly)

                Button("Import Key", systemImage: "key.horizontal") {
                    beginKeyImport(for: .jumpHost)
                }
                .accessibilityIdentifier("onboarding.importKey.jumpHost")

                Button("Import Certificate", systemImage: "checkmark.seal") {
                    beginCertificateImport(for: .jumpHost)
                }
                .accessibilityIdentifier("onboarding.importCertificate.jumpHost")

                if keys.isEmpty {
                    Text("No keys imported yet.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(keys) { key in
                        selectionToggle(
                            title: key.displayName,
                            subtitle: key.keyType,
                            isOn: selectionBinding(key.keychainID, in: $jumpSelectedKeyIDs)
                        )
                    }
                }

                if certificates.isEmpty {
                    Text("No certificates imported yet.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(certificates) { certificate in
                        selectionToggle(
                            title: certificate.displayName,
                            subtitle: certificate.certType,
                            isOn: selectionBinding(certificate.id, in: $jumpSelectedCertificateIDs)
                        )
                    }
                }

                ForEach(jumpSelectedKeys) { key in
                    let attached = attachedCertificateNames(for: key)
                    LabeledContent(
                        key.displayName,
                        value: attached.isEmpty ? "No certificates attached to this key." : attached.joined(separator: ", ")
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var portForwardingContent: some View {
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
                        Button("Remove", role: .destructive) {
                            deletePortForward(id: forward.id)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }

        Button("Add Port Forward") {
            portForwards.append(PortForwardConfig())
        }
        .accessibilityIdentifier("onboarding.forward.add")
    }

    private var reviewSummarySection: some View {
        Section("Review") {
            LabeledContent("Name", value: name.trimmingCharacters(in: .whitespacesAndNewlines).ifEmpty("No name"))
            LabeledContent("Host", value: "\(hostname.trimmingCharacters(in: .whitespacesAndNewlines)):\(port.trimmingCharacters(in: .whitespacesAndNewlines))")
            LabeledContent("Username", value: username.trimmingCharacters(in: .whitespacesAndNewlines))
            LabeledContent("Auth", value: authMode.rawValue.capitalized)
            LabeledContent("Jump Host", value: jumpHostSummary)
            LabeledContent("Keys", value: "\(selectedKeyIDs.count)")
            LabeledContent("Certs", value: "\(selectedCertificateIDs.count)")
            LabeledContent("Tunnels", value: "\(portForwards.count)")
        }
    }

    private var terminalSection: some View {
        Section {
            Toggle("Persistent tmux", isOn: $usePersistentTmux)
                .accessibilityIdentifier("onboarding.tmux.enabled")

            if usePersistentTmux {
                textRow(
                    "Directory",
                    prompt: "~/",
                    text: $tmuxWorkingDirectory,
                    id: "onboarding.tmux.directory"
                )
            }

            textRow(
                "Startup Command",
                prompt: "Optional",
                text: $startupCommand,
                id: "onboarding.startupCommand"
            )
        } header: {
            Text("Terminal")
        } footer: {
            Text("Persistent tmux keeps your session running on the server when the connection drops. The server needs tmux.")
        }
    }

    private var currentProbeFingerprint: OnboardingProbeFingerprint? {
        serverDraftBuilder.makeDraft().map(OnboardingProbeFingerprint.init)
    }

    private var sshProbeStatus: OnboardingSSHProbeStatus {
        probeTracker.visibleStatus(for: currentProbeFingerprint)
    }

    private var testConnectionSection: some View {
        Section {
            switch sshProbeStatus {
            case .idle:
                EmptyView()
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
                    }
                    Text(sshProbeStatus.isTesting ? "Testing" : "Test Connection")
                }
            }
            .disabled(sshProbeStatus.isTesting)
            .accessibilityIdentifier("onboarding.testConnection")
        } header: {
            Text("Test")
        } footer: {
            if case .idle = sshProbeStatus {
                Text("Optional. You can save and connect without testing.")
            }
        }
    }

    private func onboardingStepForm<Content: View>(
        heroTitle: String? = nil,
        subtitle: String? = nil,
        showsAppIcon: Bool = false,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Form {
            Section {
                OnboardingStepHeader(
                    title: heroTitle,
                    subtitle: subtitle,
                    progress: currentProgress,
                    showsAppIcon: showsAppIcon
                )
                .listRowBackground(Color.clear)
            }

            content()
        }
        .formStyle(.grouped)
        .scrollDismissesKeyboard(.interactively)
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
            .termexPrimaryAction()
            .accessibilityIdentifier(primaryButtonAccessibilityIdentifier)

            if step == .welcome, onDemoMode != nil {
                Button(isDemoModeEnabled ? "Demo Enabled" : "Try Demo") {
                    requestExit(.demoMode)
                }
                .buttonStyle(.glass)
                .tint(isDemoModeEnabled ? .green : nil)
                .accessibilityIdentifier("onboarding.demoMode")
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
        var address = ServerAddressInput(hostname: hostname, username: username, portText: port)
        let addressMessage = address.splitPastedDestination()
        hostname = address.hostname
        username = address.username
        port = address.portText
        if let addressMessage {
            errorMessage = addressMessage
            return false
        }
        if let message = ServerEssentialsValidation.message(hostname: hostname, username: username, port: port) {
            errorMessage = message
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
        var address = ServerAddressInput(hostname: jumpHostname, username: jumpUsername, portText: jumpPort)
        let addressMessage = address.splitPastedDestination()
        jumpHostname = address.hostname
        jumpUsername = address.username
        jumpPort = address.portText
        if let addressMessage {
            errorMessage = "Jump host: \(addressMessage)"
            return false
        }
        let host = jumpHostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = jumpUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        let portString = jumpPort.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !host.isEmpty, !user.isEmpty else {
            errorMessage = "Jump host and username are required."
            return false
        }
        guard ServerPortInput.parse(portString) != nil else {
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

        sshProbeTask?.cancel()
        let token = probeTracker.begin(for: OnboardingProbeFingerprint(draft))

        if OnboardingSSHProbe.usesFastUITestProbeFailure {
            probeTracker.complete(
                generation: token,
                status: .failure("Connection test failed. UI test simulated failure.")
            )
            return
        }

        sshProbeTask = Task { @MainActor in
            do {
                let host = try await OnboardingSSHProbe.run(
                    draft: draft,
                    modelContext: modelContext,
                    requestPassphrase: { await passphrasePrompter.passphrase(for: $0) }
                )
                // Ignored when the draft changed or a newer test started while this one ran.
                probeTracker.complete(
                    generation: token,
                    status: .success("Connected to \(host.username)@\(host.hostname):\(host.port).")
                )
            } catch is CancellationError {
                probeTracker.complete(generation: token, status: .idle)
            } catch {
                probeTracker.complete(
                    generation: token,
                    status: .failure("Connection test failed. \(OnboardingSSHProbe.message(for: error))")
                )
            }
        }
    }

    private var isDemoModeEnabled: Bool {
        appModeManager.isDemoMode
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
                jumpHostID: jumpHostMode == .existing ? selectedJumpHostID : nil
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
        if let jumpID = result.fields.jumpHostID {
            jumpHostMode = .existing
            selectedJumpHostID = jumpID
        } else if jumpHostMode == .existing || result.jumpHostMessage != nil {
            // Direct, not an empty existing selection: validateJumpHost would fill that with the
            // first server.
            jumpHostMode = .direct
            selectedJumpHostID = nil
        }
        errorMessage = result.jumpHostMessage
        jumpHostChoiceMessage = result.jumpHostMessage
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
            return "Save & Connect"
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
    case port
    case username
    case jumpName
    case jumpHost
    case jumpPort
    case jumpUsername
}

enum OnboardingLayoutMetrics {
    /// The form and the pinned footer share one readable column.
    static let maxContentWidth: CGFloat = TermexDesign.contentMaxWidth
}

/// The ways back to servers that the user already has in Termex on another device.
private struct OnboardingRestoreView: View {
    let onShowServers: () -> Void

    @Bindable private var settings = AppSettings.shared
    @Query private var servers: [ServerProfile]
    private let launchSyncMode = TermexModelContainerFactory.launchSyncMode

    init(onShowServers: @escaping () -> Void) {
        self.onShowServers = onShowServers
    }

    var body: some View {
        Form {
            if !servers.isEmpty {
                Section {
                    LabeledContent("Servers on This Device", value: servers.count.formatted())
                    Button("Show My Servers", action: onShowServers)
                        .accessibilityIdentifier("onboarding.restore.showServers")
                }
            }

            Section {
                NavigationLink {
                    ServerTransferView()
                } label: {
                    Label("Import Archive", systemImage: "square.and.arrow.down")
                }
                .accessibilityIdentifier("onboarding.restore.archive")
            } footer: {
                Text("On your other device, export an archive under Settings, Server Transfer. It holds your servers with their passwords and keys, protected by the archive password. A key made in the Secure Enclave cannot move.")
            }

            Section {
                Toggle("Use iCloud Sync", isOn: Binding(
                    get: { settings.syncMode == .appleCloud },
                    set: { settings.syncMode = $0 ? .appleCloud : .localOnly }
                ))
                .accessibilityIdentifier("onboarding.restore.sync")

                if let syncStatus {
                    OnboardingInlineNotice(text: syncStatus, kind: .info)
                }
            } footer: {
                Text("\(SyncMode.appleCloud.detail) After a sync, add your passwords and keys again on this device. Sync has to be on in Termex on your other device as well.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("I Already Use Termex")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The store is opened once per launch, so a change of the switch waits for the next one.
    private var syncStatus: String? {
        guard settings.syncMode == launchSyncMode else {
            return settings.syncMode == .appleCloud
                ? "Close Termex completely and open it again to start the sync."
                : "Sync stops the next time Termex launches."
        }
        guard settings.syncMode == .appleCloud, servers.isEmpty else { return nil }
        return "Sync is on. Your servers appear here when iCloud has delivered them."
    }
}

private struct OnboardingStepHeader: View {
    /// Nil when the navigation bar shows the title.
    let title: String?
    let subtitle: String?
    let progress: (current: Int, total: Int)?
    let showsAppIcon: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let progress {
                ProgressView(value: Double(progress.current), total: Double(progress.total))
                    .accessibilityLabel("Step \(progress.current) of \(progress.total)")
                    .padding(.bottom, 4)
            }

            if showsAppIcon {
                Image("AppIconOnboarding")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 82, height: 82)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .accessibilityHidden(true)
            }

            if let title {
                Text(title)
                    .font(.largeTitle.bold())
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let subtitle {
                Text(subtitle)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity)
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
        Label {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } icon: {
            Image(systemName: iconName)
                .foregroundStyle(tint)
        }
    }

    private var iconName: String {
        switch kind {
        case .error, .warning:
            return "exclamationmark.triangle.fill"
        case .success:
            return "checkmark.circle.fill"
        case .info:
            return "info.circle.fill"
        }
    }

    private var tint: Color {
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

enum OnboardingSSHProbe {
    static var usesFastUITestProbeFailure: Bool {
        ProcessInfo.processInfo.environment["TERMEX_UI_TEST_FAST_SSH_PROBE_FAILURE"] == "1"
            || ProcessInfo.processInfo.arguments.contains("-TERMEX_UI_TEST_FAST_SSH_PROBE_FAILURE")
    }

    /// Returns the address that was reached. An SSH config can replace the one in the form.
    @MainActor
    @discardableResult
    static func run(
        draft: OnboardingServerDraft,
        modelContext: ModelContext,
        transport: SSHTransportAdapter = .live,
        secureStore: SecureStoreAdapter = .live,
        requestPassphrase: @escaping @MainActor (KeyPrompt) async -> String? = {
            KeyUnlockCache.shared.passphrase(for: $0.keychainID)
        }
    ) async throws -> SSHHost {
        try Task.checkCancellation()
        if usesFastUITestProbeFailure {
            throw URLError(.cannotConnectToHost)
        }
        let plan = try await connectionPlan(
            draft: draft,
            modelContext: modelContext,
            secureStore: secureStore,
            requestPassphrase: requestPassphrase
        )
        await LocalNetworkPermissionTrigger.requestIfNeeded(
            for: [plan.host.hostname] + plan.proxyHops.map(\.host.hostname)
        )
        try Task.checkCancellation()
        let session = try await transport.openShell(
            plan.host,
            plan.auth,
            plan.proxyHops,
            false,
            nil,
            .default,
            nil,
            80,
            24,
            nil,
            nil
        )
        await session.close()
        await transport.disconnect(session)
        return plan.host
    }

    /// Resolves the draft as the saved server would be resolved, so that the test takes the same
    /// route with the same logins. A jump host from the form replaces the route of the SSH config.
    @MainActor
    private static func connectionPlan(
        draft: OnboardingServerDraft,
        modelContext: ModelContext,
        secureStore: SecureStoreAdapter,
        requestPassphrase: @escaping @MainActor (KeyPrompt) async -> String?
    ) async throws -> ConnectionPlan {
        // The typed passwords stand in for saved ones and never reach the Keychain.
        var typedPasswords: [String: Data] = [:]
        func passwordID(for password: String, authMode: AuthMode) -> String? {
            guard authMode != .key,
                  !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let id = UUID().uuidString
            typedPasswords[id] = Data(password.utf8)
            return id
        }

        // This context is never saved, so the jump host exists for the test only.
        let context = ModelContext(modelContext.container)
        context.autosaveEnabled = false
        var jumpHostID = draft.jumpHostID
        if let jump = draft.customJumpHost {
            let profile = ServerProfile(
                name: jump.name.isEmpty ? jump.hostname : jump.name,
                hostname: jump.hostname,
                port: jump.port,
                username: jump.username,
                passwordKeychainID: passwordID(for: jump.password, authMode: jump.authMode),
                authModeRaw: jump.authMode.rawValue,
                preferredKeyIDsData: try? JSONEncoder().encode(jump.preferredKeyIDs),
                preferredCertificateIDsData: try? JSONEncoder().encode(jump.preferredCertificateIDs),
                identitiesOnly: jump.identitiesOnly
            )
            context.insert(profile)
            jumpHostID = profile.id
        }

        let snapshot = ServerSnapshot(
            id: UUID(),
            name: draft.name,
            hostname: draft.hostname,
            port: draft.port,
            username: draft.username,
            passwordKeychainID: passwordID(for: draft.password, authMode: draft.authMode),
            authMode: draft.authMode,
            preferredKeyIDs: draft.preferredKeyIDs,
            preferredCertificateIDs: draft.preferredCertificateIDs,
            identitiesOnly: draft.identitiesOnly,
            portForwards: [],
            jumpHostID: jumpHostID,
            agentForwardingOverride: false
        )

        let passwords = typedPasswords
        var store = secureStore
        store.read = { passwords[$0] ?? secureStore.read($0) }
        return try await ConnectionResolver.resolve(
            snapshot: snapshot,
            context: context,
            keyResolver: KeyMaterialResolver(secureStore: store) { prompt in
                await requestPassphrase(prompt)
            },
            secureStore: store
        )
    }

    /// An unreadable key names its reason, because a missing passphrase needs no new import.
    static func message(for error: any Error) -> String {
        guard case let AuthResolutionError.keyUnreadable(failures) = error else {
            return UserFacingMessage.ssh(error)
        }
        return failures.map(\.message).joined(separator: " ")
            + " If the key has a passphrase, test again and enter it. Import the key again only if its file is damaged."
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String {
        isEmpty ? fallback : self
    }
}

#Preview {
    OnboardingView(onComplete: { _ in })
        .environment(AppModeManager.shared)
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
