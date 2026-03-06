import SwiftUI
import SwiftData
import TerminalKit

struct TerminalSurfaceView: View {
    @ObservedObject var viewModel: TerminalSessionViewModel
    @ObservedObject private var settings = AppSettings.shared
    @State private var ctrlActive = false
    var showExtraKeys: Bool = true
    var onReconnect: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                TerminalEmulatorView(
                    controller: viewModel.terminalController,
                    fontName: settings.terminalFontName,
                    fontSize: CGFloat(settings.terminalFontSize),
                    foregroundColor: settings.terminalColorScheme.foregroundColor,
                    backgroundColor: settings.terminalColorScheme.backgroundColor,
                    onInput: viewModel.send,
                    onResize: viewModel.resize
                )
                .background(Color(settings.terminalColorScheme.backgroundColor))

                if let status = viewModel.statusText {
                    VStack {
                        HStack(spacing: 8) {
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
                        .padding(.bottom, 8)
                    }
                }
            }

            ExtraKeysView(ctrlActive: $ctrlActive) { key in
                handleExtraKey(key)
            }
            .opacity(showExtraKeys ? 1 : 0)
            .frame(height: showExtraKeys ? nil : 0)
            .clipped()
        }
    }

    private func handleExtraKey(_ key: ExtraKey) {
        if key == .ctrl {
            ctrlActive.toggle()
            return
        }

        let bytes: [UInt8]
        if ctrlActive, let ctrlByte = key.ctrlModifiedByte {
            bytes = [ctrlByte]
            ctrlActive = false
        } else {
            bytes = key.escapeSequence
        }

        if !bytes.isEmpty {
            viewModel.send(bytes[bytes.startIndex...])
        }
    }
}

struct TerminalAlertsModifier: ViewModifier {
    @ObservedObject var viewModel: TerminalSessionViewModel
    @Environment(\.modelContext) private var modelContext
    var onReconnect: (() -> Void)?

    func body(content: Content) -> some View {
        content
            // Rich SSH error sheet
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
            // Legacy plain-text error (forwarding errors, etc.)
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

extension View {
    func terminalAlerts(_ viewModel: TerminalSessionViewModel, onReconnect: (() -> Void)? = nil) -> some View {
        modifier(TerminalAlertsModifier(viewModel: viewModel, onReconnect: onReconnect))
    }
}
