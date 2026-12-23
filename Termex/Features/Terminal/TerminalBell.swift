import AudioToolbox
import Foundation
import UIKit

/// Lets the first bell of a burst through, however long the burst lasts.
struct TerminalBellLimiter {
    /// Silence after which a bell counts as a new one.
    static let quietInterval: TimeInterval = 0.2

    private var lastBell: TimeInterval?

    /// `time` is the system uptime.
    mutating func accepts(bellAt time: TimeInterval) -> Bool {
        defer { lastBell = time }
        guard let lastBell else { return true }
        return time - lastBell >= Self.quietInterval
    }
}

/// The bell of every terminal. A program can print any number of bell characters, for example from a
/// binary file, and each one arrives here while its output is being drawn.
@MainActor
final class TerminalBell {
    static let shared = TerminalBell()

    private var limiter = TerminalBellLimiter()
    private let haptic = UINotificationFeedbackGenerator()

    func ring(_ mode: BellMode) {
        guard mode != .off, limiter.accepts(bellAt: ProcessInfo.processInfo.systemUptime) else { return }
        if mode != .sound {
            haptic.notificationOccurred(.warning)
        }
        if mode != .haptic {
            AudioServicesPlaySystemSound(1013)
        }
    }
}
