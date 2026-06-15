import Foundation
import UIKit

@MainActor
final class LivenessGuard {
    var activeTransferCount = 0 {
        didSet {
            // Holding the assertion past the last transfer wastes the
            // background budget the next transfer will need.
            if activeTransferCount == 0, oldValue > 0, !hasActiveTransfers() {
                endBackgroundTaskIfNeeded()
            }
        }
    }
    var hasActiveTransfers: () -> Bool = { false }
    var cancelAllActive: () -> Void = {}
    var pauseAllActive: () -> Void = {}
    private var backgroundTask: UIBackgroundTaskIdentifier?

    func shouldConfirmQuit() -> Bool {
        activeTransferCount > 0 || hasActiveTransfers()
    }

    func confirmAndTerminate() -> Bool {
        guard shouldConfirmQuit() else { return true }
        cancelAllActive()
        return true
    }

    func handleAppDidEnterBackground() {
        guard activeTransferCount > 0 || hasActiveTransfers() else { return }
        // Multiple scenePhase observers can deliver .background twice; ending
        // the previous identifier first keeps the assertion from leaking.
        endBackgroundTaskIfNeeded()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "TermexTransfers") { [weak self] in
            Task { @MainActor in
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
            UIApplication.shared.endBackgroundTask(backgroundTask)
            self.backgroundTask = nil
        }
    }
}
