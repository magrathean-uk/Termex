import SwiftData
import SwiftUI

struct TerminalPaneView: View {
    @Environment(\.modelContext) private var modelContext
    private var viewModel: TerminalSessionViewModel
    private var theme: TerminalColorScheme {
        AppSettings.shared.terminalColorScheme
    }

    let server: ServerProfile
    let onClose: () -> Void

    init(server: ServerProfile, onClose: @escaping () -> Void) {
        self.server = server
        self.onClose = onClose
        if let vm = SessionStore.shared.viewModel(for: server) {
            viewModel = vm
        } else {
            let vm = TerminalSessionViewModel(server: server)
            vm.errorMessage = "Session limit reached (\(SessionStore.maxSessions)). Close an existing session first."
            viewModel = vm
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Pane header: session name, status and close.
            HStack(spacing: 6) {
                TermexStatusDot(color: statusColor, isPending: isPending, size: 6)
                Text(server.displayName)
                    .font(TermexDesign.Typography.chromeMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onClose) {
                    Label("Close \(server.displayName)", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                        .frame(width: TermexDesign.Control.minTapSize, height: TermexDesign.Control.minTapSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("terminal.pane.close")
            }
            .padding(.leading, 10)
            .frame(height: TermexDesign.Control.compactPillMinHeight)
            .background(Color(uiColor: theme.chromeBackgroundColor))
            .environment(\.colorScheme, theme.preferredChromeColorScheme)

            TerminalSurfaceView(viewModel: viewModel, showExtraKeys: false, onReconnect: {
                viewModel.connect(using: modelContext)
            }, onStartNewTmuxSession: {
                viewModel.requestStartNewTmuxSession(using: modelContext)
            })
        }
        .clipShape(.rect(cornerRadius: TermexDesign.Radius.card, style: .continuous))
        .onAppear {
            viewModel.connect(using: modelContext)
        }
        .terminalAlerts(viewModel)
    }

    private var statusColor: Color {
        if viewModel.errorMessage != nil { return .red }
        if viewModel.statusText != nil { return .orange }
        // Neutral until the connection is confirmed; a restored layout alone is not a live shell.
        return viewModel.isConnected ? .green : .secondary
    }

    private var isPending: Bool {
        viewModel.errorMessage == nil && viewModel.statusText != nil
    }
}
