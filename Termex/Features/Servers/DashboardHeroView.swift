import SwiftUI

/// The dashboard hero shown at the top of the server list. A confident, glassy
/// summary of the current state with at-a-glance metrics and primary actions —
/// replaces the flat 4-number row with something that gives the app identity.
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
        VStack(spacing: TermexDesign.Spacing.m) {
            HStack(spacing: 10) {
                ForEach(metrics) { metric in
                    metricTile(metric)
                }
            }

            HStack(spacing: 10) {
                Button(action: onQuickConnect) {
                    Text("Quick Connect")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 42)
                }
                .buttonStyle(.glassProminent)
                .tint(TermexDesign.Brand.accent)
                .accessibilityIdentifier("root.quickConnect")

                Button(action: onImportTailnet) {
                    Label("Tailnet", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 42)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("root.importTailnet")
            }
        }
        .padding(TermexDesign.Spacing.m)
        .background {
            RoundedRectangle(cornerRadius: TermexDesign.Radius.tile, style: .continuous)
                .fill(TermexDesign.Brand.heroGradient)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: TermexDesign.Radius.tile))
        .overlay {
            RoundedRectangle(cornerRadius: TermexDesign.Radius.tile, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        }
        .shadow(color: TermexDesign.Elevation.cardColor, radius: TermexDesign.Elevation.cardRadius, y: TermexDesign.Elevation.cardY)
    }

    private func metricTile(_ metric: Metric) -> some View {
        let isLive = metric.emphasizeWhenNonZero && metric.value > 0
        return VStack(spacing: 4) {
            Image(systemName: metric.systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isLive ? metric.tint : Color.secondary)
            Text("\(metric.value)")
                .font(.system(.title2, design: .rounded).weight(.bold))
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
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: TermexDesign.Radius.control, style: .continuous)
                .fill(.ultraThinMaterial)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(metric.title): \(metric.value)")
    }
}
