import Combine
import Foundation
import SSHCore
import SwiftData
import SwiftUI
import TerminalKit
import UniformTypeIdentifiers

/// Entry point for a full-screen terminal. The surface gate checks the session limit before any
/// connectable model exists, and lets only the owning window render the surface.
struct TerminalScreen: View {
    private let server: ServerProfile
    private let closeNavigation: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.termexSceneID) private var sceneID
    /// The session chosen in the title menu, shown here in place of `server`.
    @State private var chosenServer: ServerProfile?

    init(server: ServerProfile, closeNavigation: (() -> Void)? = nil) {
        self.server = server
        self.closeNavigation = closeNavigation
    }

    var body: some View {
        let shown = chosenServer ?? server
        TerminalSurfaceGate(server: shown, onBackToLibrary: backToLibrary) { viewModel in
            TerminalSessionScreen(viewModel: viewModel, closeNavigation: closeNavigation, onShowSession: showSession)
        }
        .id(shown.id)
        .onReceive(
            NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)
        ) { _ in
            returnToRouteIfAsked()
        }
    }

    /// Shows another running session in this window. The one shown until now keeps running.
    private func showSession(_ next: ServerProfile, takesKeyboard: Bool) {
        // Saved first: from here on, a route back to `server` can only be a new request for it.
        RootRoutePersistence.save(.server(next.id), scene: sceneID)
        chosenServer = next
        guard takesKeyboard else { return }
        let id = next.id
        Task { @MainActor in
            // The new terminal has to be on screen before it can take the keyboard.
            try? await Task.sleep(for: .milliseconds(300))
            guard chosenServer?.id == id, SessionStore.shared.ownerScene(of: id) == sceneID else { return }
            SessionStore.shared.existingViewModel(for: id)?.terminalController.becomeFirstResponder()
        }
    }

    /// A shortcut or a link can ask the library for the server that this screen was opened with. The library
    /// does not know of the session chosen here, so its navigation stays the same and only the saved route tells.
    private func returnToRouteIfAsked() {
        guard let chosenServer, chosenServer.id != server.id else { return }
        let route = RootRoutePersistence.load(scene: sceneID)
        if route.kind == .server, route.id == server.id {
            self.chosenServer = nil
        }
    }

    /// Leaves this window's view of the terminal. The session keeps running.
    private func backToLibrary() {
        RootRoutePersistence.clear(scene: sceneID)
        dismiss()
        closeNavigation?()
    }
}

struct TerminalSessionScreen: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.termexSceneID) private var sceneID
    private var viewModel: TerminalSessionViewModel
    @State private var showingForwards = false
    @State private var showingSnippets = false
    @State private var snippetToFill: Snippet?
    @State private var pendingSnippet: Snippet?
    @State private var showingConnectionReport = false
    @State private var showingSearch = false
    @State private var showingActions = false
    @State private var showingPalette = false
    @State private var pendingActionsRoute: TerminalActionsRoute?
    @State private var pendingPaletteRoute: CommandPaletteRoute?
    @State private var paletteDestination: CommandPaletteRoute?
    @State private var showingTransfersSheet = false
    @State private var showingUploadImporter = false
    @State private var showingRemoteFiles = false
    @State private var showingKeyDeployment = false
    @State private var showingShellIntegrationOffer = false
    @State private var uploadCoordinator = UploadPickerCoordinator()
    @State private var exportURL: URL?
    @State private var isPreparingDiagnostics = false
    @State private var webPreviewRequest: WebPreviewRequest?
    @State private var pendingWebPreviewURL: URL?
    @State private var isClosing = false
    /// Asks tmux for the shell's folder while the user picks the files to upload.
    @State private var tmuxFolder: Task<String?, Never>?
    private let closeNavigation: (() -> Void)?
    private let onShowSession: (_ server: ServerProfile, _ takesKeyboard: Bool) -> Void
    private var theme: TerminalColorScheme {
        AppSettings.shared.terminalColorScheme
    }

    /// Files target in the accessory row. Reading the engine here keeps its progress live in the row.
    private var filesControl: ExtraKeysFilesControl {
        ExtraKeysFilesControl(
            transfersAvailable: transfersAvailable,
            progress: transferProgress,
            reportsFolder: viewModel.terminalController.remoteCWD != nil,
            onUpload: {
                tmuxFolder = askTmuxForFolder()
                showingUploadImporter = true
            },
            onBrowse: { showingRemoteFiles = true },
            onQueue: { showingTransfersSheet = true },
            onShellIntegration: { showingShellIntegrationOffer = true }
        )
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

    /// This server's transfer engine, if there is one. A view body only looks it up: a new engine starts
    /// the transfers left over from last time, so it is created from a live connection, not before.
    private var existingTransferEngine: TransferEngine? {
        let serverID = viewModel.server.id.uuidString
        return TransferEngineRegistry.shared.engineList.first { $0.serverID == serverID }
    }

    private var transferProgress: Double? {
        guard let engine = existingTransferEngine else {
            return TransferProgressSummary.fraction(for: TransferUITestFixtures.active)
        }
        return TransferProgressSummary.fraction(engine: engine)
    }

    private func currentTransferEngine() -> TransferEngine? {
        guard let context = viewModel.transferConnectionContext else {
            return nil
        }
        return transferEngine(for: context)
    }

    /// Single entry point for running a snippet. One that needs values, or whose lines would run although it
    /// is only typed, is shown first; everything else is sent immediately.
    private func runSnippet(_ snippet: Snippet) {
        TermexTelemetry.feature(.snippets)
        if snippetAsksFirst(snippet, in: viewModel) {
            snippetToFill = snippet
        } else {
            sendSnippet(
                command: SnippetPlaceholders.substitute(snippet.command, values: [:]),
                insertMode: snippet.insertMode,
                sendMode: snippet.sendMode
            )
        }
    }

    /// Shared send path for this session. A disconnected session reports instead of dropping the text.
    private func sendSnippet(command: String, insertMode: SnippetInsertMode, sendMode: SnippetSendMode) {
        let report = deliverSnippetPayload(
            snippetPayload(command: command, insertMode: insertMode, sendMode: sendMode),
            to: [SnippetDeliveryTarget(
                id: viewModel.server.id,
                label: viewModel.server.displayName,
                target: SessionSnippetTarget(viewModel)
            )]
        )
        if !report.isComplete {
            viewModel.errorMessage = report.summary
        }
    }

    /// Runs the snippet chosen in a sheet once that sheet has gone.
    private func runPendingSnippet() {
        guard let snippet = pendingSnippet else { return }
        pendingSnippet = nil
        runSnippet(snippet)
    }

    private func runPendingActionsRoute() {
        guard let route = pendingActionsRoute else { return }
        pendingActionsRoute = nil
        switch route {
        case .palette: showingPalette = true
        case .connectionReport: showingConnectionReport = true
        case .forwards: showingForwards = true
        case .files: showingRemoteFiles = true
        case .snippets: showingSnippets = true
        case .installKey: showingKeyDeployment = true
        case .shareDiagnostics: prepareDiagnosticsExport()
        case .exportTranscript: prepareTranscriptExport()
        case .clearScreen, .clearScrollback, .resetTerminal:
            // The view stays attached; focus goes back to it once the sheet has gone.
            let controller = viewModel.terminalController
            switch route {
            case .clearScreen: controller.clearScreen()
            case .clearScrollback: controller.clearScrollback()
            default: controller.resetTerminal()
            }
            controller.becomeFirstResponder()
        case .resetZoom:
            viewModel.terminalController.fontSizeOverride = nil
        case .useAsDefaultSize:
            // Saves this terminal's zoom as the default for every terminal.
            let controller = viewModel.terminalController
            if let size = controller.fontSizeOverride {
                AppSettings.shared.terminalFontSize = size
                controller.fontSizeOverride = nil
            }
        }
    }

    /// Acts on a palette choice once the palette has gone, so only one sheet is up.
    private func runPendingPaletteRoute() {
        guard let route = pendingPaletteRoute else { return }
        pendingPaletteRoute = nil
        switch route {
        case .reconnect:
            if !viewModel.isConnected {
                viewModel.recoveryActions(using: modelContext).reconnect()
            }
        default:
            paletteDestination = route
        }
    }

    private func requireTransferEngine(action: String) -> TransferEngine? {
        guard let engine = currentTransferEngine() else {
            viewModel.errorMessage = "\(action) is available after SSH authentication is complete."
            return nil
        }
        return engine
    }

    init(
        viewModel: TerminalSessionViewModel,
        closeNavigation: (() -> Void)? = nil,
        onShowSession: @escaping (_ server: ServerProfile, _ takesKeyboard: Bool) -> Void
    ) {
        self.closeNavigation = closeNavigation
        self.onShowSession = onShowSession
        self.viewModel = viewModel
    }

    var body: some View {
        Group {
            if isClosing {
                Color.clear
                    .accessibilityIdentifier("terminal.closing")
            } else {
                VStack(spacing: 0) {
                    TerminalSurfaceView(viewModel: viewModel, filesControl: filesControl)
                }
                .onChange(of: transfersAvailable, initial: true) { _, available in
                    if available { _ = currentTransferEngine() }
                }
            }
        }
        .terminalNavigationChrome(
            title: viewModel.title,
            subtitle: viewModel.isDemoSession ? "Simulated session" : nil,
            theme: theme
        )
        .toolbarTitleMenu { sessionMenu }
        .toolbar {
            TerminalSessionToolbar(
                isConnected: viewModel.isConnected,
                disconnectStopsCommands: viewModel.disconnectStopsCommands,
                onClose: { disconnectAndClose() },
                onBackToLibrary: { backToLibrary() },
                // The screen's Forwards sheet can open the web preview.
                onForwards: { showingForwards = true },
                onSearch: { showingSearch = true },
                onActions: { showingActions = true }
            )
        }
        .onAppear {
            Log.sessionDebug("terminal screen onAppear server id=\(viewModel.server.id.uuidString) name=\(viewModel.server.displayName)")
            RootRoutePersistence.save(.server(viewModel.server.id), scene: sceneID)
            viewModel.connect(using: modelContext)
        }
        .task(id: ShortcutSnippetDelivery.activeRequestID) {
            await ShortcutSnippetDelivery(
                viewModel: viewModel,
                modelContext: modelContext,
                run: runSnippet
            ).deliver()
        }
        .terminalAlerts(viewModel)
        .sheet(isPresented: $showingForwards, onDismiss: {
            // A sheet cannot present over another one, so the preview opens
            // once the Forwards sheet has gone.
            if let url = pendingWebPreviewURL {
                pendingWebPreviewURL = nil
                webPreviewRequest = WebPreviewRequest(url: url)
            }
        }) {
            ForwardsView(viewModel: viewModel) { url in
                // A start can still end while the sheet slides away; its preview must not open then.
                guard showingForwards else { return }
                pendingWebPreviewURL = url
                showingForwards = false
            }
        }
        .sheet(isPresented: $showingSnippets, onDismiss: runPendingSnippet) {
            NavigationStack {
                SnippetsView { snippet in
                    pendingSnippet = snippet
                }
            }
        }
        .sheet(item: $snippetToFill) { snippet in
            SnippetFillSheet(
                command: snippet.command,
                insertMode: snippet.insertMode,
                sendMode: snippet.sendMode,
                recipients: [SnippetRecipient(id: viewModel.server.id, label: viewModel.server.displayName)],
                defaultRecipientID: viewModel.server.id
            ) { filled, _ in
                sendSnippet(
                    command: filled,
                    insertMode: snippet.insertMode,
                    sendMode: snippet.sendMode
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
        .sheet(isPresented: $showingRemoteFiles) {
            if let browserViewModel = remoteFileBrowserViewModel() {
                RemoteFileBrowserSheet(viewModel: browserViewModel)
                    .onAppear { TermexTelemetry.feature(.sftp) }
            } else {
                NavigationStack {
                    ContentUnavailableView(
                        "Files Unavailable",
                        systemImage: "folder.badge.questionmark",
                        description: Text("Remote files are available after SSH authentication.")
                    )
                    .navigationTitle("Files")
                        .screenTitleStyle()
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
        .sheet(item: $uploadCoordinator.prompt) { prompt in
            PreTransferWarningSheet(
                prompt: prompt,
                onConfirm: { dontShowAgain, folder in
                    uploadCoordinator.confirm(dontShowAgain: dontShowAgain, folder: folder)
                },
                onCancel: {
                    uploadCoordinator.cancel()
                }
            )
        }
        .fileImporter(
            isPresented: $showingUploadImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            if case let .success(urls) = result {
                prepareUpload(urls)
            }
        }
        .sheet(isPresented: $showingShellIntegrationOffer) {
            ShellIntegrationOfferSheet(destination: remoteDestinationLabel) { rcPath, snippet in
                try await installShellIntegration(rcPath: rcPath, snippet: snippet)
            } onUninstall: { rcPath in
                try await uninstallShellIntegration(rcPath: rcPath)
            }
        }
        .sheet(isPresented: $showingKeyDeployment) {
            if let installer = authorizedKeysInstaller() {
                KeyDeploymentSheet(installer: installer, destination: remoteDestinationLabel)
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
        .sheet(isPresented: $showingActions, onDismiss: runPendingActionsRoute) {
            TerminalActionsSheet(hasZoom: viewModel.terminalController.fontSizeOverride != nil) { route in
                // Present the follow-up only after this sheet has gone.
                pendingActionsRoute = route
                showingActions = false
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingPalette, onDismiss: {
            runPendingSnippet()
            runPendingPaletteRoute()
        }) {
            CommandPaletteSheet(
                transferEngine: existingTransferEngine,
                server: viewModel.server,
                isConnected: viewModel.isConnected,
                onSnippet: { snippet in
                    pendingSnippet = snippet
                },
                onRoute: { route in
                    pendingPaletteRoute = route
                }
            )
        }
        .sheet(item: $paletteDestination) { route in
            CommandPaletteDestinationSheet(
                route: route,
                server: viewModel.server
            )
        }
        .overlay(alignment: .top) { diagnosticsProgress }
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
        .onKeyPress(.escape) {
            // A modal takes Escape. Otherwise the terminal's own key handling sends the single ESC;
            // sending one here too would deliver it twice.
            switch TerminalEscapeRoute.route(modalActive: modalActive) {
            case .dismissModal:
                dismissTopModal()
                return .handled
            case .passToTerminal:
                return .ignored
            }
        }
        .focusedSceneValue(\.terminalCommands, commandActions)
    }

    @ViewBuilder
    private var diagnosticsProgress: some View {
        if isPreparingDiagnostics {
            ProgressView("Preparing diagnostics…")
                .padding()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding()
        }
    }

    /// The running sessions, for the menu on the title. Reads the store only.
    @ViewBuilder
    private var sessionMenu: some View {
        Section("Sessions") {
            ForEach(SessionStore.shared.sessionServerIDs, id: \.self) { id in
                if let session = SessionStore.shared.existingViewModel(for: id) {
                    Button {
                        show(id)
                    } label: {
                        Text(session.server.displayName)
                        Text(session.connectionIndicator.accessibilityLabel)
                        if id == viewModel.server.id {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        }
        Button("All Servers", systemImage: "server.rack") { backToLibrary() }
    }

    private func show(_ id: UUID) {
        guard id != viewModel.server.id, !isClosing,
              let session = SessionStore.shared.existingViewModel(for: id) else { return }
        onShowSession(session.server, viewModel.terminalController.isKeyboardFocused)
    }

    /// Any sheet, cover, importer or prompt this screen has up.
    private var modalActive: Bool {
        viewModel.hasOpenPrompt || showingForwards || showingSnippets || snippetToFill != nil || showingConnectionReport
            || showingSearch || showingActions || showingPalette || paletteDestination != nil
            || showingTransfersSheet || showingUploadImporter || showingRemoteFiles
            || showingKeyDeployment || showingShellIntegrationOffer || exportURL != nil
            || webPreviewRequest != nil || uploadCoordinator.prompt != nil
    }

    /// Dismisses the topmost modal only.
    private func dismissTopModal() {
        if viewModel.dismissOpenPrompt() { return }
        if webPreviewRequest != nil { webPreviewRequest = nil }
        else if paletteDestination != nil { paletteDestination = nil }
        else if uploadCoordinator.prompt != nil { uploadCoordinator.cancel() }
        else if snippetToFill != nil { snippetToFill = nil }
        else if showingKeyDeployment { showingKeyDeployment = false }
        else if showingShellIntegrationOffer { showingShellIntegrationOffer = false }
        else if showingRemoteFiles { showingRemoteFiles = false }
        else if showingTransfersSheet { showingTransfersSheet = false }
        else if showingSearch { showingSearch = false }
        else if showingForwards { showingForwards = false }
        else if showingSnippets { showingSnippets = false }
        else if showingConnectionReport { showingConnectionReport = false }
        else if showingPalette { showingPalette = false }
        else if showingActions { showingActions = false }
        else if exportURL != nil { cleanupExportURL() }
        else if showingUploadImporter { showingUploadImporter = false }
    }

    /// What the Terminal menu and hardware shortcuts can do in this window. While a modal is up the
    /// terminal underneath is not the target, so nothing is offered.
    private var commandActions: TerminalCommandActions {
        TerminalCommandActions.offered(
            closeTitle: "Leave Terminal",
            isBlocked: modalActive || isClosing,
            isLocked: AppLockCoordinator.shared.isLocked,
            handlers: commandHandlers
        )
    }

    private func commandHandlers() -> [TerminalCommand: () -> Void] {
        let controller = viewModel.terminalController
        var handlers: [TerminalCommand: () -> Void] = [
            .closeTerminal: { backToLibrary() },
            .search: { showingSearch = true },
            .forwards: { showingForwards = true },
            .exportDiagnostics: { prepareDiagnosticsExport() },
            .clearScreen: { controller.clearScreen() },
            .clearScrollback: { controller.clearScrollback() },
            .resetTerminal: { controller.resetTerminal() }
        ]
        if !viewModel.isConnected {
            // The shared recovery action, as the reconnect buttons use.
            handlers[.reconnect] = { viewModel.recoveryActions(using: modelContext).reconnect() }
        }
        let sessions = SessionStore.shared.sessionServerIDs
        if let previous = TerminalSessionOrder.neighbour(of: viewModel.server.id, in: sessions, step: -1) {
            handlers[.previousSession] = { show(previous) }
        }
        if let next = TerminalSessionOrder.neighbour(of: viewModel.server.id, in: sessions, step: 1) {
            handlers[.nextSession] = { show(next) }
        }
        return handlers
    }

    private var currentRemoteCWD: String? {
        viewModel.terminalController.remoteCWD
    }

    private var resolvedRemoteCWD: String {
        // A folder on a second machine reached from the terminal means nothing on this connection.
        viewModel.terminalController.remoteCWDIsFromAnotherHost ? "~" : currentRemoteCWD ?? "~"
    }

    private var downloadsDirectory: URL {
        TransferEngine.downloadsFolder
    }

    private func remoteFileBrowserViewModel() -> RemoteFileBrowserViewModel? {
        guard let context = viewModel.transferConnectionContext, let engine = existingTransferEngine else {
            return nil
        }
        return RemoteFileBrowserViewModel(
            serverID: viewModel.server.id,
            initialPath: resolvedRemoteCWD,
            backend: viewModel.isDemoSession
                ? DemoRemoteFileBrowserBackend()
                : LiveRemoteFileBrowserBackend(context: context),
            transferEngine: engine,
            defaultLocalDir: downloadsDirectory,
            serverName: viewModel.server.name
        )
    }

    /// `user@host` of the live connection that remote changes would affect.
    private var remoteDestinationLabel: String {
        if let host = viewModel.transferConnectionContext?.host {
            return RemoteDestinationLabel.text(username: host.username, hostname: host.hostname, port: host.port)
        }
        let server = viewModel.server
        return RemoteDestinationLabel.text(username: server.username, hostname: server.hostname, port: server.port)
    }

    private func authorizedKeysInstaller() -> AuthorizedKeysInstaller? {
        guard let context = viewModel.transferConnectionContext else {
            return nil
        }
        return AuthorizedKeysInstaller(commandExecutor: context.commandExecutor)
    }

    /// tmux keeps the shell's folder reports to itself, so for a persistent session the folder is asked for on
    /// a channel of its own. Nil without tmux.
    private func askTmuxForFolder() -> Task<String?, Never>? {
        guard viewModel.establishedSessionKind == .persistentTmux,
              let executor = viewModel.transferConnectionContext?.commandExecutor else { return nil }
        let serverID = viewModel.server.id
        return Task { await TmuxPaneFolder.current(serverID: serverID, executor: executor) }
    }

    private func prepareUpload(_ urls: [URL]) {
        guard !urls.isEmpty, let engine = requireTransferEngine(action: "Upload") else {
            return
        }
        guard let question = tmuxFolder else {
            submitUpload(urls, engine: engine, destination: viewModel.uploadDestination)
            return
        }
        tmuxFolder = nil
        Task {
            let folder = await question.value
            submitUpload(
                urls,
                engine: engine,
                destination: viewModel.uploadDestination.insideTmux(paneFolder: folder)
            )
        }
    }

    /// Always asks first: the folder comes from the terminal's output or from the server, and the user has to see
    /// where the files go.
    private func submitUpload(_ urls: [URL], engine: TransferEngine, destination: UploadDestination) {
        guard !isClosing else { return }
        // Server, destination and selection are captured here and never resolved again.
        let result = uploadCoordinator.submit(
            urls: urls,
            engine: engine,
            serverName: viewModel.server.name,
            destination: destination,
            alwaysConfirm: true
        )
        if result == .rejected, !urls.isEmpty {
            viewModel.errorMessage = "Finish the upload that is waiting for confirmation first."
        }
    }

    private func installShellIntegration(rcPath: String, snippet: String) async throws -> String {
        guard let context = viewModel.transferConnectionContext else {
            throw ShellIntegrationInstallerError.missingAuthentication
        }
        return try await context.shellIntegrationInstaller.installIdempotent(rcPath: rcPath, snippet: snippet)
    }

    private func uninstallShellIntegration(rcPath: String) async throws -> String {
        guard let context = viewModel.transferConnectionContext else {
            throw ShellIntegrationInstallerError.missingAuthentication
        }
        return try await context.shellIntegrationInstaller.uninstall(rcPath: rcPath)
    }

    /// Leaves this window's view only. The session, and any tmux session on the server, keep running.
    private func backToLibrary() {
        guard !isClosing else { return }
        RootRoutePersistence.clear(scene: sceneID)
        dismiss()
        closeNavigation?()
    }

    /// Disconnects SSH and removes the session. A persistent tmux session keeps running on the server.
    private func disconnectAndClose() {
        guard !isClosing else { return }
        isClosing = true
        ShortcutSnippetDelivery.abandon(for: viewModel.server)
        // Otherwise the next launch opens this server and connects again.
        RootRoutePersistence.clear(scene: sceneID)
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

        do {
            exportURL = try TranscriptExport.write(transcript, fileName: "\(safeServerName)-transcript.txt")
        } catch {
            viewModel.errorMessage = "Failed to export transcript: \(error.localizedDescription)"
        }
    }

    private func prepareDiagnosticsExport() {
        guard !isPreparingDiagnostics else { return }
        isPreparingDiagnostics = true
        Task {
            defer { isPreparingDiagnostics = false }
            do {
                exportURL = try await DiagnosticsArchiveBuilder.buildArchiveInBackground(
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
    }

    private func cleanupExportURL() {
        if let exportURL {
            try? FileManager.default.removeItem(at: exportURL)
        }
        exportURL = nil
    }
}

extension TerminalInputRouter {
    /// A snippet's payload (`snippetPayload`: it ends with CR only when the snippet presses Enter). In Force
    /// Line Mode a snippet that is only typed joins the held line, and one that presses Enter sends the
    /// held line together with its own text.
    static func applySnippet(
        _ payload: String,
        bracketedPaste: Bool,
        state: inout TerminalInputModifierState,
        settings: TerminalRuntimeSettings
    ) -> ArraySlice<UInt8> {
        let bytes = snippetBytes(for: payload, bracketedPaste: bracketedPaste)
        guard settings.forceLineMode else { return bytes[...] }
        guard payload.utf8.last == 0x0D else {
            // Only text with a line break counts as a paste, as in `snippetBytes`.
            if payload.utf8.contains(0x0A) {
                state.appendLineModePaste(TerminalPaste(text: payload, bracketed: bracketedPaste))
            } else {
                state.appendLineModeText(payload)
            }
            return []
        }
        let heldLine = state.appendLineMode([0x0D], bracketedPaste: bracketedPaste).dropLast()
        return heldLine + bytes
    }
}

/// Gives a snippet to a session along the route of typed input, so that it cannot overtake a held line.
@MainActor
final class SessionSnippetTarget: SnippetDispatchTarget {
    private let viewModel: TerminalSessionViewModel

    init(_ viewModel: TerminalSessionViewModel) {
        self.viewModel = viewModel
    }

    var isConnected: Bool { viewModel.isConnected }

    func sendSnippetPayload(_ payload: String) {
        viewModel.sendSnippetPayload(payload)
    }
}

private extension TransferConnectionContext {
    var commandExecutor: SSHRemoteCommandExecutor {
        SSHRemoteCommandExecutor(
            client: .shared,
            host: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            keepAliveInterval: keepAliveInterval
        )
    }

    var shellIntegrationInstaller: ShellIntegrationInstaller {
        ShellIntegrationInstaller(
            client: .shared,
            host: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            keepAliveInterval: keepAliveInterval
        )
    }
}

private struct WebPreviewRequest: Identifiable {
    let id = UUID()
    let url: URL
}

enum TerminalActionsRoute: Hashable {
    case palette
    case connectionReport
    case forwards
    case files
    case snippets
    case installKey
    case shareDiagnostics
    case exportTranscript
    case clearScreen
    case clearScrollback
    case resetTerminal
    case resetZoom
    case useAsDefaultSize
}

private struct TerminalActionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let hasZoom: Bool
    @AppStorage(ExtraKeyLayout.collapsedDefaultsKey) private var accessoryCollapsed = false
    let onSelect: (TerminalActionsRoute) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("Terminal Tools") {
                    actionButton("Command Palette", systemName: "command", route: .palette)
                    actionButton("Snippets", systemName: "text.badge.plus", route: .snippets)
                    actionButton("Remote Files", systemName: "folder", route: .files)
                }
                Section {
                    Toggle("Hide Keys and Files Row", systemImage: "keyboard", isOn: $accessoryCollapsed)
                        .accessibilityIdentifier("terminal.actions.collapseAccessory")
                } header: {
                    Text("Accessory Row")
                } footer: {
                    Text("Applies while a hardware keyboard is connected, to give the terminal more rows. Turn it off to restore the row. Remote Files above stay available.")
                }
                Section {
                    actionButton("Port Forwards", systemName: "arrow.triangle.branch", route: .forwards)
                    actionButton("Install Public Key", systemName: "key", route: .installKey)
                } header: {
                    Text("Changes on the Server")
                } footer: {
                    Text("Port Forwards opens ports through this connection. Install Public Key changes the server account and asks you to confirm it first.")
                }
                Section {
                    actionButton("Clear Screen", systemName: "rectangle.dashed", route: .clearScreen)
                    actionButton("Clear Scrollback", systemName: "text.line.first.and.arrowtriangle.forward", route: .clearScrollback)
                    actionButton("Reset Terminal", systemName: "arrow.counterclockwise.circle", route: .resetTerminal)
                } header: {
                    Text("Terminal Display")
                } footer: {
                    Text("Clear Screen keeps history. Clear Scrollback keeps the screen. Reset Terminal clears both and restores terminal modes. The session stays connected.")
                }
                Section("Text Size") {
                    actionButton("Reset Zoom", systemName: "arrow.counterclockwise", route: .resetZoom)
                        .disabled(!hasZoom)
                    actionButton("Use as Default Size", systemName: "textformat.size", route: .useAsDefaultSize)
                        .disabled(!hasZoom)
                }
                Section {
                    actionButton("Connection Report", systemName: "waveform.path.ecg", route: .connectionReport)
                    labelledShareButton(
                        "Export Transcript",
                        detail: "Shares the terminal text from this session as a plain text file. It is not redacted.",
                        systemName: "doc.text",
                        route: .exportTranscript
                    )
                    labelledShareButton(
                        "Share Diagnostics",
                        detail: "Shares a redacted bundle of logs, session events and this connection's report for support. Includes the transcript, redacted.",
                        systemName: "square.and.arrow.up",
                        route: .shareDiagnostics
                    )
                } header: {
                    Text("Support and Sharing")
                } footer: {
                    Text("Sharing opens the system share sheet next, where you choose the destination. Server archives are shared from Settings > Server Transfer.")
                }
            }
            .tint(.primary)
            .navigationTitle("Terminal Actions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(role: .close) {
                        dismiss()
                    }
                }
            }
        }
    }

    private func labelledShareButton(
        _ title: String,
        detail: String,
        systemName: String,
        route: TerminalActionsRoute
    ) -> some View {
        Button { onSelect(route) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Label(title, systemImage: systemName)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func actionButton(_ title: String, systemName: String, route: TerminalActionsRoute) -> some View {
        Button(title, systemImage: systemName) { onSelect(route) }
    }
}

enum CommandPaletteSetting: String, Hashable {
    case colourScheme
    case keys
    case knownHosts

    init?(itemID: String) {
        switch itemID {
        case "setting:theme": self = .colourScheme
        case "setting:keys": self = .keys
        case "setting:known-hosts": self = .knownHosts
        default: return nil
        }
    }
}

enum CommandPaletteRoute: Identifiable, Hashable {
    case reconnect
    case setting(CommandPaletteSetting)
    case transfer(UUID)
    case forward(UUID)
    case event(UUID)

    var id: String {
        switch self {
        case .reconnect: return "reconnect"
        case let .setting(setting): return "setting:\(setting.rawValue)"
        case let .transfer(id): return "transfer:\(id.uuidString)"
        case let .forward(id): return "forward:\(id.uuidString)"
        case let .event(id): return "event:\(id.uuidString)"
        }
    }
}

private struct CommandPaletteDestinationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let route: CommandPaletteRoute
    let server: ServerProfile

    var body: some View {
        NavigationStack {
            content
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch route {
        case let .setting(setting):
            switch setting {
            case .colourScheme: ColorSchemePickerView()
            case .keys: KeysView()
            case .knownHosts: KnownHostsView().navigationTitle("Known Hosts")
            }
        case let .transfer(id):
            if let record = transferRecord(id) {
                List {
                    TransferRowView(
                        registry: .shared,
                        record: record,
                        onCancel: { engine(for: record)?.cancel(recordID: record.id) },
                        onRetry: { engine(for: record)?.retry(record) },
                        onRemove: { engine(for: record)?.remove(recordID: record.id) }
                    )
                }
                .navigationTitle("Transfer")
            } else {
                unavailable("Transfer Unavailable", "This transfer is no longer available.", "arrow.up.arrow.down")
            }
        case let .forward(id):
            if let forward = server.portForwards.first(where: { $0.id == id }) {
                List {
                    LabeledContent("Type", value: forward.type.label)
                    LabeledContent("Bind", value: "\(forward.bindAddress):\(forward.bindPort)")
                    LabeledContent("Target", value: "\(forward.targetAddress):\(forward.targetPort)")
                }
                .navigationTitle(forward.summary)
                .navigationBarTitleDisplayMode(.inline)
            } else {
                unavailable("Forward Unavailable", "This port forward is no longer available.", "arrow.triangle.branch")
            }
        case let .event(id):
            if let event = SessionEventStore.shared.recentEvents(for: server.id, limit: 500).first(where: { $0.id == id }) {
                List {
                    LabeledContent("Event", value: event.message)
                    LabeledContent("State", value: event.state)
                    LabeledContent("Source", value: event.subsystem)
                    LabeledContent("Time", value: event.timestamp.formatted(date: .abbreviated, time: .standard))
                    if let code = event.errorCode {
                        LabeledContent("Error code", value: code)
                    }
                }
                .navigationTitle("Session Event")
                .navigationBarTitleDisplayMode(.inline)
            } else {
                unavailable("Event Unavailable", "This session event is no longer available.", "clock")
            }
        case .reconnect:
            EmptyView()
        }
    }

    private func unavailable(_ title: String, _ message: String, _ icon: String) -> some View {
        ContentUnavailableView(title, systemImage: icon, description: Text(message))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }

    private func transferRecord(_ id: UUID) -> TransferRecord? {
        let registry = TransferEngineRegistry.shared
        return (registry.activeAcrossAllServers + registry.recentAcrossAllServers).first {
            $0.id == id && $0.serverID == server.id.uuidString
        }
    }

    private func engine(for record: TransferRecord) -> TransferEngine? {
        TransferEngineRegistry.shared.engineList.first { $0.serverID == record.serverID }
    }
}

private struct CommandPaletteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \ServerProfile.name) private var servers: [ServerProfile]
    @Query(sort: [SortDescriptor(\Snippet.sortOrderValue), SortDescriptor(\Snippet.createdAt, order: .reverse)])
    private var snippets: [Snippet]
    /// Nil until this server has connected once since launch.
    var transferEngine: TransferEngine?
    let server: ServerProfile
    let isConnected: Bool
    let onSnippet: (Snippet) -> Void
    let onRoute: (CommandPaletteRoute) -> Void
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                let items = rankedItems
                if items.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
                ForEach(items) { item in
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
                                    .foregroundStyle(Color.primary.opacity(0.76))
                                    .lineLimit(1)
                            }
                        }
                        .foregroundStyle(Color.primary)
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
    }

    private var rankedItems: [CommandPaletteItem] {
        CommandPaletteRanker.rankedItems(
            query: query,
            items: CommandPaletteIndex.build(
                servers: servers,
                snippets: snippets,
                sessionEvents: SessionEventStore.shared.recentEvents(for: server.id, limit: 12),
                transfers: (transferEngine.map { $0.active + $0.recent } ?? []).filter { $0.serverID == server.id.uuidString },
                forwards: server.portForwards,
                currentServerID: server.id,
                currentServerConnected: isConnected
            )
        )
    }

    private func run(_ item: CommandPaletteItem) {
        let route: CommandPaletteRoute?
        switch item.category {
        case .snippet:
            if let id = uuid(item, prefix: "snippet:"),
               let snippet = snippets.first(where: { $0.id == id }) {
                onSnippet(snippet)
            }
            route = nil
        case .server:
            route = .reconnect
        case .setting:
            route = CommandPaletteSetting(itemID: item.id).map(CommandPaletteRoute.setting)
        case .transfer:
            route = uuid(item, prefix: "transfer:").map(CommandPaletteRoute.transfer)
        case .forward:
            route = uuid(item, prefix: "forward:").map(CommandPaletteRoute.forward)
        case .sessionEvent:
            route = uuid(item, prefix: "event:").map(CommandPaletteRoute.event)
        }
        if let route { onRoute(route) }
        dismiss()
    }

    private func uuid(_ item: CommandPaletteItem, prefix: String) -> UUID? {
        guard item.id.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(item.id.dropFirst(prefix.count)))
    }

    private func icon(for category: CommandPaletteCategory) -> String {
        switch category {
        case .server: return "server.rack"
        case .snippet: return "text.badge.plus"
        case .sessionEvent: return "clock"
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
    let destination: String
    @State private var selectedKeychainID: String?
    @State private var publicKey: InstallablePublicKey?
    @State private var needsPassphrase = false
    @State private var passphrase = ""
    @State private var message: String?
    @State private var messageIsFailure = false
    @State private var isInstalling = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(destination)
                        .textSelection(.enabled)
                } header: {
                    Text("Destination")
                } footer: {
                    Text("Adds the selected public key to authorized_keys for this account on the server. Your private key stays on this device.")
                }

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
                        if needsPassphrase {
                            SecureField("Passphrase", text: $passphrase)
                            Button("Unlock Key") {
                                Task { await loadPublicKey(typedPassphrase: passphrase) }
                            }
                            .disabled(passphrase.isEmpty)
                        }
                        if let publicKey {
                            LabeledContent("Fingerprint") {
                                Text("SHA256:\(publicKey.fingerprint)")
                                    .font(.footnote.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }

                if let message {
                    Section {
                        Text(message)
                            .foregroundStyle(messageIsFailure ? .red : .secondary)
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
                            Text("Install on Server")
                        }
                    }
                    .disabled(isInstalling || publicKey == nil)
                }
            }
            .onAppear {
                selectedKeychainID = selectedKeychainID ?? keys.first(where: { $0.publicKeyData != nil })?.keychainID
            }
            .task(id: selectedKeychainID) {
                passphrase = ""
                await loadPublicKey()
            }
        }
    }

    private var selectedKey: KeyRecord? {
        guard let selectedKeychainID else { return nil }
        return keys.first { $0.keychainID == selectedKeychainID }
    }

    /// Reads the key from its private half: the stored public key is only what the imported file claimed.
    private func loadPublicKey(typedPassphrase: String? = nil) async {
        publicKey = nil
        message = nil
        messageIsFailure = false
        guard let key = selectedKey else {
            needsPassphrase = false
            return
        }
        let keychainID = key.keychainID
        let comment = key.comment ?? key.displayName
        let passphrase = typedPassphrase
            ?? KeyUnlockCache.shared.passphrase(for: keychainID)
            ?? loadSecureString(id: key.passphraseKeychainID)
        let result = await Task.detached(priority: .userInitiated) {
            Result {
                try InstallablePublicKey(
                    keyData: SecureStoreAdapter.live.read(keychainID),
                    passphrase: passphrase,
                    comment: comment
                )
            }
        }.value
        guard selectedKeychainID == keychainID else { return }
        switch result {
        case .success(let installable):
            publicKey = installable
            needsPassphrase = false
        case .failure(let error):
            if (error as? OpenSSHKeyParserError) == .encryptedKeyUnsupported {
                needsPassphrase = true
                return
            }
            needsPassphrase = (error as? OpenSSHKeyFileError) == .wrongPassphrase
            messageIsFailure = true
            message = error.localizedDescription
        }
    }

    private func install() async {
        guard let publicKey else { return }
        isInstalling = true
        message = nil
        messageIsFailure = false
        defer { isInstalling = false }

        do {
            let output = try await installer.install(publicKey: publicKey.line)
            message = "Key installed for \(destination). \(output)"
        } catch {
            messageIsFailure = true
            message = "Couldn't install the key for \(destination). \(error.localizedDescription)"
        }
    }
}
