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

    var body: some View {
        HStack(spacing: 10) {
            ForEach(metrics) { metric in
                metricTile(metric)
            }
        }
        .padding(.vertical, 4)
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(metric.title): \(metric.value)")
    }
}
