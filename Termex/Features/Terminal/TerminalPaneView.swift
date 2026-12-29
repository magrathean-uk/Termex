import SwiftData
import SwiftUI
import TerminalKit

struct TerminalPaneView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.termexSceneID) private var sceneID
    private var theme: TerminalColorScheme {
        AppSettings.shared.terminalColorScheme
    }

    /// The session in the store. The surface gate creates it when the pane appears.
    private var viewModel: TerminalSessionViewModel? {
        SessionStore.shared.existingViewModel(for: server.id)
    }

    private var ownedController: TerminalController? {
        guard SessionStore.shared.ownerScene(of: server.id) == sceneID else { return nil }
        return viewModel?.terminalController
    }

    let server: ServerProfile
    /// False for a pane behind the one in front.
    let isShown: Bool
    /// Set for a temporary member of a named workplace.
    let onAddToWorkplace: (() -> Void)?
    /// Runs a snippet that Shortcuts or Siri sent to this server.
    let onShortcutSnippet: (Snippet) -> Void
    let onClose: () -> Void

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
                    .font(TermexDesign.Typography.rowTitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if ownedController != nil || onAddToWorkplace != nil {
                    Menu {
                        if ownedController != nil {
                            Button("Clear Screen", systemImage: "rectangle.dashed") {
                                ownedController?.clearScreen()
                            }
                            Button("Clear Scrollback", systemImage: "text.line.first.and.arrowtriangle.forward") {
                                ownedController?.clearScrollback()
                            }
                            Button("Reset Terminal", systemImage: "arrow.counterclockwise.circle") {
                                ownedController?.resetTerminal()
                            }
                        }
                        if let onAddToWorkplace {
                            Section {
                                Button("Add to Workspace", systemImage: "plus.rectangle.on.folder", action: onAddToWorkplace)
                                    .accessibilityIdentifier("terminal.pane.addToWorkplace")
                            }
                        }
                    } label: {
                        Label("Pane Options", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.secondary)
                            .frame(width: TermexDesign.Control.minTapSize, height: TermexDesign.Control.minTapSize)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("terminal.pane.display")
                }
                DisconnectButton(stopsCommands: viewModel?.disconnectStopsCommands ?? false, action: onClose) {
                    Label("Disconnect \(server.displayName)", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                        .frame(width: TermexDesign.Control.minTapSize, height: TermexDesign.Control.minTapSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("terminal.pane.close")
            }
            .padding(.horizontal, 10)
            .frame(height: TermexDesign.Control.compactPillMinHeight)
            .background(Color(uiColor: theme.chromeBackgroundColor))
            .environment(\.colorScheme, theme.preferredChromeColorScheme)

            TerminalSurfaceGate(server: server, compact: true, onBackToLibrary: onBackToLibrary) { viewModel in
                TerminalSurfaceView(viewModel: viewModel, showExtraKeys: false)
                    .onAppear {
                        viewModel.connect(using: modelContext)
                    }
                    .task(id: ShortcutSnippetDelivery.activeRequestID) {
                        await ShortcutSnippetDelivery(
                            viewModel: viewModel,
                            modelContext: modelContext,
                            run: onShortcutSnippet
                        ).deliver()
                    }
                    .terminalAlerts(viewModel)
            }
            .environment(\.terminalPaneIsShown, isShown)
        }
        .clipShape(.rect(cornerRadius: TermexDesign.Radius.card, style: .continuous))
    }

    /// Leaving the workspace keeps the session running.
    private func onBackToLibrary() {
        RootRoutePersistence.clear(scene: sceneID)
        dismiss()
    }

    private var indicator: TerminalConnectionIndicator {
        viewModel?.connectionIndicator ?? .idle
    }
}
