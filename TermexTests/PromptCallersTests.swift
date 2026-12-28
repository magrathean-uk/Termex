import XCTest
@testable import Termex

/// Checks the waits that the prompt tests rely on, against a coordinator that does nothing by itself.
@MainActor
final class PromptCallersTests: XCTestCase {
    func testWaitIncludesACallerThatRegistersLate() async throws {
        let coordinator = FakePromptCoordinator()
        let first = PromptCaller { await coordinator.requestDecision() }
        defer { first.cancel() }
        try await coordinator.waitForCallers(1)

        let late = PromptCaller {
            try? await Task.sleep(for: .milliseconds(100))
            return await coordinator.requestDecision()
        }
        defer { late.cancel() }
        try await coordinator.waitForCallers(2)

        coordinator.respond(approved: true)
        let answers = [try await first.value(), try await late.value()]
        XCTAssertEqual(answers, [true, true])
    }

    func testMissingCallerFailsAtTheDeadlineAndCanBeCancelled() async throws {
        let coordinator = FakePromptCoordinator()
        let first = PromptCaller { await coordinator.requestDecision() }
        defer { first.cancel() }
        let absent = PromptCaller {
            try? await Task.sleep(for: .seconds(3600))
            return false
        }
        defer { absent.cancel() }
        try await coordinator.waitForCallers(1)

        do {
            try await coordinator.waitForCallers(2, timeout: .milliseconds(50))
            XCTFail("The second caller never registers")
        } catch let error as WaitTimeout {
            XCTAssertTrue(error.description.contains("2 callers to wait for an answer, but 1 did"), error.description)
        }

        first.cancel()
        absent.cancel()
        let answers = [try await first.value(), try await absent.value()]
        XCTAssertEqual(answers, [false, false])
        XCTAssertEqual(coordinator.waitingCallerCount, 0)
    }

    func testCallerWithoutAnAnswerFailsAtTheDeadline() async throws {
        let coordinator = FakePromptCoordinator()
        let caller = PromptCaller { await coordinator.requestDecision() }
        defer { caller.cancel() }
        try await coordinator.waitForCallers(1)

        do {
            _ = try await caller.value(timeout: .milliseconds(50))
            XCTFail("Nobody has answered")
        } catch let error as WaitTimeout {
            XCTAssertTrue(error.description.contains("a caller to get its answer"), error.description)
        }
    }
}

@MainActor
private final class FakePromptCoordinator: PromptCallerCounting {
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]

    var waitingCallerCount: Int { waiters.count }

    func requestDecision() async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in self.waiters.removeValue(forKey: id)?.resume(returning: false) }
        }
    }

    func respond(approved: Bool) {
        let answered = waiters.values
        waiters.removeAll()
        for waiter in answered { waiter.resume(returning: approved) }
    }
}
