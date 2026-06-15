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
            TermexLiveActivityLockScreenView(state: context.state)
                .activityBackgroundTint(Color(.systemBackground))
                .activitySystemActionForegroundColor(.accentColor)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    TermexLiveActivityMetric(
                        title: "Sessions",
                        value: "\(context.state.activeSessions)"
                    )
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TermexLiveActivityMetric(
                        title: "Transfers",
                        value: "\(context.state.runningTransfers)"
                    )
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let progress = TermexTransferProgress(state: context.state) {
                        TermexTransferProgressView(progress: progress)
                    } else {
                        Text(context.state.summary)
                            .font(.caption)
                            .lineLimit(2)
                    }
                }
            } compactLeading: {
                Label("\(context.state.activeSessions)", systemImage: "terminal")
                    .labelStyle(.iconOnly)
            } compactTrailing: {
                Text("\(context.state.runningTransfers)")
                    .font(.caption2.weight(.semibold))
            } minimal: {
                Image(systemName: "terminal")
            }
        }
    }
}

private struct TermexTransferProgress {
    let fileName: String
    let fraction: Double
    let direction: String

    init?(state: TermexLiveActivityAttributes.ContentState) {
        guard let total = state.transferBytesTotal, total > 0,
              let transferred = state.transferBytesTransferred,
              let fileName = state.transferFileName
        else { return nil }
        self.fileName = fileName
        self.fraction = min(1, Double(transferred) / Double(total))
        self.direction = state.transferDirection ?? "down"
    }
}

private struct TermexTransferProgressView: View {
    let progress: TermexTransferProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(
                progress.fileName,
                systemImage: progress.direction == "up" ? "arrow.up.circle" : "arrow.down.circle"
            )
            .font(.caption)
            .lineLimit(1)
            ProgressView(value: progress.fraction)
        }
    }
}

private struct TermexLiveActivityLockScreenView: View {
    let state: TermexLiveActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Termex", systemImage: "terminal")
                    .font(.headline)
                Spacer()
                if let latestRenderHealth = state.latestRenderHealth {
                    Text(latestRenderHealth)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            Text(state.summary)
                .font(.subheadline)
                .lineLimit(2)

            if let progress = TermexTransferProgress(state: state) {
                TermexTransferProgressView(progress: progress)
            }

            HStack(spacing: 16) {
                TermexLiveActivityMetric(title: "Sessions", value: "\(state.activeSessions)")
                TermexLiveActivityMetric(title: "Transfers", value: "\(state.runningTransfers)")
            }
        }
        .padding(.vertical, 4)
    }
}

private struct TermexLiveActivityMetric: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title3.monospacedDigit().weight(.semibold))
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
