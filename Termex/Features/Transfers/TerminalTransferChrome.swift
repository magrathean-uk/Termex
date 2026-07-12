import SwiftUI

struct TerminalTransferChrome: View {
    var engine: TransferEngine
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
                        .font(TermexDesign.Typography.caption.monospaced())
                        .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(width: cwdWidth, alignment: .leading)
                        .clipped()
                        .accessibilityIdentifier("terminal.transfer.cwd")

                    if remoteCWD == nil {
                        TerminalTransferIconButton(
                            systemName: "questionmark",
                            foreground: Color(uiColor: theme.chromeSecondaryColor),
                            action: onCWDInfoTap
                        )
                            .accessibilityLabel("Enable shell integration")
                            .accessibilityIdentifier("terminal.transfer.cwdInfo")
                    }

                    Spacer(minLength: 8)

                    TerminalTransferIconButton(
                        systemName: "arrow.up.doc",
                        foreground: Color(uiColor: theme.chromeForegroundColor),
                        isEnabled: transfersAvailable,
                        action: onPlus
                    )
                        .accessibilityLabel("Upload")
                        .accessibilityHint(
                            transfersAvailable
                                ? "Choose local files to upload to the current remote folder"
                                : "Available after SSH authentication"
                        )
                        .accessibilityIdentifier("terminal.transfer.upload")

                    TerminalTransferIconButton(
                        systemName: "arrow.down.doc",
                        foreground: Color(uiColor: theme.chromeForegroundColor),
                        isEnabled: transfersAvailable,
                        action: onDownload
                    )
                        .accessibilityLabel("Download")
                        .accessibilityHint(
                            transfersAvailable
                                ? "Download a remote file from this session"
                                : "Available after SSH authentication"
                        )
                        .accessibilityIdentifier("terminal.transfer.download")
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

    private var cwdWidth: CGFloat {
        min(max(CGFloat(displayCWD.count) * 7.5, 20), 140)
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

}

private struct TerminalTransferIconButton: View {
    let systemName: String
    let foreground: Color
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: TermexDesign.Icon.chrome, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: 30, height: 34)
        }
        .buttonStyle(.plain)
        .frame(width: TermexDesign.Control.minTapSize, height: TermexDesign.Control.minTapSize)
        .contentShape(Rectangle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
    }
}
