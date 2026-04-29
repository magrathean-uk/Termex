import Foundation
#if canImport(AppKit)
import AppKit
#endif

@MainActor
final class LivenessGuard {
    var activeTransferCount = 0
    var hasActiveTransfers: () -> Bool = { false }
    var cancelAllActive: () -> Void = {}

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
        cancelAllActive()
    }
}
