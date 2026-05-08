import SwiftUI
import WidgetKit

#if canImport(ActivityKit)
    import ActivityKit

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
                        Text(context.state.summary)
                            .font(.caption)
                            .lineLimit(2)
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
#else
    @main
    struct TermexWidgetsBundle: WidgetBundle {
        var body: some Widget {
            EmptyWidget()
        }
    }

    struct EmptyWidget: Widget {
        var body: some WidgetConfiguration {
            StaticConfiguration(kind: "Termex", provider: EmptyProvider()) { _ in
                Text("Termex")
            }
            .configurationDisplayName("Termex")
            .description("Termex activity status.")
        }
    }

    struct EmptyProvider: TimelineProvider {
        func placeholder(in context: Context) -> EmptyEntry { EmptyEntry() }
        func getSnapshot(in context: Context, completion: @escaping (EmptyEntry) -> Void) { completion(EmptyEntry()) }
        func getTimeline(in context: Context, completion: @escaping (Timeline<EmptyEntry>) -> Void) {
            completion(Timeline(entries: [EmptyEntry()], policy: .never))
        }
    }

    struct EmptyEntry: TimelineEntry {
        var date = Date()
    }
#endif
