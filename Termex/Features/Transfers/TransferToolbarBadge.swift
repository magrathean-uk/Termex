import SwiftUI

/// Toolbar label for in-progress (queued, running or retrying) transfers. The toolbar supplies the glass; the
/// label shows overall progress for one transfer or the count for several.
struct TransferToolbarBadge: View {
    var registry: TransferEngineRegistry

    var body: some View {
        let active = TransferClassification.inProgress(
            registry.activeAcrossAllServers + registry.recentAcrossAllServers + TransferUITestFixtures.active
        )
        if active.isEmpty {
            EmptyView()
        } else {
            let label = active.count == 1 ? "\(Int(percent(for: active) * 100))%" : "\(active.count)"
            HStack(spacing: 6) {
                ProgressView(value: percent(for: active))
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

    private func percent(for records: [TransferRecord]) -> Double {
        let total = records.reduce(0) { $0 + Double($1.bytesTotal) }
        let done = records.reduce(0) { $0 + Double($1.bytesTransferred) }
        guard total > 0 else { return 0 }
        return min(max(done / total, 0), 1)
    }
}
