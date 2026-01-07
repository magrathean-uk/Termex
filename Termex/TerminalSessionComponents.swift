import SwiftUI
import TerminalKit

struct TerminalSurfaceView: View {
    @ObservedObject var viewModel: TerminalSessionViewModel
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        ZStack {
            TerminalEmulatorView(
                controller: viewModel.terminalController,
                fontName: settings.terminalFontName,
                fontSize: CGFloat(settings.terminalFontSize),
                onInput: viewModel.send,
                onResize: viewModel.resize
            )
            .background(Color.black)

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
    }
}

struct TerminalAlertsModifier: ViewModifier {
    @ObservedObject var viewModel: TerminalSessionViewModel

    func body(content: Content) -> some View {
        content
            .alert(
                "Connection Error",
                isPresented: Binding(
                    get: { viewModel.errorMessage != nil },
                    set: { if !$0 { viewModel.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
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
    func terminalAlerts(_ viewModel: TerminalSessionViewModel) -> some View {
        modifier(TerminalAlertsModifier(viewModel: viewModel))
    }
}
