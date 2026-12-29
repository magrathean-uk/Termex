import XCTest
@testable import Termex

/// Something that callers wait on until it is answered.
@MainActor
protocol PromptCallerCounting {
    /// How many callers have registered and have no answer yet.
    var waitingCallerCount: Int { get }
}

extension KnownHostsPromptCoordinator: PromptCallerCounting {
    /// Counts every caller, so callers that share one prompt are counted one by one.
    var waitingCallerCount: Int { requests.reduce(0) { $0 + $1.waiterCount } }
}

extension PromptCallerCounting {
    /// Returns when exactly `count` callers are waiting. Throws at the deadline, which fails the test.
    func waitForCallers(_ count: Int, timeout: Duration = .seconds(5)) async throws {
        try await waitWithDeadline(
            "\(count) callers to wait for an answer, but \(waitingCallerCount) did",
            timeout: timeout
        ) { waitingCallerCount == count }
    }
}

struct WaitTimeout: Error, CustomStringConvertible {
    let description: String
}

/// Checks `condition` until it holds. Throws at the deadline, so that the test stops there with a
/// message instead of going on in a state that it did not expect. `expected` is read at the deadline.
@MainActor
func waitWithDeadline(
    _ expected: @autoclosure () -> String,
    timeout: Duration = .seconds(5),
    _ condition: () -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else {
            throw WaitTimeout(description: "Timed out after \(timeout) waiting for \(expected())")
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// One caller that asks for a decision in its own task. Cancel it in a `defer`, so that no exit
/// from the test leaves it waiting.
@MainActor
final class PromptCaller {
    private var answer: Bool?
    private var task: Task<Void, Never>?

    init(_ ask: @escaping @MainActor () async -> Bool) {
        task = Task { self.answer = await ask() }
    }

    func cancel() {
        task?.cancel()
    }

    /// The answer that this caller got. Throws when none arrives before the deadline.
    func value(timeout: Duration = .seconds(5)) async throws -> Bool {
        try await waitWithDeadline("a caller to get its answer", timeout: timeout) { answer != nil }
        return try XCTUnwrap(answer)
    }
}
