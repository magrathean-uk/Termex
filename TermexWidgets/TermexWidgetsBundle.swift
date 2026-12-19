import ActivityKit
import SwiftUI
import WidgetKit

@main
struct TermexWidgetsBundle: WidgetBundle {
    var body: some Widget {
        TermexLiveActivityWidget()
    }
}

struct TermexLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TermexLiveActivityAttributes.self) { context in
            TermexLiveActivityLockScreenView(state: context.state, isStale: context.isStale)
                .activityBackgroundTint(Color(.secondarySystemBackground))
                .activitySystemActionForegroundColor(.accentColor)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if context.state.activeSessions > 0 {
                        TermexLiveActivityMetric(title: "SSH", value: "\(context.state.activeSessions)")
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.totalTransfers > 0 {
                        TermexLiveActivityMetric(title: "Transfers", value: "\(context.state.totalTransfers)")
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.isStale {
                        Text("Status not confirmed")
                            .font(TermexLiveActivityStyle.captionFont)
                            .foregroundStyle(.secondary)
                    } else if let fraction = context.state.transferFraction, context.state.totalTransfers == 1 {
                        TermexTransferProgressView(state: context.state, fraction: fraction)
                    } else {
                        Text(context.state.detailLine)
                            .font(TermexLiveActivityStyle.captionFont)
                            .lineLimit(2)
                    }
                }
            } compactLeading: {
                Image(systemName: context.isStale ? "questionmark.circle" : context.state.compactSymbol)
            } compactTrailing: {
                Text(context.isStale ? "Not live" : context.state.compactText)
                    .font(TermexLiveActivityStyle.captionFont.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            } minimal: {
                Image(systemName: context.isStale ? "questionmark.circle" : context.state.compactSymbol)
            }
        }
    }
}

private enum TermexLiveActivityStyle {
    static let radius: CGFloat = 10
    static let captionFont = Font.system(size: 12)
    static let bodyFont = Font.system(size: 14)
    static let metricFont = Font.system(size: 18, weight: .semibold, design: .monospaced)
}

private struct TermexTransferProgressView: View {
    let state: TermexLiveActivityAttributes.ContentState
    let fraction: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(
                state.headline,
                systemImage: state.transferDirection == "up" ? "arrow.up" : "arrow.down"
            )
            .font(TermexLiveActivityStyle.captionFont)
            .lineLimit(1)
            ProgressView(value: fraction)
        }
        .padding(10)
        .background(.primary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: TermexLiveActivityStyle.radius, style: .continuous))
    }
}

private struct TermexLiveActivityLockScreenView: View {
    let state: TermexLiveActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: isStale ? "questionmark.circle" : "terminal")
                    .font(TermexLiveActivityStyle.captionFont.weight(.semibold))
                    .frame(width: 24, height: 24)
                    .background(.primary.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: TermexLiveActivityStyle.radius, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(isStale ? "Termex status not confirmed" : state.headline)
                        .font(TermexLiveActivityStyle.bodyFont.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)

                    Text(isStale ? "Open Termex to refresh" : state.detailLine)
                        .font(TermexLiveActivityStyle.captionFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
            }

            if !isStale, state.totalTransfers == 1, let fraction = state.transferFraction {
                TermexTransferProgressView(state: state, fraction: fraction)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

private struct TermexLiveActivityMetric: View {
    let title: String
    let value: String
    var boxed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(TermexLiveActivityStyle.metricFont)
            Text(title)
                .font(TermexLiveActivityStyle.captionFont)
                .foregroundStyle(.secondary)
        }
        .modifier(TermexMetricContainer(boxed: boxed))
    }
}

private struct TermexMetricContainer: ViewModifier {
    let boxed: Bool

    func body(content: Content) -> some View {
        if boxed {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(.primary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: TermexLiveActivityStyle.radius, style: .continuous))
        } else {
            content
        }
    }
}
