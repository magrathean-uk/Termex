import Dispatch
import Foundation
@preconcurrency import ActivityKit
import UIKit

@MainActor
final class TermexLiveActivityController {
    static let shared = TermexLiveActivityController()

    // `Activity` is not fully Sendable in this SDK; access is confined to the
    // main actor, so the unsafe opt-out is sound and matches how ActivityKit
    // is used elsewhere.
    nonisolated(unsafe) private var activity: Activity<TermexLiveActivityAttributes>?
    private var lastSnapshot: TermexActivitySnapshot?
    private var isInBackground = false
    private var pauseTask: Task<Void, Never>?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    private init() {
        // Both are posted for the whole app, not for one window.
        let center = NotificationCenter.default
        center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applicationDidEnterBackground() }
        }
        center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applicationWillEnterForeground() }
        }
    }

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
        lastSnapshot = snapshot
        // The sessions stand still in the background; a transfer can go on for a short while.
        await show(snapshot, isPaused: isInBackground && snapshot.totalTransfers == 0)
    }

    private func show(_ snapshot: TermexActivitySnapshot, isPaused: Bool) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            await end()
            return
        }
        guard snapshot.shouldSurface else {
            await end()
            return
        }

        let state = TermexLiveActivityAttributes.ContentState(
            activeSessions: snapshot.activeSessions,
            runningTransfers: snapshot.runningTransfers,
            retryingTransfers: snapshot.retryingTransfers,
            operationID: snapshot.operationID,
            transferPhase: snapshot.transferPhase,
            transferBytesTransferred: snapshot.transferBytesTransferred,
            transferBytesTotal: snapshot.transferBytesTotal,
            transferDirection: snapshot.transferDirection,
            isPaused: isPaused ? true : nil
        )
        // A stale date lets iOS dim the activity when updates stop arriving
        // (e.g. the app was suspended mid-transfer) instead of showing
        // frozen counts as if they were live. The paused state stays true
        // until the app is opened again.
        let content = ActivityContent(state: state, staleDate: isPaused ? nil : Date(timeIntervalSinceNow: 120))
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
        guard let ended = activity else { return }
        // Let go of it first: an update that arrives while this one ends starts a new activity,
        // and that reference must stay.
        activity = nil
        await ended.end(nil, dismissalPolicy: .immediate)
    }

    /// Ends every activity while the app is being closed. The process is gone as soon as the caller returns,
    /// so this blocks, but only briefly: iOS also stops an app that takes too long.
    nonisolated static func endAllBeforeExit(timeout: TimeInterval = 1) {
        let finished = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            for activity in Activity<TermexLiveActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            finished.signal()
        }
        _ = finished.wait(timeout: .now() + timeout)
    }

    // MARK: - Background

    /// iOS suspends the app without a word, so the activity says that it is paused while there is still time:
    /// at once, or when the running transfers have ended or their background time is over.
    private func applicationDidEnterBackground() {
        isInBackground = true
        guard activity != nil else { return }
        pauseTask?.cancel()
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "TermexLiveActivity") { [weak self] in
            Task { @MainActor in
                self?.pauseTask?.cancel()
                await self?.showPaused(keepsTransfers: true)
            }
        }
        pauseTask = Task { [weak self] in
            while !TransferEngineRegistry.shared.inProgressTransfers.isEmpty {
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
            }
            await self?.showPaused(keepsTransfers: false)
        }
    }

    private func applicationWillEnterForeground() {
        isInBackground = false
        pauseTask?.cancel()
        pauseTask = nil
        endBackgroundTask()
        guard activity != nil, let lastSnapshot else { return }
        Task { await update(snapshot: lastSnapshot) }
    }

    private func showPaused(keepsTransfers: Bool) async {
        guard isInBackground, let lastSnapshot else { return }
        let visit = backgroundTask
        let snapshot = keepsTransfers
            ? lastSnapshot
            : TermexActivitySnapshot(activeSessions: lastSnapshot.activeSessions, transfers: [])
        await show(snapshot, isPaused: true)
        // The app may have come back meanwhile, and gone to the background again.
        if visit == backgroundTask { endBackgroundTask() }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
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
