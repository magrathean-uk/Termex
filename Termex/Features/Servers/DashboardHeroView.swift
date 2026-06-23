import SwiftUI

/// Compact dashboard summary shown at the top of the server list.
struct DashboardHeroView: View {
    struct Metric: Identifiable {
        let id = UUID()
        let title: String
        let value: Int
        let systemImage: String
        let tint: Color
        /// Only tint the value when it's "live" (e.g. active > 0, issues > 0).
        let emphasizeWhenNonZero: Bool
    }

    let metrics: [Metric]
    let onQuickConnect: () -> Void
    let onImportTailnet: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                ForEach(metrics) { metric in
                    metricTile(metric)
                }
            }

            HStack(spacing: 10) {
                Button(action: onQuickConnect) {
                    Label("Quick Connect", systemImage: "bolt.fill")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: TermexDesign.Control.minTapSize)
                }
                .buttonStyle(.borderedProminent)
                .tint(TermexDesign.Brand.accent)
                .accessibilityIdentifier("root.quickConnect")

                Button(action: onImportTailnet) {
                    Label("Tailnet", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: TermexDesign.Control.minTapSize)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("root.importTailnet")
            }
        }
    }

    private func metricTile(_ metric: Metric) -> some View {
        let isLive = metric.emphasizeWhenNonZero && metric.value > 0
        return VStack(spacing: 4) {
            Image(systemName: metric.systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isLive ? metric.tint : Color.secondary)
            Text("\(metric.value)")
                .font(.headline.weight(.semibold))
                .foregroundStyle(isLive ? metric.tint : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
                .animation(TermexDesign.Motion.standard, value: metric.value)
            Text(metric.title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: TermexDesign.Radius.field, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        }
        .overlay {
            RoundedRectangle(cornerRadius: TermexDesign.Radius.field, style: .continuous)
                .stroke(Color(.separator).opacity(0.18), lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(metric.title): \(metric.value)")
    }
}
