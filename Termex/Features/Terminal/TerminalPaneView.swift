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
            // Thin macOS-style title bar
            TermexGlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    TermexStatusDot(color: statusColor, isPending: isPending, size: 6)
                    Text(server.displayName)
                        .font(TermexDesign.Typography.chromeMeta)
                        .foregroundStyle(Color(uiColor: theme.chromeForegroundColor).opacity(0.85))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .clipped()
                    Spacer(minLength: 4)
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
                            .foregroundStyle(Color(uiColor: theme.chromeForegroundColor).opacity(0.6))
                            .frame(width: 30, height: 34)
                    }
                    .buttonStyle(.plain)
                    .frame(width: TermexDesign.Control.minTapSize, height: TermexDesign.Control.minTapSize)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("terminal.pane.close")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: TermexDesign.Control.compactPillMinHeight)
            .background(Color(uiColor: theme.chromeBackgroundColor).opacity(theme.group == .dark ? 0.9 : 0.84))

            TerminalSurfaceView(viewModel: viewModel, showExtraKeys: false, onReconnect: {
                viewModel.connect(using: modelContext)
            })
        }
        .clipShape(RoundedRectangle(cornerRadius: TermexDesign.Radius.card))
        .overlay(
            RoundedRectangle(cornerRadius: TermexDesign.Radius.card)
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

    private var isPending: Bool {
        viewModel.errorMessage == nil && viewModel.statusText != nil
    }
}
