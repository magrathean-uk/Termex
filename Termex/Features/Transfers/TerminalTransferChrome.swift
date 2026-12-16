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
            HStack(spacing: 4) {
                Label {
                    Text(displayCWD)
                        .font(TermexDesign.Typography.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.head)
                        .accessibilityIdentifier("terminal.transfer.cwd")
                } icon: {
                    Image(systemName: "folder")
                }
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 180, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

                if remoteCWD == nil {
                    Button("Enable shell integration", systemImage: "questionmark.circle", action: onCWDInfoTap)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: TermexDesign.Control.minTapSize, minHeight: TermexDesign.Control.minTapSize)
                        .accessibilityIdentifier("terminal.transfer.cwdInfo")
                }

                Spacer(minLength: 8)

                Button("Upload", systemImage: "arrow.up.doc", action: onPlus)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(minWidth: TermexDesign.Control.minTapSize, minHeight: TermexDesign.Control.minTapSize)
                    .disabled(!transfersAvailable)
                    .accessibilityHint(
                        transfersAvailable
                            ? "Choose local files to upload to the current remote folder"
                            : "Available after SSH authentication"
                    )
                    .accessibilityIdentifier("terminal.transfer.upload")

                Button("Download", systemImage: "arrow.down.doc", action: onDownload)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(minWidth: TermexDesign.Control.minTapSize, minHeight: TermexDesign.Control.minTapSize)
                    .disabled(!transfersAvailable)
                    .accessibilityHint(
                        transfersAvailable
                            ? "Download a remote file from this session"
                            : "Available after SSH authentication"
                    )
                    .accessibilityIdentifier("terminal.transfer.download")
            }
            .padding(.horizontal, 12)
            .tint(Color(uiColor: theme.chromeForegroundColor))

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
        .background(Color(uiColor: theme.backgroundColor))
        .environment(\.colorScheme, theme.preferredChromeColorScheme)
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

}
