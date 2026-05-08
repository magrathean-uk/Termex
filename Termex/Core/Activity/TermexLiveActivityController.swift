import Foundation

#if canImport(ActivityKit)
    @preconcurrency import ActivityKit
#endif

@MainActor
final class TermexLiveActivityController {
    static let shared = TermexLiveActivityController()

    #if canImport(ActivityKit)
        nonisolated(unsafe) private var activity: Activity<TermexLiveActivityAttributes>?
    #endif

    private init() {}

    func update(snapshot: TermexActivitySnapshot) async {
        #if canImport(ActivityKit)
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                await end()
                return
            }
            guard snapshot.shouldSurface else {
                await end()
                return
            }

            let state = TermexLiveActivityAttributes.ContentState(
                summary: snapshot.summary,
                activeSessions: snapshot.activeSessions,
                runningTransfers: snapshot.runningTransfers,
                latestRenderHealth: snapshot.latestRenderHealth
            )
            if let activity {
                await activity.update(ActivityContent(state: state, staleDate: nil))
                return
            }
            do {
                activity = try Activity.request(
                    attributes: TermexLiveActivityAttributes(title: "Termex"),
                    content: ActivityContent(state: state, staleDate: nil)
                )
            } catch {
                activity = nil
            }
        #else
            _ = snapshot
        #endif
    }

    func end() async {
        #if canImport(ActivityKit)
            guard let activity else { return }
            await activity.end(nil, dismissalPolicy: .immediate)
            self.activity = nil
        #endif
    }
}
