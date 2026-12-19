import SwiftData
import SwiftUI

struct TerminalPaneView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: TerminalSessionViewModel?
    @Environment(\.termexSceneID) private var sceneID
    private var theme: TerminalColorScheme {
        AppSettings.shared.terminalColorScheme
    }

    let server: ServerProfile
    let onClose: () -> Void

    init(server: ServerProfile, onClose: @escaping () -> Void) {
        self.server = server
        self.onClose = onClose
        // Refused at the session limit: no model exists, so nothing can connect.
        _viewModel = State(initialValue: SessionStore.shared.viewModel(for: server))
    }

    var body: some View {
        VStack(spacing: 0) {
            // Pane header: session name, status and close.
            HStack(spacing: 6) {
                TermexStatusDot(
                    color: indicator.color,
                    isPending: indicator.isPending,
                    size: 6,
                    accessibilityLabel: indicator.accessibilityLabel
                )
                Text(server.displayName)
                    .font(TermexDesign.Typography.chromeMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onClose) {
                    Label("Disconnect \(server.displayName)", systemImage: "xmark")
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

            if let viewModel {
                TerminalSurfaceGate(server: server, compact: true, onBackToLibrary: onBackToLibrary) {
                    TerminalSurfaceView(viewModel: viewModel, showExtraKeys: false)
                        .onAppear {
                            viewModel.connect(using: modelContext)
                        }
                        .terminalAlerts(viewModel)
                }
            } else {
                SessionLimitView(
                    serverName: server.displayName,
                    compact: true,
                    onBackToLibrary: onBackToLibrary,
                    onRetry: { viewModel = SessionStore.shared.viewModel(for: server) }
                )
            }
        }
        .clipShape(.rect(cornerRadius: TermexDesign.Radius.card, style: .continuous))
    }

    /// Leaving the workspace keeps the session running.
    private func onBackToLibrary() {
        dismiss()
    }

    private var indicator: TerminalConnectionIndicator {
        viewModel?.connectionIndicator ?? .idle
    }
}
