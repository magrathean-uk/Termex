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
    @State private var showingConnectionReport = false
    @State private var showingSearch = false
    @State private var showingActions = false
    @State private var showingTransfersSheet = false
    @State private var showingUploadImporter = false
    @State private var showingDownloadPrompt = false
    @State private var showingShellIntegrationOffer = false
    @State private var downloadPath = ""
    @State private var uploadWarningPrompt: UploadPickerCoordinator.WarningPrompt?
    @State private var exportURL: URL?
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

    private func requireTransferEngine(action: String) -> TransferEngine? {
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
                    }, onShowSearch: {
                        showingSearch = true
                    }, onShowActions: {
                        showingActions = true
                    }, onUpload: {
                        showingUploadImporter = true
                    }, onDownload: {
                        showingDownloadPrompt = true
                    }, transfersAvailable: transfersAvailable)

                    TerminalTransferChrome(
                        engine: transferChromeEngine,
                        transfersAvailable: transfersAvailable,
                        remoteCWD: viewModel.terminalController.remoteCWD,
                        onPlus: { showingUploadImporter = true },
                        onDownload: { showingDownloadPrompt = true },
                        onCWDInfoTap: { showingShellIntegrationOffer = true },
                        onProgressTap: { showingTransfersSheet = true }
                    )
                }
            }
        }
        .navigationTitle(viewModel.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            Log.sessionDebug("terminal screen onAppear server id=\(viewModel.server.id.uuidString) name=\(viewModel.server.displayName)")
            RootRoutePersistence.save(.server(viewModel.server.id))
            viewModel.connect(using: modelContext)
        }
        .terminalAlerts(viewModel, onReconnect: {
            viewModel.requestReconnect(using: modelContext)
        })
        .sheet(isPresented: $showingForwards) {
            ForwardsView(viewModel: viewModel)
        }
        .sheet(isPresented: $showingSnippets) {
            SnippetsView { snippet in
                viewModel.sendSnippetPayload(
                    snippetPayload(
                        command: snippet.command,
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
        .sheet(isPresented: $showingTransfersSheet) {
            TransfersSheet(registry: .shared, serverFilter: viewModel.server.id.uuidString)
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
        .sheet(isPresented: $showingActions) {
            TerminalActionsSheet(
                onConnectionReport: {
                    showingActions = false
                    showingConnectionReport = true
                },
                onForwards: {
                    showingActions = false
                    showingForwards = true
                },
                onSnippets: {
                    showingActions = false
                    showingSnippets = true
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
            .presentationDetents([.height(360)])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(30)
            .presentationBackground(Color(uiColor: theme.chromeBackgroundColor).opacity(0.94))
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

private struct TerminalActionsSheet: View {
    private var theme: TerminalColorScheme { AppSettings.shared.terminalColorScheme }

    let onConnectionReport: () -> Void
    let onForwards: () -> Void
    let onSnippets: () -> Void
    let onShareDiagnostics: () -> Void
    let onExportTranscript: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Terminal Actions")
                .font(.headline.weight(.semibold))
                .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))

            VStack(spacing: 8) {
                actionButton("Connection Report", systemName: "waveform.path.ecg", action: onConnectionReport)
                actionButton("Port Forwards", systemName: "arrow.triangle.branch", action: onForwards)
                actionButton("Snippets", systemName: "text.badge.plus", action: onSnippets)
                actionButton("Share Diagnostics", systemName: "square.and.arrow.up", action: onShareDiagnostics)
                actionButton("Export Transcript", systemName: "doc.text", action: onExportTranscript)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 20)
        .padding(.bottom, 24)
    }

    private func actionButton(_ title: String, systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemName)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 24)
                Text(title)
                    .font(.body.weight(.medium))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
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
