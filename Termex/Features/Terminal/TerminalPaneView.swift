import SwiftUI
import SwiftData

struct TerminalPaneView: View {
    @Environment(\.modelContext) private var modelContext
    private var viewModel: TerminalSessionViewModel
    private var theme: TerminalColorScheme { AppSettings.shared.terminalColorScheme }

    let server: ServerProfile
    let onClose: () -> Void

    init(server: ServerProfile, onClose: @escaping () -> Void) {
        self.server = server
        self.onClose = onClose
        if let vm = SessionStore.shared.viewModel(for: server) {
            self.viewModel = vm
        } else {
            let vm = TerminalSessionViewModel(server: server)
            vm.errorMessage = "Session limit reached (\(SessionStore.maxSessions)). Close an existing session first."
            self.viewModel = vm
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Thin macOS-style title bar
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)
                Text(server.displayName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(uiColor: theme.chromeForegroundColor).opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color(uiColor: theme.chromeForegroundColor).opacity(0.6))
                        .frame(width: 18, height: 18)
                        .background(Color(uiColor: theme.chromeElevatedColor))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("terminal.pane.close")
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Color(uiColor: theme.chromeBackgroundColor))

            TerminalSurfaceView(viewModel: viewModel, showExtraKeys: false, onReconnect: {
                viewModel.connect(using: modelContext)
            })
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color(uiColor: theme.chromeBorderColor), lineWidth: 1)
        )
        .onAppear {
            viewModel.connect(using: modelContext)
        }
        .terminalAlerts(viewModel)
    }

    private var statusColor: Color {
        if viewModel.errorMessage != nil { return .red }
        if viewModel.statusText != nil { return .orange }
        return .green
    }
}
