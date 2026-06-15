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
                    .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(fileName)
                    .font(TermexDesign.Typography.rowTitle)
                    .lineLimit(1)
                Spacer(minLength: 8)
                trailing
            }

            Text(record.remotePath)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if record.state == .running || record.state == .retrying {
                ProgressView(value: Double(record.bytesTransferred), total: max(1, Double(record.bytesTotal)))
                    .animation(TermexDesign.Motion.standard, value: record.bytesTransferred)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(byteSummary)
                            .font(TermexDesign.Typography.chromeMeta)
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                        if !rateSummary.isEmpty {
                            Text(rateSummary)
                                .font(TermexDesign.Typography.chromeMeta)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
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
            Text("queued")
                .font(TermexDesign.Typography.badge)
                .foregroundStyle(.secondary)
        case .running:
            Text("\(Int(percent * 100))%")
                .font(TermexDesign.Typography.badge)
                .monospacedDigit()
        case .paused:
            Text("paused")
                .font(TermexDesign.Typography.badge)
                .foregroundStyle(.secondary)
        case .resumable:
            HStack(spacing: 8) {
                Text("resumable")
                    .font(TermexDesign.Typography.badge)
                    .foregroundStyle(.orange)
                Button("Resume", action: onRetry)
                    .buttonStyle(.borderless)
            }
        case .retrying:
            Text("retrying")
                .font(TermexDesign.Typography.badge)
                .foregroundStyle(.orange)
        case .completedVerified:
            Button(action: onReveal) {
                Label("verified", systemImage: "checkmark.seal.fill")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.green)
        case .completedUnverified:
            Label("unverified", systemImage: "exclamationmark.triangle.fill")
                .font(TermexDesign.Typography.badge)
                .foregroundStyle(.yellow)
        case .failed:
            HStack(spacing: 8) {
                Text(record.failureReason ?? "failed")
                    .font(TermexDesign.Typography.badge)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                Button("Retry", action: onRetry)
                    .buttonStyle(.borderless)
            }
        case .cancelled:
            HStack(spacing: 8) {
                Text("cancelled")
                    .font(TermexDesign.Typography.badge)
                    .foregroundStyle(.secondary)
                Button("Retry", action: onRetry)
                    .buttonStyle(.borderless)
            }
        }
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
