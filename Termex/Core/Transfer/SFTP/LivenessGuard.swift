import Foundation
import UIKit

@MainActor
final class LivenessGuard {
    var activeTransferCount = 0 {
        didSet {
            // Holding the assertion past the last transfer wastes the
            // background budget the next transfer will need. Every engine
            // reports its own count here, so the count before this one may be
            // another engine's: only `hasActiveTransfers` knows about them all.
            if activeTransferCount == 0, backgroundTask != nil, !hasActiveTransfers() {
                endBackgroundTaskIfNeeded()
            }
        }
    }
    var hasActiveTransfers: () -> Bool = { false }
    var cancelAllActive: () -> Void = {}
    var pauseAllActive: () -> Void = {}
    /// The two calls to iOS. Tests replace them to count starts and ends.
    var beginBackgroundTask: @MainActor (@escaping @Sendable () -> Void) -> UIBackgroundTaskIdentifier = { onExpiry in
        UIApplication.shared.beginBackgroundTask(withName: "TermexTransfers", expirationHandler: onExpiry)
    }
    var endBackgroundTask: @MainActor (UIBackgroundTaskIdentifier) -> Void = { task in
        UIApplication.shared.endBackgroundTask(task)
    }
    private var backgroundTask: UIBackgroundTaskIdentifier?

    func handleAppDidEnterBackground() {
        guard activeTransferCount > 0 || hasActiveTransfers() else { return }
        // Multiple scenePhase observers can deliver .background twice; ending
        // the previous identifier first keeps the assertion from leaking.
        endBackgroundTaskIfNeeded()
        backgroundTask = beginBackgroundTask { [weak self] in
            Task { @MainActor [weak self] in
                self?.expireBackgroundTask()
            }
        }
    }

    func handleAppWillEnterForeground() {
        endBackgroundTaskIfNeeded()
    }

    func expireBackgroundTask() {
        pauseAllActive()
        endBackgroundTaskIfNeeded()
    }

    private func endBackgroundTaskIfNeeded() {
        if let backgroundTask {
            endBackgroundTask(backgroundTask)
            self.backgroundTask = nil
        }
    }
}
