import SwiftUI

struct TransferToolbarBadge: View {
    var registry: TransferEngineRegistry

    var body: some View {
        let active = (registry.activeAcrossAllServers + TransferUITestFixtures.active).filter { $0.state == .running }
        if active.isEmpty {
            EmptyView()
        } else if active.count == 1 {
            pill(records: active, width: 84, label: "\(Int(percent(for: active) * 100))%")
        } else {
            pill(records: active, width: 56, label: "\(active.count)")
        }
    }

    private func pill(records: [TransferRecord], width: CGFloat, label: String) -> some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: TermexDesign.Radius.field, style: .continuous)
                .fill(Color.clear)
            GeometryReader { geometry in
                RoundedRectangle(cornerRadius: TermexDesign.Radius.field, style: .continuous)
                    .fill(Color.green.opacity(0.75))
                    .frame(width: geometry.size.width * percent(for: records))
            }
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.arrow.down")
                Text(label)
                    .font(TermexDesign.Typography.badge)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 8)
            .foregroundStyle(.primary)
        }
        .frame(width: width, height: 32)
        .termexGlassSurface(cornerRadius: 6, tint: Color(.secondarySystemBackground), interactive: true)
        .accessibilityLabel("Transfers")
        .accessibilityIdentifier("transfers.toolbarBadge")
    }

    private func percent(for records: [TransferRecord]) -> Double {
        let total = records.reduce(0) { $0 + Double($1.bytesTotal) }
        let done = records.reduce(0) { $0 + Double($1.bytesTransferred) }
        guard total > 0 else { return 0 }
        return min(max(done / total, 0), 1)
    }
}
