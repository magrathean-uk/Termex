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
                .activityBackgroundTint(Color(.secondarySystemBackground))
                .activitySystemActionForegroundColor(.accentColor)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    TermexLiveActivityMetric(
                        title: context.state.activeServerName == nil ? "Sessions" : "Server",
                        value: context.state.activeServerName ?? "\(context.state.activeSessions)"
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
                        Text(termexActivitySubtitle(context.state))
                            .font(TermexLiveActivityStyle.captionFont)
                            .lineLimit(2)
                    }
                }
            } compactLeading: {
                Text(termexCompactActivityTitle(context.state))
                    .font(TermexLiveActivityStyle.captionFont.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            } compactTrailing: {
                Text("\(context.state.runningTransfers)")
                    .font(TermexLiveActivityStyle.captionFont.weight(.semibold))
            } minimal: {
                Image(systemName: "terminal")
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
                systemImage: progress.direction == "up" ? "arrow.up" : "arrow.down"
            )
            .font(TermexLiveActivityStyle.captionFont)
            .lineLimit(1)
            ProgressView(value: progress.fraction)
        }
        .padding(10)
        .background(.primary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: TermexLiveActivityStyle.radius, style: .continuous))
    }
}

private struct TermexLiveActivityLockScreenView: View {
    let state: TermexLiveActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "terminal")
                    .font(TermexLiveActivityStyle.captionFont.weight(.semibold))
                    .frame(width: 24, height: 24)
                    .background(.primary.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: TermexLiveActivityStyle.radius, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(termexActivityTitle(state))
                        .font(TermexLiveActivityStyle.bodyFont.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)

                    Text(termexActivitySubtitle(state))
                        .font(TermexLiveActivityStyle.captionFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if let latestRenderHealth = state.latestRenderHealth {
                    Text(latestRenderHealth)
                        .font(TermexLiveActivityStyle.captionFont.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(.primary.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: TermexLiveActivityStyle.radius, style: .continuous))
                }
            }

            if let progress = TermexTransferProgress(state: state) {
                TermexTransferProgressView(progress: progress)
            }

            HStack(spacing: 8) {
                TermexLiveActivityMetric(title: "Sessions", value: "\(state.activeSessions)", boxed: true)
                TermexLiveActivityMetric(title: "Transfers", value: "\(state.runningTransfers)", boxed: true)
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

private func termexActivityTitle(_ state: TermexLiveActivityAttributes.ContentState) -> String {
    state.activeServerName ?? "Termex"
}

private func termexActivitySubtitle(_ state: TermexLiveActivityAttributes.ContentState) -> String {
    let sessions = "\(state.activeSessions) \(state.activeSessions == 1 ? "session" : "sessions")"
    let transfers = "\(state.runningTransfers) \(state.runningTransfers == 1 ? "transfer" : "transfers")"
    return "\(sessions), \(transfers)"
}

private func termexCompactActivityTitle(_ state: TermexLiveActivityAttributes.ContentState) -> String {
    if let activeServerName = state.activeServerName, !activeServerName.isEmpty {
        return activeServerName
    }
    return "Termex"
}
