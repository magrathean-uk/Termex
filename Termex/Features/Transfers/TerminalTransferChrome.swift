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
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Text(displayCWD)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("terminal.transfer.cwd")

                if remoteCWD == nil {
                    Button(action: onCWDInfoTap) {
                        Image(systemName: "info.circle")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Enable shell integration")
                    .accessibilityIdentifier("terminal.transfer.cwdInfo")
                }

                Spacer(minLength: 8)

                Button(action: onPlus) {
                    Image(systemName: "arrow.up.doc")
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Upload")
                .accessibilityIdentifier("terminal.transfer.upload")

                Button(action: onDownload) {
                    Image(systemName: "arrow.down.doc")
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.bordered)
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
                    .accessibilityIdentifier("terminal.transfer.progress")
            }
        }
    }

    private var displayCWD: String {
        remoteCWD?.isEmpty == false ? remoteCWD! : "~/"
    }

    private var hasRunningTransfers: Bool {
        engine.active.contains { $0.state == .running }
    }

    private func aggregateProgress() -> Double {
        let running = engine.active.filter { $0.state == .running }
        let total = running.reduce(0) { $0 + Double($1.bytesTotal) }
        let done = running.reduce(0) { $0 + Double($1.bytesTransferred) }
        return total > 0 ? done / total : 0
    }
}
