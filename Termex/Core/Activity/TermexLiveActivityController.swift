import Foundation
@preconcurrency import ActivityKit

@MainActor
final class TermexLiveActivityController {
    static let shared = TermexLiveActivityController()

    // `Activity` is not fully Sendable in this SDK; access is confined to the
    // main actor, so the unsafe opt-out is sound and matches how ActivityKit
    // is used elsewhere.
    nonisolated(unsafe) private var activity: Activity<TermexLiveActivityAttributes>?

    private init() {}

    /// Adopts or ends activities left over from a previous process (force
    /// quit, crash) so stale chrome doesn't linger on the lock screen for
    /// hours. Call once at app boot.
    func adoptOrEndOrphans() async {
        let existing = Activity<TermexLiveActivityAttributes>.activities
        guard activity == nil, let first = existing.first else { return }
        activity = first
        observeDismissal(of: first)
        for orphan in existing.dropFirst() {
            await orphan.end(nil, dismissalPolicy: .immediate)
        }
    }

    func update(snapshot: TermexActivitySnapshot) async {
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
            latestRenderHealth: snapshot.latestRenderHealth,
            activeServerName: snapshot.activeServerName,
            transferFileName: snapshot.transferFileName,
            transferBytesTransferred: snapshot.transferBytesTransferred,
            transferBytesTotal: snapshot.transferBytesTotal,
            transferDirection: snapshot.transferDirection
        )
        // A stale date lets iOS dim the activity when updates stop arriving
        // (e.g. the app was suspended mid-transfer) instead of showing
        // frozen counts as if they were live.
        let content = ActivityContent(state: state, staleDate: Date(timeIntervalSinceNow: 120))
        if let activity {
            await activity.update(content)
            return
        }
        do {
            let requested = try Activity.request(
                attributes: TermexLiveActivityAttributes(title: "Termex"),
                content: content
            )
            activity = requested
            observeDismissal(of: requested)
        } catch {
            activity = nil
        }
    }

    func end() async {
        guard let activity else { return }
        await activity.end(nil, dismissalPolicy: .immediate)
        self.activity = nil
    }

    /// A user-dismissed activity leaves a dangling reference that `update`
    /// would keep writing to; drop it so the next update re-requests.
    private func observeDismissal(of activity: Activity<TermexLiveActivityAttributes>) {
        Task { [weak self] in
            for await state in activity.activityStateUpdates {
                if state == .dismissed || state == .ended {
                    if self?.activity?.id == activity.id {
                        self?.activity = nil
                    }
                }
            }
        }
    }
}
