import AudioToolbox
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

struct TerminalSurfaceView: View {
    var viewModel: TerminalSessionViewModel
    @Environment(\.modelContext) private var modelContext
    private var settings = AppSettings.shared
    @State private var modifierState = TerminalInputModifierState()
    @State private var pinchBaseFontSize: Double?
    @State private var pendingExternalURL: URL?
    @State private var awakeToken = UUID()
    @Environment(\.scenePhase) private var scenePhase
    var showExtraKeys: Bool = true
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
        showExtraKeys: Bool = true
    ) {
        self.viewModel = viewModel
        self.showExtraKeys = showExtraKeys
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                TerminalEmulatorView(
                    controller: viewModel.terminalController,
                    fontName: settings.terminalFontName,
                    fontSize: CGFloat(settings.terminalFontSize),
                    foregroundColor: settings.terminalColorScheme.foregroundColor,
                    backgroundColor: settings.terminalColorScheme.backgroundColor,
                    rendererBackend: settings.terminalRenderingBackend,
                    allowMouseReporting: runtimeSettings.mouseReporting,
                    optionAsMetaKey: runtimeSettings.optionAsMeta,
                    allowClipboardWriting: runtimeSettings.allowClipboardWriting,
                    onBell: handleBell,
                    onOpenLink: handleOpenLink,
                    onScroll: { _ in },
                    shouldForwardInput: viewModel.shouldForwardTerminalInput,
                    onPaste: handleTerminalPaste,
                    onInput: handleTerminalInput,
                    onResize: viewModel.resize
                )
                .background(Color(settings.terminalColorScheme.backgroundColor))
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            handleMagnification(value.magnification)
                        }
                        .onEnded { _ in
                            pinchBaseFontSize = nil
                        }
                )
                .highPriorityGesture(
                    TapGesture(count: 2)
                        .exclusively(before: TapGesture())
                        .onEnded { value in
                            switch value {
                            case .first:
                                settings.terminalFontSize = 14
                                pinchBaseFontSize = nil
                            case .second:
                                focusTerminalKeyboard()
                            }
                        }
                )

                if let status = viewModel.viewState.statusText {
                    VStack {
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
                        Spacer()
                    }
                    .padding()
                    .environment(\.colorScheme, theme.preferredChromeColorScheme)
                    .allowsHitTesting(false)
                }

                if viewModel.showReconnectPrompt || viewModel.pendingTmuxFailure != nil {
                    VStack {
                        Spacer()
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
                        .padding(.bottom, 40)
                    }
                }

                VStack(spacing: 0) {
                    Spacer()

                    TerminalStatusBar(viewModel: viewModel)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .accessibilityIdentifier("terminal.screen")
            .accessibilityValue(viewModel.terminalController.isKeyboardFocused ? "focused" : "unfocused")

            ExtraKeysView(
                ctrlMode: modifierState.ctrlMode,
                altMode: modifierState.altMode,
                lineMode: ExtraKeyLineModeStatus(
                    isEnabled: runtimeSettings.forceLineMode,
                    isHolding: modifierState.isHoldingLine
                ),
                onHideKeyboard: { viewModel.terminalController.resignFirstResponder() }
            ) { key, lock in
                handleExtraKey(key, lock: lock)
            }
            .opacity(showExtraKeys ? 1 : 0)
            .frame(height: showExtraKeys ? nil : 0)
            .clipped()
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
        guard let bytes = TerminalInputRouter.applyExtraKey(key, lock: lock, state: &modifierState, settings: runtimeSettings),
              !bytes.isEmpty else { return }
        viewModel.send(bytes)
    }

    private func handleTerminalInput(_ data: ArraySlice<UInt8>) {
        let transformed = TerminalInputRouter.applyTypedInput(data, state: &modifierState, settings: runtimeSettings)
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

    private func focusTerminalKeyboard() {
        if viewModel.terminalController.isFirstResponder {
            viewModel.terminalController.resignFirstResponder()
        } else {
            viewModel.terminalController.becomeFirstResponder()
        }
    }

    private func handleMagnification(_ scale: CGFloat) {
        if pinchBaseFontSize == nil {
            pinchBaseFontSize = settings.terminalFontSize
        }
        let base = pinchBaseFontSize ?? settings.terminalFontSize
        let proposed = min(max(base * Double(scale), 6), 32)
        guard abs(proposed - settings.terminalFontSize) >= 0.5 else { return }
        settings.terminalFontSize = proposed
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
                    SSHErrorView(
                        diagnostic: SSHDiagnostic.from(error),
                        onReconnect: reconnect,
                        onAutoFix: { fix in
                            handleAutoFix(fix)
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

    private func handleAutoFix(_ fix: SSHDiagnostic.AutoFix) {
        switch fix {
        case let .updateHostKey(hostname, port):
            Task {
                do {
                    try await KnownHostsStore.shared.removeEntry(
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

struct TerminalStatusBar: View {
    var viewModel: TerminalSessionViewModel
    private var theme: TerminalColorScheme {
        AppSettings.shared.terminalColorScheme
    }

    var body: some View {
        HStack {
            HStack(spacing: 4) {
                Circle()
                    .fill(healthColor)
                    .frame(width: 6, height: 6)
                Text("\(viewModel.terminalController.terminalSize?.columns ?? 80)x\(viewModel.terminalController.terminalSize?.rows ?? 24)")
                    .font(TermexDesign.Typography.caption.monospaced())
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(.thinMaterial, in: .capsule)

            if viewModel.isConnected, let kind = viewModel.establishedSessionKind {
                Text(kind.label)
                    .font(TermexDesign.Typography.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.thinMaterial, in: .capsule)
                    .accessibilityIdentifier("terminal.sessionKind")
            }

            Spacer()

            if viewModel.confirmedForwardCount > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(TermexDesign.Typography.caption)
                    Text("\(viewModel.confirmedForwardCount)")
                        .accessibilityLabel("\(viewModel.confirmedForwardCount) active forwards")
                        .font(TermexDesign.Typography.caption.monospaced())
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.thinMaterial, in: .capsule)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(.secondary)
        .environment(\.colorScheme, theme.preferredChromeColorScheme)
    }

    private var healthColor: Color {
        switch viewModel.environmentalStatus {
        case .good: return .green
        case .moderate: return .yellow
        case .poor: return .red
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
    let onForwards: () -> Void
    let onSearch: () -> Void
    let onActions: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(isConnected ? "Disconnect" : "Close", systemImage: "xmark", action: onClose)
                .tint(.red)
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
