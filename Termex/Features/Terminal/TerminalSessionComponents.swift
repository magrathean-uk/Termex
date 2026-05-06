import AudioToolbox
import SSHCore
import SwiftData
import SwiftUI
import TerminalKit
import UIKit

struct TerminalSurfaceView: View {
    var viewModel: TerminalSessionViewModel
    private var settings = AppSettings.shared
    @State private var modifierState = TerminalInputModifierState()
    @State private var pinchBaseFontSize: Double?
    @State private var pendingExternalURL: URL?
    @State private var showingForwards = false
    @State private var awakeToken = UUID()
    var showExtraKeys: Bool = true
    var onReconnect: (() -> Void)?
    var onReconnectWithoutTmux: (() -> Void)?
    var onClose: (() -> Void)?
    var onShowForwards: (() -> Void)?
    var onShowSearch: (() -> Void)?
    var onShowActions: (() -> Void)?
    var onUpload: (() -> Void)?
    var onDownload: (() -> Void)?
    var transfersAvailable: Bool
    private var theme: TerminalColorScheme {
        settings.terminalColorScheme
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
        onReconnect: (() -> Void)? = nil,
        onReconnectWithoutTmux: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        onShowForwards: (() -> Void)? = nil,
        onShowSearch: (() -> Void)? = nil,
        onShowActions: (() -> Void)? = nil,
        onUpload: (() -> Void)? = nil,
        onDownload: (() -> Void)? = nil,
        transfersAvailable: Bool = true
    ) {
        self.viewModel = viewModel
        self.showExtraKeys = showExtraKeys
        self.onReconnect = onReconnect
        self.onReconnectWithoutTmux = onReconnectWithoutTmux
        self.onClose = onClose
        self.onShowForwards = onShowForwards
        self.onShowSearch = onShowSearch
        self.onShowActions = onShowActions
        self.onUpload = onUpload
        self.onDownload = onDownload
        self.transfersAvailable = transfersAvailable
    }

    var body: some View {
        VStack(spacing: 0) {
            if onClose != nil {
                terminalOverlayChrome
            }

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
                    onInput: handleTerminalInput,
                    onResize: viewModel.resize
                )
                .background(Color(settings.terminalColorScheme.backgroundColor))
                .gesture(
                    MagnificationGesture()
                        .onChanged { scale in
                            handleMagnification(scale)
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
                                    .tint(Color(uiColor: theme.chromeForegroundColor))
                            }
                            if let badge = viewModel.viewState.sessionBadge {
                                StatusBadge(text: badge.label, color: badge.color)
                            }
                            Text(status)
                                .font(TermexDesign.Typography.helper)
                                .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                                .accessibilityIdentifier("terminal.connectionStatus")
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .termexGlassSurface(
                                    cornerRadius: TermexDesign.Radius.control,
                                    tint: Color(uiColor: theme.chromeOverlayColor)
                                )
                        }
                        Spacer()
                    }
                    .padding()
                    .allowsHitTesting(false)
                }

                if viewModel.showReconnectPrompt || viewModel.pendingTmuxFailure != nil {
                    VStack {
                        Spacer()
                        VStack(spacing: 10) {
                            Button {
                                viewModel.showReconnectPrompt = false
                                onReconnect?()
                            } label: {
                                Label("Reconnect", systemImage: "arrow.clockwise")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                                    .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                                    .frame(maxWidth: .infinity)
                                    .termexGlassCapsule(
                                        tint: Color(uiColor: theme.chromeOverlayColor),
                                        interactive: true
                                    )
                            }
                            .accessibilityLabel("Reconnect to server")
                            .accessibilityHint("Double tap to reconnect the SSH session")

                            if viewModel.canRetryWithoutTmux {
                                Button {
                                    onReconnectWithoutTmux?()
                                } label: {
                                    Label("Connect Without tmux", systemImage: "terminal")
                                        .font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 10)
                                        .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                                        .frame(maxWidth: .infinity)
                                        .termexGlassCapsule(
                                            tint: Color(uiColor: theme.chromeElevatedColor),
                                            interactive: true
                                        )
                                }
                                .accessibilityIdentifier("terminal.reconnectWithoutTmux")
                            }
                        }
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
        .sheet(isPresented: $showingForwards) {
            ForwardsView(viewModel: viewModel)
        }
        .onAppear {
            updateScreenAwakeState()
        }
        .onDisappear {
            TerminalScreenAwakeCoordinator.shared.setActive(false, for: awakeToken)
        }
        .onChange(of: settings.keepScreenAwakeDuringSession) { _, _ in
            updateScreenAwakeState()
        }
    }

    private var terminalOverlayChrome: some View {
        TermexGlassGroup(spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    ZStack {
                        Image(systemName: "xmark")
                            .font(.system(size: TermexDesign.Icon.inline, weight: .bold))
                            .foregroundStyle(.red)
                            .frame(width: TermexDesign.Control.chromeCircle, height: TermexDesign.Control.chromeCircle)
                            .termexGlassCircle(tint: Color(uiColor: theme.chromeOverlayColor), interactive: true)
                    }
                    TerminalCloseTapControl(
                        isConnected: viewModel.isConnected,
                        onClose: {
                            onClose?()
                        }
                    )
                    .frame(width: 64, height: 60)
                }
                .frame(width: 64, height: 60, alignment: .center)

                VStack(alignment: .leading, spacing: 1) {
                    Text(viewModel.title)
                        .font(TermexDesign.Typography.chromeTitle)
                        .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                        .lineLimit(1)
                    if viewModel.isDemoSession {
                        Text("Simulated session")
                            .font(TermexDesign.Typography.chromeMeta)
                            .foregroundStyle(Color(uiColor: theme.chromeSecondaryColor))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                TermexIconButton(
                    systemName: "arrow.triangle.branch",
                    variant: .chrome,
                    foreground: Color(uiColor: theme.chromeForegroundColor),
                    background: Color(uiColor: theme.chromeOverlayColor),
                    action: {
                        if let onShowForwards {
                            onShowForwards()
                        } else {
                            showingForwards = true
                        }
                    }
                )
                .accessibilityLabel("Port Forwards")
                .accessibilityIdentifier("terminal.portForwards")

                if let onUpload {
                    TermexIconButton(
                        systemName: "square.and.arrow.up",
                        variant: .chrome,
                        foreground: Color(uiColor: theme.chromeForegroundColor),
                        background: Color(uiColor: theme.chromeOverlayColor),
                        action: onUpload
                    )
                    .accessibilityLabel("Upload")
                    .accessibilityHint(
                        transfersAvailable
                            ? "Choose local files to upload to the current remote folder"
                            : "Available after SSH authentication"
                    )
                    .accessibilityIdentifier("terminal.transfer.upload")
                    .disabled(!transfersAvailable)
                    .opacity(transfersAvailable ? 1 : 0.45)
                }

                if let onDownload {
                    TermexIconButton(
                        systemName: "square.and.arrow.down",
                        variant: .chrome,
                        foreground: Color(uiColor: theme.chromeForegroundColor),
                        background: Color(uiColor: theme.chromeOverlayColor),
                        action: onDownload
                    )
                    .accessibilityLabel("Download")
                    .accessibilityHint(
                        transfersAvailable
                            ? "Download a remote file from this session"
                            : "Available after SSH authentication"
                    )
                    .accessibilityIdentifier("terminal.transfer.download")
                    .disabled(!transfersAvailable)
                    .opacity(transfersAvailable ? 1 : 0.45)
                }

                TermexIconButton(
                    systemName: "magnifyingglass",
                    variant: .chrome,
                    foreground: Color(uiColor: theme.chromeForegroundColor),
                    background: Color(uiColor: theme.chromeOverlayColor),
                    action: {
                        onShowSearch?()
                    }
                )
                .accessibilityLabel("Search")
                .accessibilityIdentifier("terminal.search")

                TermexIconButton(
                    systemName: "ellipsis",
                    variant: .chrome,
                    foreground: Color(uiColor: theme.chromeForegroundColor),
                    background: Color(uiColor: theme.chromeOverlayColor),
                    action: {
                        onShowActions?()
                    }
                )
                .accessibilityLabel("More")
                .accessibilityIdentifier("terminal.more")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .safeAreaPadding(.top, 4)
        .background(Color(uiColor: theme.chromeBackgroundColor).opacity(theme.group == .dark ? 0.9 : 0.84))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(uiColor: theme.chromeBorderColor))
                .frame(height: 1)
        }
        .zIndex(10)
    }

    private func handleExtraKey(_ key: ExtraKey, lock: Bool) {
        guard let bytes = TerminalInputRouter.applyExtraKey(key, lock: lock, state: &modifierState),
              !bytes.isEmpty else { return }
        viewModel.send(bytes)
    }

    private func handleTerminalInput(_ data: ArraySlice<UInt8>) {
        let transformed = TerminalInputRouter.applyTypedInput(data, state: &modifierState, settings: runtimeSettings)
        viewModel.send(transformed)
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
        TerminalScreenAwakeCoordinator.shared.setActive(settings.keepScreenAwakeDuringSession, for: awakeToken)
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
    var onReconnect: (() -> Void)?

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
                        onReconnect: onReconnect,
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
                        onReconnect?()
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

private struct TerminalCloseTapControl: UIViewRepresentable {
    let isConnected: Bool
    let onClose: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onClose: onClose)
    }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.backgroundColor = .clear
        button.isOpaque = false
        button.accessibilityIdentifier = "terminal.disconnect"
        button.addTarget(context.coordinator, action: #selector(Coordinator.close), for: .touchUpInside)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.onClose = onClose
        button.accessibilityLabel = isConnected ? "Disconnect" : "Close"
    }

    final class Coordinator: NSObject {
        var onClose: () -> Void

        init(onClose: @escaping () -> Void) {
            self.onClose = onClose
        }

        @objc func close() {
            onClose()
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
                    .font(.system(.caption2, design: .monospaced))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Color(uiColor: theme.chromeOverlayColor))
            .clipShape(Capsule())

            Spacer()

            if !viewModel.activeForwards.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 8))
                    Text("\(viewModel.activeForwards.count)")
                        .font(.system(.caption2, design: .monospaced))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.accentColor.opacity(theme == .whiteOnBlack ? 0.34 : 0.18))
                .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(Color(uiColor: theme.chromeForegroundColor).opacity(theme == .whiteOnBlack ? 0.82 : 0.7))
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
    func terminalAlerts(_ viewModel: TerminalSessionViewModel, onReconnect: (() -> Void)? = nil) -> some View {
        modifier(TerminalAlertsModifier(viewModel: viewModel, onReconnect: onReconnect))
    }
}
