import SwiftUI

struct TransferRowView: View {
    var registry: TransferEngineRegistry
    let record: TransferRecord
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: record.kind == .upload ? "arrow.up.doc" : "arrow.down.doc")
                    .font(TermexDesign.Typography.rowTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(fileName)
                    .font(TermexDesign.Typography.rowTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                trailing
            }

            Text(record.remotePath)
                .font(TermexDesign.Typography.metadata.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .environment(\.layoutDirection, .leftToRight)

            if let reason = failureExplanation {
                Text(reason)
                    .font(TermexDesign.Typography.metadata)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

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
                                .lineLimit(2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    Button("Cancel", action: onCancel)
                        .buttonStyle(.borderless)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else if TransferClassification.canCancel(record.state) {
                HStack {
                    Spacer(minLength: 8)
                    Button("Cancel", action: onCancel)
                        .buttonStyle(.borderless)
                }
            } else if record.state == .failed {
                // A failed transfer stays listed, with its partial file, until it is removed.
                HStack {
                    Spacer(minLength: 8)
                    Button("Remove", role: .destructive, action: onRemove)
                        .buttonStyle(.borderless)
                }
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
            statusChip("verified", tint: .green, systemImage: "checkmark")
        case .completedUnverified:
            HStack(spacing: 8) {
                statusChip("unverified", tint: .yellow, systemImage: "exclamationmark.triangle.fill")
                if record.canRetry { trailingAction("Retry", action: onRetry) }
            }
        case .failed:
            HStack(spacing: 8) {
                statusChip("failed", tint: .red)
                if record.canRetry { trailingAction("Retry", action: onRetry) }
            }
        case .cancelled:
            HStack(spacing: 8) {
                statusChip("cancelled", tint: .secondary)
                if record.canRetry { trailingAction("Retry", action: onRetry) }
            }
        }
    }

    /// Failure detail wraps on its own line so a long reason cannot push the
    /// Retry button off-screen.
    private var failureExplanation: String? {
        guard record.state == .failed else { return nil }
        let reason = record.failureReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return reason.isEmpty ? nil : Self.failureText(for: reason)
    }

    /// The engine stores short codes for its own reasons, and saved records hold them, so they become sentences
    /// only here. Every other reason is text already.
    static func failureText(for reason: String) -> String {
        switch reason {
        case "integrityMismatch":
            return "The copy does not match the original file. Try again."
        case "recordNotSaved":
            return "The file arrived, but Termex could not save the result. Check the free space on this device, then try again."
        case "unsafeDestination":
            return "Termex can't save a file at this place on the device. Download it again from Files."
        case "appTerminated":
            return "Termex closed before the transfer finished. Try again."
        case "backgroundExpired":
            return "The transfer stopped while Termex was in the background. Try again."
        default:
            return reason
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
