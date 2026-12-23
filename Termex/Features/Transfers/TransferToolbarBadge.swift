import SwiftUI

/// Toolbar label for in-progress (queued, running or retrying) transfers. The toolbar supplies the glass; the
/// label shows overall progress for one transfer or the count for several.
/// The ring also counts the finished files of a batch, so that it does not start again after each file.
struct TransferToolbarBadge: View {
    var registry: TransferEngineRegistry

    var body: some View {
        let records = registry.engineList.flatMap { $0.active + $0.recent } + TransferUITestFixtures.active
        let active = TransferClassification.inProgress(records)
        let progress = TransferProgressSummary.fraction(for: records) ?? 0
        if active.isEmpty {
            EmptyView()
        } else {
            // A folder download has no known size until it ends.
            let label = active.count == 1 && active[0].bytesTotal > 0 ? "\(Int(progress * 100))%" : "\(active.count)"
            HStack(spacing: 6) {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                Text(label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Transfers")
            .accessibilityValue(label)
            .accessibilityIdentifier("transfers.toolbarBadge")
        }
    }
}
