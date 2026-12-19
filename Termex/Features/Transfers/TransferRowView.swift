import SwiftUI

struct TransferRowView: View {
    var registry: TransferEngineRegistry
    let record: TransferRecord
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onReveal: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: record.kind == .upload ? "arrow.up.doc" : "arrow.down.doc")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(fileName)
                    .font(TermexDesign.Typography.rowTitle)
                    .lineLimit(1)
                Spacer(minLength: 8)
                trailing
            }

            Text(record.remotePath)
                .font(TermexDesign.Typography.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if record.state == .running || record.state == .retrying {
                ProgressView(value: Double(record.bytesTransferred), total: max(1, Double(record.bytesTotal)))
                    .animation(nil, value: record.bytesTransferred)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(byteSummary)
                            .font(TermexDesign.Typography.chromeMeta)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .contentTransition(.identity)
                        if !rateSummary.isEmpty {
                            Text(rateSummary)
                                .font(TermexDesign.Typography.chromeMeta)
                                .monospacedDigit()
                                .lineLimit(1)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    Button("Cancel", action: onCancel)
                        .buttonStyle(.borderless)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 4)
        .animation(TermexDesign.Motion.standard, value: record.state)
    }

    private var fileName: String {
        let path = record.kind == .upload ? record.localPath : record.remotePath
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }

    @ViewBuilder
    private var trailing: some View {
        switch record.state {
        case .queued:
            statusChip("queued", tint: .secondary)
        case .running:
            statusChip("\(Int(percent * 100))%", tint: .primary)
                .monospacedDigit()
        case .paused:
            statusChip("paused", tint: .secondary)
        case .resumable:
            HStack(spacing: 8) {
                statusChip("resumable", tint: .orange)
                trailingAction("Resume", action: onRetry)
            }
        case .retrying:
            statusChip("retrying", tint: .orange)
        case .completedVerified:
            Button("verified", systemImage: "checkmark", action: onReveal)
                .font(TermexDesign.Typography.badge)
                .buttonStyle(.borderless)
                .foregroundStyle(.green)
        case .completedUnverified:
            statusChip("unverified", tint: .yellow, systemImage: "exclamationmark.triangle.fill")
        case .failed:
            HStack(spacing: 8) {
                statusChip(record.failureReason ?? "failed", tint: .red)
                trailingAction("Retry", action: onRetry)
            }
        case .cancelled:
            HStack(spacing: 8) {
                statusChip("cancelled", tint: .secondary)
                trailingAction("Retry", action: onRetry)
            }
        }
    }

    private func statusChip(_ text: String, tint: Color, systemImage: String? = nil) -> some View {
        Group {
            if let systemImage {
                Label(text, systemImage: systemImage)
            } else {
                Text(text)
            }
        }
        .font(TermexDesign.Typography.badge)
        .lineLimit(1)
        .foregroundStyle(tint)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func trailingAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.bordered)
            .controlSize(.small)
    }

    private var percent: Double {
        guard record.bytesTotal > 0 else { return 0 }
        return min(max(Double(record.bytesTransferred) / Double(record.bytesTotal), 0), 1)
    }

    private var byteSummary: String {
        let done = ByteCountFormatter.string(fromByteCount: record.bytesTransferred, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: record.bytesTotal, countStyle: .file)
        return "\(done) of \(total)"
    }

    private var rateSummary: String {
        TransferRateEstimator.summary(bytesPerSecond: record.bytesPerSecond, eta: record.etaSeconds)
    }
}
