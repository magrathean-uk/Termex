@testable import SSHCore
import XCTest

/// Locks in the deliberate orphan-Task semantics of `sftpBestEffort`.
///
/// `sftpBestEffort` is the inverse of A1's orphan-write hazard:
///   - A1 cancelled an inflight write because the server was about to do
///     work the user no longer wanted.
///   - A2d / `sftpBestEffort` is *cleanup* work that MUST reach the server
///     even when the user has cancelled, otherwise the cancelled transfer
///     leaks its remote tmp file and orphans an open SFTP handle.
///
/// `SFTPClientTests.testCancelledUploadClosesHandleAndRemovesRemoteTemp`
/// implicitly relies on this; if a future "simplification" replaces the
/// `Task { ... }` wrapper with a direct `try? await operation()`, that
/// existing test starts hanging because the cleanup packets never go out.
/// This file pins the contract directly, along with the bound on how long
/// the caller waits for a cleanup reply that never comes.
final class SFTPBestEffortTests: XCTestCase {
    func testBestEffortStopsWaitingAfterTimeout() async throws {
        let started = Date()
        await sftpBestEffort(timeoutNanoseconds: 100_000_000) {
            // A cleanup reply that never arrives, ignoring cancellation.
            try? await Task.sleep(nanoseconds: 10_000_000_000)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testBestEffortRunsCleanupDespiteParentCancellation() async throws {
        let outcome = BestEffortOutcomeBox()

        let parent = Task {
            await sftpBestEffort {
                await outcome.markStarted()
                // Cleanup work that takes a moment but is not itself
                // cancellable from the outside. Mirrors the shape of a
                // server round-trip (CLOSE handle, REMOVE tmp file).
                try await Task.sleep(nanoseconds: 100_000_000)
                await outcome.markCompleted()
            }
            await outcome.markBestEffortReturned()
        }

        await outcome.waitUntilOperationStarted()

        // Cancel the parent mid-cleanup. The Task wrapper inside
        // `sftpBestEffort` MUST shield the operation from this cancellation
        // so the cleanup completes.
        parent.cancel()

        // Give the inner Task more than 100 ms to run to completion.
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if await outcome.phase == .completed { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        let finalPhase = await outcome.phase
        XCTAssertEqual(
            finalPhase,
            .completed,
            "sftpBestEffort must NOT propagate parent cancellation into the operation — cleanup work has to reach the server even when the user cancels the surrounding transfer."
        )
    }
}

private actor BestEffortOutcomeBox {
    enum Phase {
        case pending
        case started
        case cancelled
        case completed
    }

    private(set) var phase: Phase = .pending
    private(set) var bestEffortReturned = false
    private var startContinuation: CheckedContinuation<Void, Never>?

    func markStarted() {
        phase = .started
        startContinuation?.resume()
        startContinuation = nil
    }

    func markCancelled() {
        phase = .cancelled
    }

    func markCompleted() {
        if phase != .cancelled { phase = .completed }
    }

    func markBestEffortReturned() {
        bestEffortReturned = true
    }

    func waitUntilOperationStarted() async {
        if phase != .pending { return }
        await withCheckedContinuation { continuation in
            startContinuation = continuation
        }
    }
}
