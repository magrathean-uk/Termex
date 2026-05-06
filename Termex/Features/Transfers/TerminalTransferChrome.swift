import SwiftUI

struct TerminalTransferChrome: View {
    @ObservedObject var engine: TransferEngine
    let transfersAvailable: Bool
    let remoteCWD: String?
    let onPlus: () -> Void
    let onDownload: () -> Void
    let onCWDInfoTap: () -> Void
    let onProgressTap: () -> Void
    private var theme: TerminalColorScheme { AppSettings.shared.terminalColorScheme }

    var body: some View {
        VStack(spacing: 0) {
            TermexGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
                        .foregroundStyle(Color(uiColor: theme.chromeSecondaryColor))

                    Text(displayCWD)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("terminal.transfer.cwd")

                    if remoteCWD == nil {
                        TermexIconButton(
                            systemName: "info.circle",
                            variant: .inline,
                            foreground: Color(uiColor: theme.chromeSecondaryColor),
                            background: chromeButtonTint,
                            action: onCWDInfoTap
                        )
                            .accessibilityLabel("Enable shell integration")
                            .accessibilityIdentifier("terminal.transfer.cwdInfo")
                    }

                    Spacer(minLength: 8)

                    TermexIconButton(
                        systemName: "arrow.up.doc",
                        variant: .chrome,
                        foreground: Color(uiColor: theme.chromeForegroundColor),
                        background: chromeButtonTint,
                        action: onPlus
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

                    TermexIconButton(
                        systemName: "arrow.down.doc",
                        variant: .chrome,
                        foreground: Color(uiColor: theme.chromeForegroundColor),
                        background: chromeButtonTint,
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
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(chromeBackground)
            .overlay(alignment: .top) {
                Divider()
                    .overlay(Color(uiColor: theme.chromeBorderColor))
            }

            if hasRunningTransfers {
                ZStack {
                    ProgressView(value: aggregateProgress(), total: 1)
                        .progressViewStyle(.linear)
                        .tint(.green)
                        .frame(height: 2)
                }
                    .frame(maxWidth: .infinity)
                    .frame(height: TermexDesign.Control.minTapSize)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onProgressTap)
                    .accessibilityLabel("Transfer progress")
                    .accessibilityHint("Opens transfer details")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction(named: "Open transfer details") {
                        onProgressTap()
                    }
                    .accessibilityIdentifier("terminal.transfer.progress")
            }
        }
    }

    private var displayCWD: String {
        remoteCWD?.isEmpty == false ? remoteCWD! : "~/"
    }

    private var hasRunningTransfers: Bool {
        !runningTransfers.isEmpty
    }

    private func aggregateProgress() -> Double {
        let total = runningTransfers.reduce(0) { $0 + Double($1.bytesTotal) }
        let done = runningTransfers.reduce(0) { $0 + Double($1.bytesTransferred) }
        return total > 0 ? done / total : 0
    }

    private var runningTransfers: [TransferRecord] {
        let active = engine.active.filter { $0.state == .running }
        if !active.isEmpty {
            return active
        }
        return TransferUITestFixtures.active.filter { $0.state == .running }
    }

    private var chromeBackground: Color {
        Color(uiColor: theme.chromeBackgroundColor).opacity(theme.group == .dark ? 0.94 : 0.9)
    }

    private var chromeButtonTint: Color {
        theme.group == .dark ? Color.white.opacity(0.1) : Color.black.opacity(0.1)
    }
}
