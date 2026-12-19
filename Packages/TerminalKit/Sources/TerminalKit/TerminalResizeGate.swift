import Foundation

/// Decides when a change of terminal grid reaches the remote.
///
/// Unchanged cell counts never produce a request. While the user is zooming
/// (`throttled`), intermediate grids are sent at most once per `interval`; the
/// latest one is held and delivered by `flush`, so the remote ends on the same
/// grid the screen shows.
struct TerminalResizeGate {
    struct Grid: Equatable {
        var columns: Int
        var rows: Int
    }

    let interval: TimeInterval
    private(set) var lastSent: Grid?
    private(set) var pending: Grid?
    private var lastSentAt: TimeInterval = -.infinity

    init(interval: TimeInterval = 0.15) {
        self.interval = interval
    }

    /// Returns the grid to send now, or nil when nothing should go out yet.
    mutating func submit(_ grid: Grid, now: TimeInterval, throttled: Bool) -> Grid? {
        if grid == lastSent {
            pending = nil
            return nil
        }
        if throttled, now - lastSentAt < interval {
            pending = grid
            return nil
        }
        return send(grid, now: now)
    }

    /// Delivers the held grid, if it still differs from what the remote has.
    mutating func flush(now: TimeInterval) -> Grid? {
        guard let grid = pending else { return nil }
        pending = nil
        guard grid != lastSent else { return nil }
        return send(grid, now: now)
    }

    /// Seconds until a held grid may be sent, or nil when none is held.
    func delayUntilFlush(now: TimeInterval) -> TimeInterval? {
        guard pending != nil else { return nil }
        return max(0, interval - (now - lastSentAt))
    }

    /// Forget what the remote has, e.g. after a reconnect, so the next grid is sent.
    mutating func reset() {
        lastSent = nil
        pending = nil
        lastSentAt = -.infinity
    }

    private mutating func send(_ grid: Grid, now: TimeInterval) -> Grid {
        lastSent = grid
        lastSentAt = now
        return grid
    }
}

/// Pinch-to-zoom arithmetic, kept apart from the gesture so it can be tested.
public enum TerminalZoom {
    public static let range: ClosedRange<Double> = 6...32
    public static let step: Double = 0.5

    /// The size to apply for a pinch of `scale` from `base`, or nil when it is
    /// less than a step from `current` (so the grid is not rebuilt for nothing).
    public static func proposedSize(base: Double, scale: Double, current: Double) -> Double? {
        guard scale.isFinite, scale > 0 else { return nil }
        let proposed = min(max(base * scale, range.lowerBound), range.upperBound)
        guard abs(proposed - current) >= step else { return nil }
        return proposed
    }
}
