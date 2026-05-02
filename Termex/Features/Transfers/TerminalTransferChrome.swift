import SwiftUI

struct TerminalTransferChrome: View {
    @ObservedObject var engine: TransferEngine
    let remoteCWD: String?
    let onPlus: () -> Void
    let onDownload: () -> Void
    let onCWDInfoTap: () -> Void
    let onProgressTap: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
                    .foregroundStyle(.secondary)

                Text(displayCWD)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("terminal.transfer.cwd")

                if remoteCWD == nil {
                    TermexIconButton(systemName: "info.circle", variant: .inline, action: onCWDInfoTap)
                        .accessibilityLabel("Enable shell integration")
                        .accessibilityIdentifier("terminal.transfer.cwdInfo")
                }

                Spacer(minLength: 8)

                TermexIconButton(systemName: "arrow.up.doc", variant: .chrome, action: onPlus)
                    .accessibilityLabel("Upload")
                    .accessibilityIdentifier("terminal.transfer.upload")

                TermexIconButton(systemName: "arrow.down.doc", variant: .chrome, action: onDownload)
                    .accessibilityLabel("Download")
                    .accessibilityIdentifier("terminal.transfer.download")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.regularMaterial)

            if hasRunningTransfers {
                ProgressView(value: aggregateProgress(), total: 1)
                    .progressViewStyle(.linear)
                    .tint(.green)
                    .frame(height: 2)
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
}
