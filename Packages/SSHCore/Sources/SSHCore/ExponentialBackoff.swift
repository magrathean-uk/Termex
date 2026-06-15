import Foundation

/// Pure helper that computes capped, jittered exponential-backoff delays
/// for SSH connection retry. Pinned by `ExponentialBackoffTests`.
///
/// Design intent: produce a deterministic sequence given a deterministic
/// `randomFraction` so retry-loop tests can assert exact timings. Production
/// call sites pass `Double.random(in: -1...1)` for actual jitter.
///
/// Brief defaults (loop task A8): baseDelay = 1 s, cap = 30 s,
/// multiplier = 1.6, jitterFraction = ±20%.
public struct ExponentialBackoff: Sendable {
    let baseDelay: TimeInterval
    let cap: TimeInterval
    let multiplier: Double
    let jitterFraction: Double

    /// Brief defaults: 1 s base, 30 s cap, factor 1.6, ±20% jitter.
    public static let `default` = ExponentialBackoff(
        baseDelay: 1.0,
        cap: 30.0,
        multiplier: 1.6,
        jitterFraction: 0.20
    )

    /// Returns the delay (in seconds) for `attempt` (0-indexed).
    ///   - `attempt == 0` always returns 0 (no delay before the first try).
    ///   - `attempt == 1` returns approximately `baseDelay` ± jitter.
    ///   - Exponential growth `baseDelay × multiplier^(attempt-1)` clamped
    ///     to `cap`, then ±`jitterFraction` jitter applied to the clamped
    ///     value, then clamped to non-negative.
    /// `randomFraction` is the deterministic jitter input in [-1, 1].
    public func delay(forAttempt attempt: Int, randomFraction: Double) -> TimeInterval {
        guard attempt > 0 else { return 0 }
        let raw = baseDelay * pow(multiplier, Double(attempt - 1))
        let capped = min(raw, cap)
        let clampedFraction = max(-1.0, min(1.0, randomFraction))
        let jitter = capped * jitterFraction * clampedFraction
        return max(0, capped + jitter)
    }
}
