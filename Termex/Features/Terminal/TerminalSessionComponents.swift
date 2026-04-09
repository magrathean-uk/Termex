import AudioToolbox
import SwiftData
import SwiftUI
import TerminalKit
import UIKit

struct TerminalSurfaceView: View {
    var viewModel: TerminalSessionViewModel
    private var settings = AppSettings.shared
    @State private var ctrlActive = false
    @State private var altActive = false
    @State private var pinchBaseFontSize: Double?
    @State private var pendingExternalURL: URL?
    var showExtraKeys: Bool = true
    var onReconnect: (() -> Void)?

    init(viewModel: TerminalSessionViewModel, showExtraKeys: Bool = true, onReconnect: (() -> Void)? = nil) {
        self.viewModel = viewModel
        self.showExtraKeys = showExtraKeys
        self.onReconnect = onReconnect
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
                    onBell: handleBell,
                    onOpenLink: handleOpenLink,
                    onScroll: { _ in },
                    onInput: viewModel.send,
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
                .simultaneousGesture(
                    TapGesture(count: 2)
                        .onEnded {
                            settings.terminalFontSize = 14
                            pinchBaseFontSize = nil
                        }
                )

                if let status = viewModel.statusText {
                    VStack {
                        HStack(spacing: 8) {
                            if !viewModel.isConnected && viewModel.sessionBadge != .error {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            }
                            if let badge = viewModel.sessionBadge {
                                Text(badge.label)
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(badge.color.opacity(0.2))
                                    .foregroundStyle(badge.color)
                                    .clipShape(Capsule())
                            }
                            Text(status)
                                .font(.footnote)
                                .padding(8)
                                .background(Color.black.opacity(0.6))
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        Spacer()
                    }
                    .padding()
                }

                if viewModel.showReconnectPrompt {
                    VStack {
                        Spacer()
                        Button {
                            viewModel.showReconnectPrompt = false
                            onReconnect?()
                        } label: {
                            Label("Reconnect", systemImage: "arrow.clockwise")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(.ultraThinMaterial)
                                .clipShape(Capsule())
                        }
                        .accessibilityLabel("Reconnect to server")
                        .accessibilityHint("Double tap to reconnect the SSH session")
                        .padding(.bottom, 40)
                    }
                }

                TerminalStatusBar(viewModel: viewModel)
            }

            ExtraKeysView(ctrlActive: $ctrlActive, altActive: $altActive) { key in
                handleExtraKey(key)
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
    }

    private func handleExtraKey(_ key: ExtraKey) {
        if key == .ctrl {
            ctrlActive.toggle()
            return
        }

        if key == .alt {
            altActive.toggle()
            return
        }

        let bytes: [UInt8]
        if ctrlActive, let ctrlByte = key.ctrlModifiedByte {
            bytes = [ctrlByte]
            ctrlActive = false
            altActive = false
        } else if altActive {
            bytes = [0x1B] + key.escapeSequence
            altActive = false
        } else {
            bytes = key.escapeSequence
        }

        if !bytes.isEmpty {
            viewModel.send(bytes[bytes.startIndex...])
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
        case .open(let url):
            UIApplication.shared.open(url)
        case .confirm(let url):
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
        case .updateHostKey(let hostname, let port):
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
        case .retryWithPassword(let password):
            viewModel.connectionError = nil
            viewModel.connectWithPassword(password, using: modelContext)
        }
    }
}

struct TerminalStatusBar: View {
    var viewModel: TerminalSessionViewModel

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
            .background(Color.black.opacity(0.4))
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
                .background(Color.blue.opacity(0.4))
                .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(.white.opacity(0.8))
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
