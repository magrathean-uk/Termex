import SwiftUI

/// Compact dashboard summary shown at the top of the server list.
struct DashboardHeroView: View {
    struct Metric: Identifiable {
        var id: String { title }
        let title: String
        let value: Int
        let systemImage: String
        let tint: Color
        /// Only tint the value when it's "live" (e.g. active > 0, issues > 0).
        let emphasizeWhenNonZero: Bool
    }

    let metrics: [Metric]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(metrics) { metric in
                metricTile(metric)
            }
        }
        .padding(.vertical, 4)
    }

    private func metricTile(_ metric: Metric) -> some View {
        let isLive = metric.emphasizeWhenNonZero && metric.value > 0
        return VStack(spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: metric.systemImage)
                    .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
                    .foregroundStyle(isLive ? metric.tint : Color.secondary)
                Text("\(metric.value)")
                    .font(TermexDesign.Typography.rowTitle.monospacedDigit())
                    .foregroundStyle(isLive ? metric.tint : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .contentTransition(.numericText())
                    .animation(TermexDesign.Motion.standard, value: metric.value)
            }
            Text(metric.title)
                .font(TermexDesign.Typography.chromeMeta.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(metric.title): \(metric.value)")
    }
}
