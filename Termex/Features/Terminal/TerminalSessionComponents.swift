import SwiftUI
import TerminalKit

struct TerminalSurfaceView: View {
    @ObservedObject var viewModel: TerminalSessionViewModel
    @ObservedObject private var settings = AppSettings.shared
    @State private var ctrlActive = false
    var showExtraKeys: Bool = true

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
                        Text(status)
                            .font(.footnote)
                            .padding(8)
                            .background(Color.black.opacity(0.6))
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Spacer()
                    }
                    .padding()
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
    var onReconnect: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .alert(
                "Connection Error",
                isPresented: Binding(
                    get: { viewModel.errorMessage != nil },
                    set: { if !$0 { viewModel.errorMessage = nil } }
                )
            ) {
                if let reconnect = onReconnect {
                    Button("Reconnect") {
                        viewModel.errorMessage = nil
                        reconnect()
                    }
                }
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
}

extension View {
    func terminalAlerts(_ viewModel: TerminalSessionViewModel, onReconnect: (() -> Void)? = nil) -> some View {
        modifier(TerminalAlertsModifier(viewModel: viewModel, onReconnect: onReconnect))
    }
}
