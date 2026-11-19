import SSHCore
import SwiftData
import SwiftUI
import TerminalKit
import UniformTypeIdentifiers

struct TerminalScreen: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    private var viewModel: TerminalSessionViewModel
    @State private var showingForwards = false
    @State private var showingSnippets = false
    @State private var snippetToFill: Snippet?
    @State private var showingConnectionReport = false
    @State private var showingSearch = false
    @State private var showingActions = false
    @State private var showingPalette = false
    @State private var showingTransfersSheet = false
    @State private var showingUploadImporter = false
    @State private var showingDownloadPrompt = false
    @State private var showingRemoteFiles = false
    @State private var showingKeyDeployment = false
    @State private var showingShellIntegrationOffer = false
    @State private var downloadPath = ""
    @State private var uploadWarningPrompt: UploadPickerCoordinator.WarningPrompt?
    @State private var exportURL: URL?
    @State private var webPreviewRequest: WebPreviewRequest?
    @State private var pendingWebPreviewURL: URL?
    @State private var isClosing = false
    private let closeNavigation: (() -> Void)?
    private var theme: TerminalColorScheme {
        AppSettings.shared.terminalColorScheme
    }

    private var transfersAvailable: Bool {
        viewModel.isConnected && viewModel.transferConnectionContext != nil
    }

    private func transferEngine(for context: TransferConnectionContext) -> TransferEngine {
        TransferEngineRegistry.shared.engine(
            forServerID: viewModel.server.id.uuidString,
            host: context.host,
            auth: context.auth,
            proxyHops: context.proxyHops,
            forwardAgent: context.forwardAgent,
            agentProvider: context.agentProvider,
            keepAliveInterval: context.keepAliveInterval,
            modelContext: modelContext
        )
    }

    private var transferChromeEngine: TransferEngine {
        if let context = viewModel.transferConnectionContext {
            return transferEngine(for: context)
        }
        let snapshot = ServerSnapshot(server: viewModel.server)
        return TransferEngineRegistry.shared.engine(
            forServerID: viewModel.server.id.uuidString,
            host: SSHHost(hostname: snapshot.hostname, port: snapshot.port, username: snapshot.username),
            auth: .none,
            proxyHops: [],
            forwardAgent: false,
            agentProvider: nil,
            keepAliveInterval: nil,
            modelContext: modelContext
        )
    }

    private func currentTransferEngine() -> TransferEngine? {
        guard let context = viewModel.transferConnectionContext else {
            return nil
        }
        return transferEngine(for: context)
    }

    /// Single entry point for running a snippet. Snippets with `{{placeholders}}`
    /// present a fill sheet first; everything else sends immediately.
    private func runSnippet(_ snippet: Snippet) {
        if SnippetPlaceholders.hasPlaceholders(snippet.command) {
            snippetToFill = snippet
        } else {
            viewModel.sendSnippetPayload(
                snippetPayload(
                    command: snippet.command,
                    insertMode: snippet.insertMode,
                    sendMode: snippet.sendMode
                )
            )
        }
    }

    private func requireTransferEngine(action: String) -> TransferEngine? {
        // SFTP file transfer is a Termex Pro feature.
        guard SubscriptionManager.shared.isEntitled(to: .sftp) else {
            PaywallPresenter.shared.requestUpgrade(for: .sftp)
            return nil
        }
        guard let engine = currentTransferEngine() else {
            viewModel.errorMessage = "\(action) is available after SSH authentication is complete."
            return nil
        }
        return engine
    }

    init(server: ServerProfile, closeNavigation: (() -> Void)? = nil) {
        self.closeNavigation = closeNavigation
        if let vm = SessionStore.shared.viewModel(for: server) {
            viewModel = vm
        } else {
            let vm = TerminalSessionViewModel(server: server)
            vm.errorMessage = "Session limit reached (\(SessionStore.maxSessions)). Close an existing session first."
            viewModel = vm
        }
    }

    var body: some View {
        Group {
            if isClosing {
                Color.clear
                    .accessibilityIdentifier("terminal.closing")
            } else {
                VStack(spacing: 0) {
                    TerminalSurfaceView(viewModel: viewModel, onReconnect: {
                        viewModel.requestReconnect(using: modelContext)
                    }, onReconnectWithoutTmux: {
                        viewModel.requestReconnectWithoutTmux(using: modelContext)
                    }, onClose: {
                        disconnectAndClose()
                    }, onShowForwards: {
                        // The screen's Forwards sheet can open the web preview.
                        showingForwards = true
                    }, onShowSearch: {
                        showingSearch = true
                    }, onShowActions: {
                        showingActions = true
                    }, onUpload: {
                        showingUploadImporter = true
                    }, onDownload: {
                        showingRemoteFiles = true
                    }, transfersAvailable: transfersAvailable)

                    TerminalTransferChrome(
                        engine: transferChromeEngine,
                        transfersAvailable: transfersAvailable,
                        remoteCWD: viewModel.terminalController.remoteCWD,
                        onPlus: { showingUploadImporter = true },
                        onDownload: { showingRemoteFiles = true },
                        onCWDInfoTap: { showingShellIntegrationOffer = true },
                        onProgressTap: { showingTransfersSheet = true }
                    )
                }
            }
        }
        .navigationTitle(viewModel.title)
        .navigationBarTitleDisplayMode(.inline)
        .statusBarHidden(true)
        .toolbarVisibility(.hidden, for: .navigationBar)
        .onAppear {
            Log.sessionDebug("terminal screen onAppear server id=\(viewModel.server.id.uuidString) name=\(viewModel.server.displayName)")
            RootRoutePersistence.save(.server(viewModel.server.id))
            viewModel.connect(using: modelContext)
            sendPendingShortcutSnippetIfPossible()
        }
        .onChange(of: viewModel.isConnected) { _, _ in
            sendPendingShortcutSnippetIfPossible()
        }
        .terminalAlerts(viewModel, onReconnect: {
            viewModel.requestReconnect(using: modelContext)
        })
        .sheet(isPresented: $showingForwards, onDismiss: {
            // A sheet cannot present over another one, so the preview opens
            // once the Forwards sheet has gone.
            if let url = pendingWebPreviewURL {
                pendingWebPreviewURL = nil
                webPreviewRequest = WebPreviewRequest(url: url)
            }
        }) {
            ForwardsView(viewModel: viewModel) { url in
                pendingWebPreviewURL = url
                showingForwards = false
            }
        }
        .sheet(isPresented: $showingSnippets) {
            SnippetsView { snippet in
                runSnippet(snippet)
            }
        }
        .sheet(item: $snippetToFill) { snippet in
            SnippetFillSheet(command: snippet.command) { filled in
                viewModel.sendSnippetPayload(
                    snippetPayload(
                        command: filled,
                        insertMode: snippet.insertMode,
                        sendMode: snippet.sendMode
                    )
                )
            }
        }
        .sheet(isPresented: $showingConnectionReport) {
            ConnectionReportView(viewModel: viewModel)
        }
        .sheet(isPresented: $showingSearch) {
            NavigationStack {
                TerminalSearchView(controller: viewModel.terminalController)
            }
            .preferredColorScheme(theme.preferredChromeColorScheme)
        }
        .fullScreenCover(isPresented: $showingTransfersSheet) {
            TransfersSheet(registry: .shared, serverFilter: viewModel.server.id.uuidString)
        }
        .sheet(item: $webPreviewRequest) { request in
            WebTunnelPreviewView(url: request.url)
        }
        .sheet(isPresented: $showingDownloadPrompt) {
            NavigationStack {
                Form {
                    TextField("Remote path", text: $downloadPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("terminal.transfer.downloadPath")
                }
                .navigationTitle("Download")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            showingDownloadPrompt = false
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Download") {
                            startDownload()
                        }
                        .disabled(downloadPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showingRemoteFiles) {
            if let browserViewModel = remoteFileBrowserViewModel() {
                RemoteFileBrowserSheet(viewModel: browserViewModel)
            } else {
                NavigationStack {
                    ContentUnavailableView(
                        "Files Unavailable",
                        systemImage: "folder.badge.questionmark",
                        description: Text("Remote files are available after SSH authentication.")
                    )
                    .navigationTitle("Files")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") {
                                showingRemoteFiles = false
                            }
                        }
                    }
                }
            }
        }
        .sheet(item: $uploadWarningPrompt) { prompt in
            PreTransferWarningSheet(
                fileName: prompt.fileName,
                bytesTotal: prompt.bytesTotal,
                serverID: prompt.serverID,
                onProceed: { dontShowAgain in
                    if dontShowAgain {
                        UserDefaults.standard.set(true, forKey: "TermexHideLargeTransferWarning")
                    }
                    uploadWarningPrompt = nil
                    guard let engine = requireTransferEngine(action: "Upload") else {
                        return
                    }
                    engine.enqueueUpload(localFiles: prompt.urls, to: resolvedRemoteCWD)
                },
                onCancel: {
                    uploadWarningPrompt = nil
                }
            )
        }
        .fileImporter(
            isPresented: $showingUploadImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            if case let .success(urls) = result {
                enqueueUpload(urls)
            }
        }
        .sheet(isPresented: $showingShellIntegrationOffer) {
            ShellIntegrationOfferSheet { rcPath, snippet in
                try await installShellIntegration(rcPath: rcPath, snippet: snippet)
            } onUninstall: { rcPath in
                try await uninstallShellIntegration(rcPath: rcPath)
            }
        }
        .sheet(isPresented: $showingKeyDeployment) {
            if let installer = authorizedKeysInstaller() {
                KeyDeploymentSheet(installer: installer)
            } else {
                NavigationStack {
                    ContentUnavailableView(
                        "Key Deploy Unavailable",
                        systemImage: "key.slash",
                        description: Text("Install keys after SSH authentication.")
                    )
                    .navigationTitle("Install Key")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") {
                                showingKeyDeployment = false
                            }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showingActions) {
            TerminalActionsSheet(
                onPalette: {
                    showingActions = false
                    showingPalette = true
                },
                onConnectionReport: {
                    showingActions = false
                    showingConnectionReport = true
                },
                onForwards: {
                    showingActions = false
                    showingForwards = true
                },
                onFiles: {
                    showingActions = false
                    showingRemoteFiles = true
                },
                onSnippets: {
                    showingActions = false
                    showingSnippets = true
                },
                onInstallKey: {
                    showingActions = false
                    showingKeyDeployment = true
                },
                onShareDiagnostics: {
                    showingActions = false
                    prepareDiagnosticsExport()
                },
                onExportTranscript: {
                    showingActions = false
                    prepareTranscriptExport()
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(30)
            .presentationBackground(Color(uiColor: theme.chromeBackgroundColor).opacity(0.94))
            .preferredColorScheme(theme.preferredChromeColorScheme)
        }
        .sheet(isPresented: $showingPalette) {
            CommandPaletteSheet(
                transferEngine: transferChromeEngine,
                server: viewModel.server,
                onSnippet: { snippet in
                    runSnippet(snippet)
                },
                onFiles: { showingRemoteFiles = true },
                onForwards: { showingForwards = true },
                onTransfers: { showingTransfersSheet = true }
            )
            .preferredColorScheme(theme.preferredChromeColorScheme)
        }
        .sheet(
            isPresented: Binding(
                get: { exportURL != nil },
                set: { if !$0 { cleanupExportURL() } }
            )
        ) {
            if let exportURL {
                ActivityView(activityItems: [exportURL])
                    .ignoresSafeArea()
            }
        }
        .keyboardShortcut(.escape, modifiers: [])
        .onKeyPress(.escape) {
            viewModel.send([0x1B][0...])
            return .handled
        }
        .background {
            Group {
                Button("") {
                    if !viewModel.isConnected {
                        viewModel.connect(using: modelContext)
                    }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("") {
                    disconnectAndClose()
                }
                .keyboardShortcut("w", modifiers: .command)

                Button("") {
                    viewModel.terminalController.reset()
                }
                .keyboardShortcut("k", modifiers: .command)
            }
            .opacity(0)
        }
    }

    private var currentRemoteCWD: String? {
        viewModel.terminalController.remoteCWD
    }

    private var resolvedRemoteCWD: String {
        currentRemoteCWD ?? "~"
    }

    private var downloadsDirectory: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    private func remoteFileBrowserViewModel() -> RemoteFileBrowserViewModel? {
        guard let context = viewModel.transferConnectionContext else {
            return nil
        }
        return RemoteFileBrowserViewModel(
            serverID: viewModel.server.id,
            initialPath: resolvedRemoteCWD,
            backend: viewModel.isDemoSession
                ? DemoRemoteFileBrowserBackend()
                : LiveRemoteFileBrowserBackend(context: context),
            transferEngine: transferEngine(for: context),
            defaultLocalDir: downloadsDirectory
        )
    }

    private func authorizedKeysInstaller() -> AuthorizedKeysInstaller? {
        guard let context = viewModel.transferConnectionContext else {
            return nil
        }
        return AuthorizedKeysInstaller(
            commandExecutor: SSHRemoteCommandExecutor(
                client: .shared,
                host: context.host,
                auth: context.auth,
                proxyHops: context.proxyHops,
                forwardAgent: context.forwardAgent,
                agentProvider: context.agentProvider,
                keepAliveInterval: context.keepAliveInterval
            )
        )
    }

    private func sendPendingShortcutSnippetIfPossible() {
        guard viewModel.isConnected,
              let snippetID = TermexShortcutRequestStore.consumePendingSnippetID(for: viewModel.server.id)
        else {
            return
        }
        let descriptor = FetchDescriptor<Snippet>(
            predicate: #Predicate { $0.id == snippetID }
        )
        guard let snippet = try? modelContext.fetch(descriptor).first else {
            return
        }
        runSnippet(snippet)
    }

    private func enqueueUpload(_ urls: [URL]) {
        guard let engine = requireTransferEngine(action: "Upload") else {
            return
        }
        let coordinator = UploadPickerCoordinator(engine: engine, resolveCWD: { resolvedRemoteCWD })
        coordinator.enqueue(urls)
        if let prompt = coordinator.warningPrompt {
            uploadWarningPrompt = prompt
        }
    }

    private func startDownload() {
        guard let engine = requireTransferEngine(action: "Download") else {
            return
        }
        let coordinator = DownloadCoordinator(engine: engine, resolveCWD: { resolvedRemoteCWD })
        guard coordinator.start(remotePath: downloadPath, defaultLocalDir: downloadsDirectory) else { return }
        downloadPath = ""
        showingDownloadPrompt = false
        showingTransfersSheet = true
    }

    private func installShellIntegration(rcPath: String, snippet: String) async throws -> String {
        guard let context = viewModel.transferConnectionContext else {
            throw ShellIntegrationInstallerError.missingAuthentication
        }
        let installer = ShellIntegrationInstaller(
            client: .shared,
            host: context.host,
            auth: context.auth,
            proxyHops: context.proxyHops,
            forwardAgent: context.forwardAgent,
            agentProvider: context.agentProvider,
            keepAliveInterval: context.keepAliveInterval
        )
        return try await installer.installIdempotent(rcPath: rcPath, snippet: snippet)
    }

    private func uninstallShellIntegration(rcPath: String) async throws -> String {
        guard let context = viewModel.transferConnectionContext else {
            throw ShellIntegrationInstallerError.missingAuthentication
        }
        let installer = ShellIntegrationInstaller(
            client: .shared,
            host: context.host,
            auth: context.auth,
            proxyHops: context.proxyHops,
            forwardAgent: context.forwardAgent,
            agentProvider: context.agentProvider,
            keepAliveInterval: context.keepAliveInterval
        )
        return try await installer.uninstall(rcPath: rcPath)
    }

    private func disconnectAndClose() {
        guard !isClosing else { return }
        isClosing = true
        let serverID = viewModel.server.id
        let dismissAction = dismiss
        let removeSession = {
            Task { @MainActor in
                await Task.yield()
                SessionStore.shared.remove(serverID: serverID)
            }
        }

        dismissAction()
        closeNavigation?()
        _ = removeSession()
    }

    private func prepareTranscriptExport() {
        let transcript = viewModel.terminalController.exportTranscript()
        guard !transcript.isEmpty else {
            viewModel.errorMessage = "The terminal transcript is empty."
            return
        }

        let safeServerName = viewModel.server.displayName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let fileName = "\(safeServerName)-transcript.txt"
        let baseDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let exportDirectory = baseDirectory.appendingPathComponent("TermexExports", isDirectory: true)
        let destination = exportDirectory.appendingPathComponent(fileName)

        do {
            try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
            try transcript.write(to: destination, options: .atomic)
            exportURL = destination
        } catch {
            viewModel.errorMessage = "Failed to export transcript: \(error.localizedDescription)"
        }
    }

    private func prepareDiagnosticsExport() {
        do {
            exportURL = try DiagnosticsArchiveBuilder.buildArchive(
                for: DiagnosticsArchiveRequest(
                    scopeName: viewModel.server.displayName,
                    serverID: viewModel.server.id,
                    connectionReport: viewModel.connectionReport,
                    transcript: viewModel.terminalController.exportTranscript()
                )
            )
        } catch {
            viewModel.errorMessage = "Failed to create diagnostics bundle: \(error.localizedDescription)"
        }
    }

    private func cleanupExportURL() {
        if let exportURL {
            try? FileManager.default.removeItem(at: exportURL)
        }
        exportURL = nil
    }
}

private struct WebPreviewRequest: Identifiable {
    let id = UUID()
    let url: URL
}

private struct TerminalActionsSheet: View {
    private var theme: TerminalColorScheme { AppSettings.shared.terminalColorScheme }

    let onPalette: () -> Void
    let onConnectionReport: () -> Void
    let onForwards: () -> Void
    let onFiles: () -> Void
    let onSnippets: () -> Void
    let onInstallKey: () -> Void
    let onShareDiagnostics: () -> Void
    let onExportTranscript: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Terminal Actions")
                    .font(TermexDesign.Typography.sheetTitle)
                    .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))

                VStack(spacing: 8) {
                    actionButton("Command Palette", systemName: "command", action: onPalette)
                    actionButton("Connection Report", systemName: "waveform.path.ecg", action: onConnectionReport)
                    actionButton("Port Forwards", systemName: "arrow.triangle.branch", action: onForwards)
                    actionButton("Remote Files", systemName: "folder", action: onFiles)
                    actionButton("Snippets", systemName: "text.badge.plus", action: onSnippets)
                    actionButton("Install Public Key", systemName: "key", action: onInstallKey)
                    actionButton("Share Diagnostics", systemName: "square.and.arrow.up", action: onShareDiagnostics)
                    actionButton("Export Transcript", systemName: "doc.text", action: onExportTranscript)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 24)
        }
    }

    private func actionButton(_ title: String, systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemName)
                    .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
                    .frame(width: 24)
                Text(title)
                    .font(TermexDesign.Typography.body.weight(.medium))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(TermexDesign.Typography.helper.weight(.bold))
                    .foregroundStyle(Color(uiColor: theme.chromeSecondaryColor))
            }
            .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
            .padding(.horizontal, 14)
            .frame(height: 44)
            .termexGlassSurface(cornerRadius: 14, tint: Color(uiColor: theme.chromeElevatedColor), interactive: true)
        }
        .buttonStyle(.plain)
    }
}

private struct CommandPaletteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \ServerProfile.name) private var servers: [ServerProfile]
    @Query(sort: [SortDescriptor(\Snippet.sortOrderValue), SortDescriptor(\Snippet.createdAt, order: .reverse)])
    private var snippets: [Snippet]
    var transferEngine: TransferEngine
    let server: ServerProfile
    let onSnippet: (Snippet) -> Void
    let onFiles: () -> Void
    let onForwards: () -> Void
    let onTransfers: () -> Void
    @State private var query = ""

    private var theme: TerminalColorScheme { AppSettings.shared.terminalColorScheme }

    var body: some View {
        NavigationStack {
            List {
                ForEach(rankedItems) { item in
                    Button {
                        run(item)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: icon(for: item.category))
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title)
                                    .lineLimit(1)
                                Text(item.subtitle)
                                    .font(TermexDesign.Typography.helper)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("Command Palette")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationBackground(Color(uiColor: theme.chromeBackgroundColor))
    }

    private var rankedItems: [CommandPaletteItem] {
        CommandPaletteRanker.rankedItems(
            query: query,
            items: CommandPaletteIndex.build(
                servers: servers,
                snippets: snippets,
                recentCommands: SessionEventStore.shared.recentEvents(for: server.id, limit: 12),
                transfers: transferEngine.active + transferEngine.recent,
                forwards: server.portForwards
            )
        )
    }

    private func run(_ item: CommandPaletteItem) {
        if item.id.hasPrefix("snippet:"),
           let id = UUID(uuidString: String(item.id.dropFirst("snippet:".count))),
           let snippet = snippets.first(where: { $0.id == id }) {
            onSnippet(snippet)
            dismiss()
            return
        }
        switch item.category {
        case .transfer:
            onTransfers()
        case .forward:
            onForwards()
        case .setting where item.id == "setting:known-hosts":
            onFiles()
        default:
            break
        }
        dismiss()
    }

    private func icon(for category: CommandPaletteCategory) -> String {
        switch category {
        case .server: return "server.rack"
        case .snippet: return "text.badge.plus"
        case .recentCommand: return "clock"
        case .transfer: return "arrow.up.arrow.down"
        case .forward: return "arrow.triangle.branch"
        case .setting: return "gearshape"
        }
    }
}

private struct KeyDeploymentSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]
    let installer: AuthorizedKeysInstaller
    @State private var selectedKeychainID: String?
    @State private var message: String?
    @State private var isInstalling = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Key") {
                    if keys.isEmpty {
                        ContentUnavailableView(
                            "No Keys",
                            systemImage: "key",
                            description: Text("Generate or import a key first.")
                        )
                    } else {
                        Picker("Public Key", selection: $selectedKeychainID) {
                            Text("Choose key").tag(String?.none)
                            ForEach(keys) { key in
                                Text(key.displayName).tag(Optional(key.keychainID))
                            }
                        }
                    }
                }

                if let message {
                    Section {
                        Text(message)
                            .foregroundStyle(message.hasPrefix("Failed") ? .red : .secondary)
                    }
                }
            }
            .navigationTitle("Install Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await install() }
                    } label: {
                        if isInstalling {
                            ProgressView()
                        } else {
                            Text("Install")
                        }
                    }
                    .disabled(isInstalling || selectedPublicKeyLine == nil)
                }
            }
            .onAppear {
                selectedKeychainID = selectedKeychainID ?? keys.first(where: { $0.publicKeyData != nil })?.keychainID
            }
        }
    }

    private var selectedKey: KeyRecord? {
        guard let selectedKeychainID else { return nil }
        return keys.first { $0.keychainID == selectedKeychainID }
    }

    private var selectedPublicKeyLine: String? {
        guard let key = selectedKey,
              let publicKeyData = key.publicKeyData
        else {
            return nil
        }
        return [key.keyType, publicKeyData.base64EncodedString(), key.comment ?? key.displayName]
            .joined(separator: " ")
    }

    private func install() async {
        guard let publicKey = selectedPublicKeyLine else { return }
        isInstalling = true
        message = nil
        defer { isInstalling = false }

        do {
            message = try await installer.install(publicKey: publicKey)
        } catch {
            message = "Failed: \(error.localizedDescription)"
        }
    }
}
