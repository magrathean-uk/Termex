import GameController
import SSHCore
import SwiftData
import SwiftUI
import TerminalKit
import UIKit

/// The recovery choices a terminal offers. Pane and full screen both use
/// these, so a visible button always has the same working action.
struct TerminalRecoveryActions {
    let reconnect: () -> Void
    let reconnectWithoutTmux: () -> Void
    let startNewTmuxSession: () -> Void
}

extension TerminalSessionViewModel {
    /// Each action runs the full reconnect, including the wait for the old connection to close.
    func recoveryActions(using modelContext: ModelContext) -> TerminalRecoveryActions {
        TerminalRecoveryActions(
            reconnect: { [self] in requestReconnect(using: modelContext) },
            reconnectWithoutTmux: { [self] in requestReconnectWithoutTmux(using: modelContext) },
            startNewTmuxSession: { [self] in requestStartNewTmuxSession(using: modelContext) }
        )
    }
}

extension TerminalSessionViewModel {
    /// Disconnecting ends a plain remote shell and whatever runs in it. A persistent tmux session
    /// keeps running on the server; local and demo terminals have no remote work to lose.
    var disconnectStopsCommands: Bool {
        isConnected && establishedSessionKind == .plainShell
    }
}

struct TerminalSurfaceView: View {
    var viewModel: TerminalSessionViewModel
    @Environment(\.modelContext) private var modelContext
    private var settings = AppSettings.shared
    @State private var pinchBaseFontSize: Double?
    @State private var pendingLink: PendingLink?
    @State private var awakeToken = UUID()
    @Environment(\.scenePhase) private var scenePhase
    var showExtraKeys: Bool = true
    var filesControl: ExtraKeysFilesControl?
    @AppStorage(ExtraKeyLayout.collapsedDefaultsKey) private var accessoryCollapsed = false
    @State private var hardwareKeyboardConnected = GCKeyboard.coalesced != nil
    private var accessoryVisible: Bool {
        showExtraKeys && ExtraKeyLayout.isAccessoryVisible(
            collapsed: accessoryCollapsed,
            hardwareKeyboardConnected: hardwareKeyboardConnected
        )
    }
    private var theme: TerminalColorScheme {
        settings.terminalColorScheme
    }
    private var recovery: TerminalRecoveryActions {
        viewModel.recoveryActions(using: modelContext)
    }

    /// A link that waits for the user's consent.
    private struct PendingLink {
        let url: URL
        /// True when the text on screen names a different address.
        let isDisguised: Bool

        var message: String {
            isDisguised
                ? "The text on screen shows a different address. This link opens:\n\n\(url.absoluteString)"
                : url.absoluteString
        }
    }

    init(
        viewModel: TerminalSessionViewModel,
        showExtraKeys: Bool = true,
        filesControl: ExtraKeysFilesControl? = nil
    ) {
        self.viewModel = viewModel
        self.showExtraKeys = showExtraKeys
        self.filesControl = filesControl
    }

    @ViewBuilder
    private var statusInset: some View {
        if let status = viewModel.viewState.statusText {
            HStack(spacing: 8) {
                if viewModel.viewState.showsProgress {
                    ProgressView()
                        .controlSize(.small)
                }
                if let badge = viewModel.viewState.sessionBadge {
                    StatusBadge(text: badge.label, color: badge.color)
                }
                Text(status)
                    .font(TermexDesign.Typography.helper)
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("terminal.connectionStatus")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .environment(\.colorScheme, theme.preferredChromeColorScheme)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var recoveryInset: some View {
        if viewModel.showReconnectPrompt || viewModel.pendingTmuxFailure != nil {
            GlassEffectContainer(spacing: 10) {
                VStack(spacing: 10) {
                    Button {
                        viewModel.showReconnectPrompt = false
                        recovery.reconnect()
                    } label: {
                        Label("Reconnect", systemImage: "arrow.clockwise")
                    }
                    .termexPrimaryAction()
                    .accessibilityLabel("Reconnect to server")
                    .accessibilityHint("Double tap to reconnect the SSH session")

                    if viewModel.canStartNewTmuxSession {
                        Button {
                            recovery.startNewTmuxSession()
                        } label: {
                            Label("Start New tmux Session", systemImage: "plus.rectangle.on.rectangle")
                        }
                        .termexSecondaryAction()
                        .accessibilityIdentifier("terminal.startNewTmuxSession")
                        .accessibilityHint("The saved tmux session has ended. Starts a new one.")
                    }

                    if viewModel.canRetryWithoutTmux {
                        Button {
                            recovery.reconnectWithoutTmux()
                        } label: {
                            Label("Connect Without tmux", systemImage: "terminal")
                        }
                        .termexSecondaryAction()
                        .accessibilityIdentifier("terminal.reconnectWithoutTmux")
                    }
                }
            }
            .environment(\.colorScheme, theme.preferredChromeColorScheme)
            .frame(maxWidth: 280)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        }
    }

    var body: some View {
        let runtimeSettings = viewModel.runtimeSettings
        let input = viewModel.input
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                TerminalEmulatorView(
                    controller: viewModel.terminalController,
                    fontName: settings.terminalFontName,
                    fontSize: CGFloat(viewModel.terminalController.effectiveFontSize(default: settings.terminalFontSize)),
                    foregroundColor: settings.terminalColorScheme.foregroundColor,
                    backgroundColor: settings.terminalColorScheme.backgroundColor,
                    palette: settings.terminalColorScheme.terminalPalette,
                    rendererBackend: settings.terminalRenderingBackend,
                    allowMouseReporting: runtimeSettings.mouseReporting,
                    optionAsMetaKey: runtimeSettings.optionAsMeta,
                    allowClipboardWriting: runtimeSettings.allowClipboardWriting,
                    onBell: { TerminalBell.shared.ring(settings.bellMode) },
                    onOpenLink: openLinkHandler,
                    onScroll: { _ in },
                    shouldForwardInput: viewModel.shouldForwardTerminalInput,
                    onPaste: { input.handlePaste($0) },
                    onInput: { input.handleInput($0) },
                    onResize: viewModel.resize
                )
                .background(Color(settings.terminalColorScheme.backgroundColor))
                // Taps, selection, links and mouse reporting belong to the terminal
                // view itself; only the pinch is handled here, and it is local.
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { value in
                            handleMagnification(value.magnification)
                        }
                        .onEnded { _ in
                            pinchBaseFontSize = nil
                            viewModel.terminalController.setZooming(false)
                        }
                )
            }
            .contentShape(Rectangle())
            .accessibilityIdentifier("terminal.screen")
            .accessibilityValue(viewModel.terminalController.isKeyboardFocused ? "focused" : "unfocused")
            // Status and recovery take their own space instead of covering the first or last cells.
            .safeAreaInset(edge: .top, spacing: 0) { statusInset }
            .safeAreaInset(edge: .bottom, spacing: 0) { recoveryInset }

            ExtraKeysView(
                ctrlMode: input.state.ctrlMode,
                altMode: input.state.altMode,
                lineMode: input.lineModeStatus,
                onHideKeyboard: { viewModel.terminalController.resignFirstResponder() },
                filesControl: filesControl
            ) { key, lock in
                input.handleKey(key, lock: lock)
            }
            .opacity(accessoryVisible ? 1 : 0)
            .frame(height: accessoryVisible ? nil : 0)
            .clipped()
            .accessibilityHidden(!accessoryVisible)
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in
            hardwareKeyboardConnected = GCKeyboard.coalesced != nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in
            hardwareKeyboardConnected = GCKeyboard.coalesced != nil
        }
        .terminalInputQuestions(input)
        .alert(
            "Open Link?",
            isPresented: Binding(
                get: { pendingLink != nil },
                set: { if !$0 { pendingLink = nil } }
            ),
            presenting: pendingLink
        ) { link in
            Button("Open") { UIApplication.shared.open(link.url) }
            Button("Cancel", role: .cancel) {}
        } message: { link in
            Text(verbatim: link.message)
        }
        .onAppear {
            viewModel.terminalController.setSurfaceAppActive(scenePhase == .active)
            viewModel.terminalController.setSurfacePresented(true)
            updateScreenAwakeState()
        }
        .onDisappear {
            // Leaving only pauses recurring work; final disposal happens when the session is removed.
            viewModel.terminalController.setSurfacePresented(false)
            updateScreenAwakeState()
        }
        .onChange(of: scenePhase) { _, _ in
            viewModel.terminalController.setSurfaceAppActive(scenePhase == .active)
            updateScreenAwakeState()
        }
        .onChange(of: viewModel.isConnected) { _, _ in
            updateScreenAwakeState()
        }
        .onChange(of: settings.keepScreenAwakeDuringSession) { _, _ in
            updateScreenAwakeState()
        }
    }

    private func handleMagnification(_ scale: CGFloat) {
        let controller = viewModel.terminalController
        let current = controller.effectiveFontSize(default: settings.terminalFontSize)
        if pinchBaseFontSize == nil {
            pinchBaseFontSize = current
            controller.setZooming(true)
        }
        let base = pinchBaseFontSize ?? current
        guard let proposed = TerminalZoom.proposedSize(base: base, scale: Double(scale), current: current) else { return }
        controller.fontSizeOverride = proposed
    }

    private func updateScreenAwakeState() {
        // Only while visible, in the foreground and with a connected session.
        let allowed = settings.keepScreenAwakeDuringSession
            && viewModel.terminalController.surfaceState.allowsKeepAwake(sessionConnected: viewModel.isConnected)
        TerminalScreenAwakeCoordinator.shared.setActive(allowed, for: awakeToken)
    }

    /// Nil when Links is off, so that a tap on an address goes to the program in the terminal.
    private var openLinkHandler: ((String) -> Void)? {
        guard settings.linkHandlingMode != .off else { return nil }
        return { handleOpenLink($0, visibleText: nil) }
    }

    /// `visibleText` is what the screen shows for the link, or nil when the address itself is on screen. A
    /// server chooses both, so text that names another address never opens a page unasked.
    private func handleOpenLink(_ link: String, visibleText: String?) {
        let isDisguised = visibleText.map { TerminalLinkText.names(anotherAddressThan: link, in: $0) } ?? false
        switch TerminalLinkPolicy.action(for: link, mode: terminalLinkHandlingMode) {
        case .ignore:
            return
        case let .open(url) where !isDisguised:
            UIApplication.shared.open(url)
        case let .open(url), let .confirm(url):
            pendingLink = PendingLink(url: url, isDisguised: isDisguised)
        }
    }

    private var terminalLinkHandlingMode: TerminalLinkHandlingMode {
        switch settings.linkHandlingMode {
        case .off:
            return .off
        case .automatic:
            return .automatic
        case .confirmAll:
            return .confirmAll
        }
    }
}

/// The questions of a `TerminalInputSession`, for the view that shows its terminal.
private struct TerminalInputQuestionsModifier: ViewModifier {
    let input: TerminalInputSession?

    func body(content: Content) -> some View {
        let pasteQuestion = input?.pasteQuestion
        let leftoverMessage = input.flatMap { $0.hasLeftoverLine ? $0.leftoverLineMessage : nil }
        content
            .alert(
                pasteQuestion?.title ?? "Paste?",
                isPresented: Binding(
                    get: { input?.pasteQuestion != nil },
                    set: { if !$0 { input?.cancelPaste() } }
                ),
                presenting: pasteQuestion
            ) { question in
                Button("Paste") { input?.confirmPaste(question) }
                Button("Cancel", role: .cancel) {}
            } message: { question in
                Text(verbatim: question.message)
            }
            .alert(
                "Send Held Text?",
                isPresented: Binding(
                    get: { input?.hasLeftoverLine ?? false },
                    // Only an answer closes this question: until then the text is still held.
                    set: { _ in }
                ),
                presenting: leftoverMessage
            ) { _ in
                Button("Send") { input?.sendLeftoverLine() }
                Button("Discard", role: .destructive) { input?.discardLeftoverLine() }
            } message: { message in
                Text(verbatim: message)
            }
    }
}

extension View {
    /// Asks before a paste runs several lines, and about text that is left when Force Line Mode goes off.
    func terminalInputQuestions(_ input: TerminalInputSession?) -> some View {
        modifier(TerminalInputQuestionsModifier(input: input))
    }
}

struct TerminalAlertsModifier: ViewModifier {
    @Bindable var viewModel: TerminalSessionViewModel
    @Environment(\.modelContext) private var modelContext

    private func reconnect() {
        viewModel.recoveryActions(using: modelContext).reconnect()
    }

    func body(content: Content) -> some View {
        content
            .sheet(
                isPresented: Binding(
                    get: { viewModel.connectionError != nil },
                    set: { if !$0 { viewModel.connectionError = nil } }
                )
            ) {
                if let error = viewModel.connectionError {
                    let diagnostic = SSHDiagnostic.from(error)
                    SSHErrorView(
                        diagnostic: diagnostic,
                        onReconnect: reconnect,
                        onAutoFix: { fix in
                            handleAutoFix(fix, keyChange: diagnostic.keyChange)
                        },
                        onDismiss: { viewModel.connectionError = nil }
                    )
                }
            }
            .alert(
                "Error",
                isPresented: Binding(
                    get: { viewModel.errorMessage != nil },
                    set: { if !$0 { viewModel.errorMessage = nil } }
                )
            ) {
                Button("Dismiss", role: .cancel) {
                    viewModel.errorMessage = nil
                }
            } message: {
                Text(viewModel.errorMessage ?? "Unknown error")
            }
            .alert(
                "Passphrase Required",
                isPresented: Binding(
                    get: { viewModel.passphrasePrompt != nil },
                    set: { if !$0 { viewModel.cancelPassphrase() } }
                )
            ) {
                SecureField("Passphrase", text: $viewModel.passphraseEntry)
                    .textContentType(.none)
                Button("Unlock") {
                    viewModel.submitPassphrase()
                }
                Button("Cancel", role: .cancel) {
                    viewModel.cancelPassphrase()
                }
            } message: {
                Text(viewModel.passphrasePrompt?.message ?? "Enter passphrase to unlock key.")
            }
    }

    private func handleAutoFix(_ fix: SSHDiagnostic.AutoFix, keyChange: SSHDiagnostic.KeyChange?) {
        switch fix {
        case let .updateHostKey(hostname, port):
            guard let approved = keyChange?.received else { return }
            Task {
                do {
                    try await KnownHostsStore.shared.replaceKey(
                        with: approved,
                        hostname: hostname,
                        port: port,
                        container: modelContext.container
                    )
                    await MainActor.run {
                        viewModel.connectionError = nil
                        reconnect()
                    }
                } catch {
                    await MainActor.run {
                        viewModel.connectionError = error
                    }
                }
            }
        case let .retryWithPassword(password):
            viewModel.connectionError = nil
            viewModel.connectWithPassword(password, using: modelContext)
        }
    }
}

extension KnownHostsStore {
    /// Trusts exactly the key whose fingerprint the user has approved, in place of the stored one. Both
    /// changes are one save, so the old key stays trusted until it succeeds and any other key is still
    /// reported as changed. The next connection fills in the key type and the public key.
    func replaceKey(with fingerprint: String, hostname: String, port: Int, container: ModelContainer) throws {
        let context = ModelContext(container)
        let endpointKey = KnownHostRecord.endpointKey(hostname: hostname, port: port)
        do {
            let descriptor = FetchDescriptor<KnownHostRecord>(
                predicate: #Predicate { $0.port == port }
            )
            for record in try context.fetch(descriptor) where record.endpointKey == endpointKey {
                context.delete(record)
            }
            context.insert(
                KnownHostRecord(hostname: hostname, port: port, keyFingerprint: fingerprint, keyType: "Unknown")
            )
            try context.save()
        } catch {
            Log.sshError("KnownHostsStore update failed: \(String(describing: error))")
            throw KnownHostsError.persistenceFailed(action: "update")
        }
    }
}

extension View {
    func terminalAlerts(_ viewModel: TerminalSessionViewModel) -> some View {
        modifier(TerminalAlertsModifier(viewModel: viewModel))
    }
}

/// Session actions in the system navigation bar. The bar supplies the glass,
/// grouping and sizing; the leading item ends the session.
struct TerminalSessionToolbar: ToolbarContent {
    let isConnected: Bool
    let disconnectStopsCommands: Bool
    let onClose: () -> Void
    let onBackToLibrary: () -> Void
    let onForwards: () -> Void
    let onSearch: () -> Void
    let onActions: () -> Void

    /// States the consequence: closing a dropped session leaves the server side alone; disconnecting ends this connection.
    static func closeTitle(isConnected: Bool) -> String {
        isConnected ? "Disconnect" : "Close Session"
    }

    static func closeHint(isConnected: Bool) -> String {
        isConnected
            ? "Ends this connection and closes the terminal. A tmux session on the server keeps running."
            : "Closes the terminal. A tmux session on the server keeps running."
    }

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Back to Library", systemImage: "chevron.backward", action: onBackToLibrary)
                .accessibilityIdentifier("terminal.backToLibrary")
        }

        ToolbarItem(placement: .topBarLeading) {
            DisconnectButton(stopsCommands: disconnectStopsCommands, action: onClose) {
                Label(Self.closeTitle(isConnected: isConnected), systemImage: "xmark")
            }
            .tint(.red)
            .accessibilityHint(Self.closeHint(isConnected: isConnected))
            .accessibilityIdentifier("terminal.disconnect")
        }

        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Port Forwards", systemImage: "arrow.triangle.branch", action: onForwards)
                .accessibilityIdentifier("terminal.portForwards")
            Button("Search", systemImage: "magnifyingglass", action: onSearch)
                .accessibilityIdentifier("terminal.search")
            Button("Actions", systemImage: "slider.horizontal.3", action: onActions)
                .accessibilityIdentifier("terminal.more")
        }
    }
}

/// Ends a session. Asks first when nothing keeps its commands running on the server.
struct DisconnectButton<Label: View>: View {
    let stopsCommands: Bool
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var question: Bool?

    var body: some View {
        Button {
            if stopsCommands {
                question = true
            } else {
                action()
            }
        } label: {
            label
        }
        .disconnectConfirmation(for: $question) { _ in action() }
    }
}

extension View {
    /// Asks while `value` is set, and hands it to `action` when the answer is yes.
    func disconnectConfirmation<Value>(for value: Binding<Value?>, action: @escaping (Value) -> Void) -> some View {
        confirmationDialog(
            "Disconnect?",
            isPresented: Binding(
                get: { value.wrappedValue != nil },
                set: { if !$0 { value.wrappedValue = nil } }
            ),
            titleVisibility: .visible,
            presenting: value.wrappedValue
        ) { value in
            Button("Disconnect", role: .destructive) { action(value) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Running commands will stop.")
        }
    }
}

extension View {
    /// System navigation bar over a terminal: inline title, optional subtitle,
    /// bar items in the terminal theme's light or dark appearance and the
    /// terminal background running under the bar.
    func terminalNavigationChrome(
        title: String,
        subtitle: String? = nil,
        theme: TerminalColorScheme,
        hidesBackButton: Bool = true
    ) -> some View {
        modifier(TerminalNavigationChromeModifier(
            title: title,
            subtitle: subtitle,
            theme: theme,
            hidesBackButton: hidesBackButton
        ))
    }
}

private struct TerminalNavigationChromeModifier: ViewModifier {
    let title: String
    let subtitle: String?
    let theme: TerminalColorScheme
    let hidesBackButton: Bool

    func body(content: Content) -> some View {
        Group {
            if let subtitle {
                content.navigationSubtitle(subtitle)
            } else {
                content
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(hidesBackButton)
        .toolbarColorScheme(theme.preferredChromeColorScheme, for: .navigationBar)
        .background(Color(uiColor: theme.backgroundColor).ignoresSafeArea())
    }
}
