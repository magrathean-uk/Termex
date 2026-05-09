@testable import SSHCore
import XCTest

/// Pins the math of `ExponentialBackoff` for deterministic, well-bounded
/// retry delays. The helper itself is pure (no IO); SSH retry call sites
/// will integrate it under A8a once the schedule is locked in here.
final class ExponentialBackoffTests: XCTestCase {
    func testZerothAttemptHasNoDelay() {
        let backoff = ExponentialBackoff.default
        XCTAssertEqual(backoff.delay(forAttempt: 0, randomFraction: 0), 0)
        // Even with adversarial jitter, attempt 0 stays at 0.
        XCTAssertEqual(backoff.delay(forAttempt: 0, randomFraction: 1), 0)
        XCTAssertEqual(backoff.delay(forAttempt: 0, randomFraction: -1), 0)
    }

    func testFirstAttemptUsesBaseDelay() {
        let backoff = ExponentialBackoff.default
        XCTAssertEqual(backoff.delay(forAttempt: 1, randomFraction: 0), 1.0, accuracy: 1e-9)
    }

    func testGeometricGrowthBeforeCap() {
        let backoff = ExponentialBackoff.default
        // multiplier 1.6, base 1.0
        XCTAssertEqual(backoff.delay(forAttempt: 1, randomFraction: 0), 1.0, accuracy: 1e-9)
        XCTAssertEqual(backoff.delay(forAttempt: 2, randomFraction: 0), 1.6, accuracy: 1e-9)
        XCTAssertEqual(backoff.delay(forAttempt: 3, randomFraction: 0), 2.56, accuracy: 1e-9)
        XCTAssertEqual(backoff.delay(forAttempt: 4, randomFraction: 0), 4.096, accuracy: 1e-9)
    }

    func testCapClampsLargeAttempts() {
        let backoff = ExponentialBackoff.default
        // 1.6^10 ≈ 109.95, but cap is 30.
        for attempt in 9...20 {
            let delay = backoff.delay(forAttempt: attempt, randomFraction: 0)
            XCTAssertEqual(delay, 30.0, accuracy: 1e-9, "attempt \(attempt) must clamp to cap")
        }
    }

    func testJitterAddsPlusOrMinusFractionOfCappedDelay() {
        let backoff = ExponentialBackoff.default
        // attempt 1 base = 1.0; ±20% jitter
        XCTAssertEqual(backoff.delay(forAttempt: 1, randomFraction: 1.0), 1.2, accuracy: 1e-9)
        XCTAssertEqual(backoff.delay(forAttempt: 1, randomFraction: -1.0), 0.8, accuracy: 1e-9)
        XCTAssertEqual(backoff.delay(forAttempt: 1, randomFraction: 0.5), 1.1, accuracy: 1e-9)

        // attempt 2 base = 1.6; ±0.32
        XCTAssertEqual(backoff.delay(forAttempt: 2, randomFraction: 1.0), 1.92, accuracy: 1e-9)
        XCTAssertEqual(backoff.delay(forAttempt: 2, randomFraction: -1.0), 1.28, accuracy: 1e-9)
    }

    func testJitterAppliesAfterCap() {
        let backoff = ExponentialBackoff.default
        // attempt 20 capped at 30; ±20% gives [24, 36]
        XCTAssertEqual(backoff.delay(forAttempt: 20, randomFraction: 1.0), 36.0, accuracy: 1e-9)
        XCTAssertEqual(backoff.delay(forAttempt: 20, randomFraction: -1.0), 24.0, accuracy: 1e-9)
    }

    func testDelayIsNeverNegative() {
        // Construct a degenerate config where jitter could in principle pull
        // the delay below zero (jitterFraction > 1). Helper must clamp at 0.
        let degenerate = ExponentialBackoff(baseDelay: 1.0, cap: 30.0, multiplier: 1.6, jitterFraction: 2.0)
        XCTAssertGreaterThanOrEqual(degenerate.delay(forAttempt: 1, randomFraction: -1.0), 0)
    }

    func testDeterministicScheduleForFixedRandomSequence() {
        let backoff = ExponentialBackoff.default
        // Reproducible reference vector for the brief's defaults
        // (base=1.0, cap=30, multiplier=1.6, jitter=±20%) at randomFraction=0:
        let expected: [TimeInterval] = [
            0.0,            // attempt 0
            1.0,            // attempt 1
            1.6,            // attempt 2
            2.56,
            4.096,
            6.5536,
            10.48576,
            16.777216,
            26.8435456,
            30.0,           // attempt 9 — cap kicks in (1.6^8 ≈ 42.95 > 30)
            30.0,           // attempt 10
        ]
        for (attempt, expectedDelay) in expected.enumerated() {
            let actual = backoff.delay(forAttempt: attempt, randomFraction: 0)
            XCTAssertEqual(actual, expectedDelay, accuracy: 1e-9, "attempt \(attempt)")
        }
    }

    func testSSHClientSleepsWithConfiguredReconnectBackoff() async throws {
        let recorder = ReconnectSleepRecorder()
        let client = SSHClient(
            reconnectBackoff: ExponentialBackoff(
                baseDelay: 2.0,
                cap: 30.0,
                multiplier: 1.6,
                jitterFraction: 0.25
            ),
            reconnectSleep: { delay in
                await recorder.record(delay)
            },
            reconnectRandomFraction: { 0.5 }
        )
        addTeardownBlock {
            try? await client.shutdown()
        }

        try await client.sleepBeforeReconnectRetry(attempt: 1)
        let delays = await recorder.delays
        XCTAssertEqual(delays, [2.25])
    }
}

private actor ReconnectSleepRecorder {
    private(set) var delays: [TimeInterval] = []

    func record(_ delay: TimeInterval) {
        delays.append(delay)
    }
}
