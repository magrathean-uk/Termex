import Foundation
import UIKit

@MainActor
final class TerminalScreenAwakeCoordinator {
    static let shared = TerminalScreenAwakeCoordinator()

    private var activeTokens: Set<UUID> = []

    private init() {}

    func setActive(_ isActive: Bool, for token: UUID) {
        if isActive {
            activeTokens.insert(token)
        } else {
            activeTokens.remove(token)
        }
        UIApplication.shared.isIdleTimerDisabled = !activeTokens.isEmpty
    }

    func resetForTesting() {
        activeTokens.removeAll()
        UIApplication.shared.isIdleTimerDisabled = false
    }
}
