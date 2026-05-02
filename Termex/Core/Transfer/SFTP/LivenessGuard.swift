import Foundation
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class LivenessGuard {
    var activeTransferCount = 0
    var hasActiveTransfers: () -> Bool = { false }
    var cancelAllActive: () -> Void = {}
    var pauseAllActive: () -> Void = {}
    #if canImport(UIKit)
    private var backgroundTask: UIBackgroundTaskIdentifier?
    #endif

    func shouldConfirmQuit() -> Bool {
        activeTransferCount > 0 || hasActiveTransfers()
    }

    func confirmAndTerminate() -> Bool {
        guard shouldConfirmQuit() else { return true }
        #if canImport(AppKit)
        let alert = NSAlert()
        alert.messageText = "A transfer is in progress."
        alert.informativeText = "Quitting will cancel the transfer. Continue?"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        if alert.runModal() == .alertSecondButtonReturn {
            cancelAllActive()
            return true
        }
        return false
        #else
        cancelAllActive()
        return true
        #endif
    }

    func handleAppDidEnterBackground() {
        #if canImport(UIKit)
        guard activeTransferCount > 0 || hasActiveTransfers() else { return }
        let application = UIApplication.shared
        backgroundTask = application.beginBackgroundTask(withName: "TermexTransfers") { [weak self] in
            Task { @MainActor in
                self?.expireBackgroundTask()
            }
        }
        #else
        pauseAllActive()
        #endif
    }

    func expireBackgroundTask() {
        pauseAllActive()
        #if canImport(UIKit)
        if let backgroundTask {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            self.backgroundTask = nil
        }
        #endif
    }
}
