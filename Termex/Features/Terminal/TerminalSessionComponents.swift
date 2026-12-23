import AudioToolbox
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

private struct DisconnectStopsCommandsKey: EnvironmentKey {
    /// Ask when nobody has said otherwise.
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Set by `terminalAlerts`, so the session toolbar knows whether to ask before disconnecting.
    fileprivate var disconnectStopsCommands: Bool {
        get { self[DisconnectStopsCommandsKey.self] }
        set { self[DisconnectStopsCommandsKey.self] = newValue }
    }
}

struct TerminalSurfaceView: View {
    var viewModel: TerminalSessionViewModel
    @Environment(\.modelContext) private var modelContext
    private var settings = AppSettings.shared
    /// Set when a shared tray owns the Ctrl and Alt state, so typed input and tray keys agree.
    var sharedModifierState: Binding<TerminalInputModifierState>?
    private var modifierState: TerminalInputModifierState {
        get { sharedModifierState?.wrappedValue ?? viewModel.inputModifierState }
        nonmutating set {
            if let sharedModifierState {
                sharedModifierState.wrappedValue = newValue
            } else if viewModel.inputModifierState != newValue {
                viewModel.inputModifierState = newValue
            }
        }
    }
    @State private var pinchBaseFontSize: Double?
    @State private var pendingExternalURL: URL?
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
    private var runtimeSettings: TerminalRuntimeSettings {
        TerminalRuntimeSettingsResolver.resolve(
            server: ServerSnapshot(server: viewModel.server),
            settings: settings.runtimeDefaults,
            keepAliveInterval: nil
        )
    }

    init(
        viewModel: TerminalSessionViewModel,
        showExtraKeys: Bool = true,
        filesControl: ExtraKeysFilesControl? = nil,
        sharedModifierState: Binding<TerminalInputModifierState>? = nil
    ) {
        self.sharedModifierState = sharedModifierState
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
                    onBell: handleBell,
                    onOpenLink: openLinkHandler,
                    onScroll: { _ in },
                    shouldForwardInput: viewModel.shouldForwardTerminalInput,
                    onPaste: handleTerminalPaste,
                    onInput: handleTerminalInput,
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
                ctrlMode: modifierState.ctrlMode,
                altMode: modifierState.altMode,
                lineMode: ExtraKeyLineModeStatus(
                    isEnabled: runtimeSettings.forceLineMode,
                    isHolding: modifierState.isHoldingLine,
                    droppedKeyHint: modifierState.droppedKeyWhileHoldingLine,
                    notSentHint: modifierState.keptLineWhileDisconnected
                ),
                onHideKeyboard: { viewModel.terminalController.resignFirstResponder() },
                filesControl: filesControl
            ) { key, lock in
                handleExtraKey(key, lock: lock)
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
        .alert(
            "Open Link?",
            isPresented: Binding(
                get: { pendingExternalURL != nil },
                set: { if !$0 { pendingExternalURL = nil } }
            )
        ) {
            Button("Open") {
                guard let url = pendingExternalURL else { return }
                UIApplication.shared.open(url)
                pendingExternalURL = nil
            }
            Button("Cancel", role: .cancel) {
                pendingExternalURL = nil
            }
        } message: {
            Text(pendingExternalURL?.absoluteString ?? "")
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

    private func handleExtraKey(_ key: ExtraKey, lock: Bool) {
        guard let bytes = TerminalInputRouter.applyExtraKey(
            key,
            lock: lock,
            state: &modifierState,
            settings: runtimeSettings,
            applicationCursor: viewModel.terminalController.usesApplicationCursorKeys
        ), !bytes.isEmpty else { return }
        viewModel.send(bytes)
    }

    private func handleTerminalInput(_ data: ArraySlice<UInt8>) {
        let transformed = TerminalInputRouter.applyTypedInput(
            data,
            state: &modifierState,
            settings: runtimeSettings,
            canSubmit: viewModel.isConnected
        )
        viewModel.send(transformed)
        if modifierState.takeEncodedEnterSubmission() {
            viewModel.terminalController.noteLineSubmitted()
        }
    }

    /// Returns true when the paste went to the session now (false in Force Line Mode, which holds it).
    private func handleTerminalPaste(_ paste: TerminalPaste) -> Bool {
        let bytes = TerminalInputRouter.applyPaste(paste, state: &modifierState, settings: runtimeSettings)
        guard !bytes.isEmpty else { return false }
        viewModel.send(bytes)
        return true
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

    private func handleBell() {
        switch settings.bellMode {
        case .off:
            return
        case .haptic:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .sound:
            AudioServicesPlaySystemSound(1013)
        case .both:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            AudioServicesPlaySystemSound(1013)
        }
    }

    /// Nil when Links is off, so that a tap on an address goes to the program in the terminal.
    private var openLinkHandler: ((String) -> Void)? {
        guard settings.linkHandlingMode != .off else { return nil }
        return { handleOpenLink($0) }
    }

    private func handleOpenLink(_ link: String) {
        switch TerminalLinkPolicy.action(for: link, mode: terminalLinkHandlingMode) {
        case .ignore:
            return
        case let .open(url):
            UIApplication.shared.open(url)
        case let .confirm(url):
            pendingExternalURL = url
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
            .environment(\.disconnectStopsCommands, viewModel.disconnectStopsCommands)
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
            TerminalCloseButton(isConnected: isConnected, onClose: onClose)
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

/// The red X. Asks first when disconnecting would end a shell that nothing keeps running on the server.
private struct TerminalCloseButton: View {
    let isConnected: Bool
    let onClose: () -> Void
    @Environment(\.disconnectStopsCommands) private var disconnectStopsCommands
    @State private var confirmingDisconnect = false

    var body: some View {
        Button(TerminalSessionToolbar.closeTitle(isConnected: isConnected), systemImage: "xmark") {
            if isConnected, disconnectStopsCommands {
                confirmingDisconnect = true
            } else {
                onClose()
            }
        }
        .tint(.red)
        .accessibilityHint(TerminalSessionToolbar.closeHint(isConnected: isConnected))
        .accessibilityIdentifier("terminal.disconnect")
        .confirmationDialog("Disconnect?", isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive, action: onClose)
            Button("Cancel", role: .cancel) {}
        } message: {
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
