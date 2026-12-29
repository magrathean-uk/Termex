import SSHCore
import SwiftUI

struct TransferRowView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                Text(Self.fileName(of: record))
                    .font(TermexDesign.Typography.rowTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                trailing
            }

            Text(RemoteNameDisplay.name(record.remotePath))
                .font(TermexDesign.Typography.metadata.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .environment(\.layoutDirection, .leftToRight)

            if let reason = failureExplanation {
                Text(RemoteNameDisplay.message(reason))
                    .font(TermexDesign.Typography.metadata)
                    .foregroundStyle(record.state == .failed ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if record.state == .running || record.state == .retrying {
                // The size of a folder download is not known before its end.
                if record.bytesTotal > 0 {
                    ProgressView(
                        value: min(Double(record.bytesTransferred), Double(record.bytesTotal)),
                        total: Double(record.bytesTotal)
                    )
                    .animation(nil, value: record.bytesTransferred)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(byteSummary)
                            .font(TermexDesign.Typography.chromeMeta)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .contentTransition(.identity)
                        let rate = rateSummary
                        if !rate.isEmpty {
                            Text(rate)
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
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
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
            } else if let url = record.downloadedFileURL() {
                DownloadedFileActions(url: url, onDeleted: onRemove)
            }
        }
        .padding(.vertical, 4)
        // The list would line the separator up with the status word at the end of the row.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .animation(reduceMotion ? nil : TermexDesign.Motion.standard, value: record.state)
    }

    static func fileName(of record: TransferRecord) -> String {
        let path = record.kind == .upload ? record.localPath : record.remotePath
        let name = (path as NSString).lastPathComponent
        return RemoteNameDisplay.name(name.isEmpty ? path : name)
    }

    @ViewBuilder
    private var trailing: some View {
        switch record.state {
        case .queued:
            statusChip("Queued", tint: .secondary)
        case .running:
            statusChip(record.bytesTotal > 0 ? "\(Int(percent * 100))%" : "Running", tint: .primary)
                .monospacedDigit()
        case .paused:
            statusChip("Paused", tint: .secondary)
        case .resumable:
            HStack(spacing: 8) {
                statusChip("Resumable", tint: .orange)
                trailingAction("Resume", action: onRetry)
            }
        case .retrying:
            statusChip("Retrying", tint: .orange)
        case .completedVerified:
            statusChip("Verified", tint: .green, systemImage: "checkmark")
        case .completedUnverified:
            HStack(spacing: 8) {
                statusChip(record.isIncompleteCopy ? "Incomplete" : "Unverified", tint: .yellow, systemImage: "exclamationmark.triangle.fill")
                if record.canRetry { trailingAction("Retry", action: onRetry) }
            }
        case .failed:
            HStack(spacing: 8) {
                statusChip("Failed", tint: .red)
                if record.canRetry { trailingAction("Retry", action: onRetry) }
            }
        case .cancelled:
            HStack(spacing: 8) {
                statusChip("Cancelled", tint: .secondary)
                if record.canRetry { trailingAction("Retry", action: onRetry) }
            }
        }
    }

    /// Failure detail wraps on its own line so a long reason cannot push the
    /// Retry button off-screen.
    private var failureExplanation: String? {
        // An unverified transfer can say why it could not be checked, or what an incomplete folder left out.
        guard record.state == .failed || record.state == .completedUnverified else { return nil }
        let reason = record.failureReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return reason.isEmpty ? nil : Self.failureText(for: reason)
    }

    /// The engine stores short codes for its own reasons, and saved records hold them, so they become sentences
    /// only here. Records of earlier versions can also hold the raw form of an error. Every other reason is text already.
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
            return storedError(reason)?.localizedDescription ?? reason
        }
    }

    /// Reads an error back from its raw form, such as `permissionDenied(path: Optional("/srv"))`.
    private static func storedError(_ reason: String) -> (any Error)? {
        let parts = reason.split(separator: "\"", omittingEmptySubsequences: false)
        let detail = parts.count > 2 ? parts.dropFirst().dropLast().joined(separator: "\"") : nil
        switch reason.prefix(while: { $0 != "(" }) {
        case "permissionDenied": return SFTPError.permissionDenied(path: detail)
        case "noSuchFile": return SFTPError.noSuchFile(path: detail)
        case "serverFailure": return SFTPError.serverFailure(message: detail ?? "")
        case "invalidPacket": return SFTPError.invalidPacket
        case "unexpectedPacket": return SFTPError.unexpectedPacket
        case "subsystemUnavailable": return SFTPError.subsystemUnavailable
        case "channelClosed": return SFTPError.channelClosed
        case "endOfFile": return SFTPError.endOfFile
        case "badMessage": return SFTPError.badMessage
        case "noConnection": return SFTPError.noConnection
        case "connectionLost": return SFTPError.connectionLost
        case "operationUnsupported": return SFTPError.operationUnsupported
        case "timeout": return SSHCoreError.timeout
        case "authenticationFailed": return SSHCoreError.authenticationFailed
        default: return nil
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
        guard record.bytesTotal > 0 else { return done }
        let total = ByteCountFormatter.string(fromByteCount: record.bytesTotal, countStyle: .file)
        return "\(done) of \(total)"
    }

    private var rateSummary: String {
        TransferRateEstimator.summary(bytesPerSecond: record.bytesPerSecond, eta: record.etaSeconds)
    }
}
