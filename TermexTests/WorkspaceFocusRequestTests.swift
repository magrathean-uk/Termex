import Foundation
import XCTest
@testable import Termex

@MainActor
final class WorkspaceFocusRequestTests: XCTestCase {
    private typealias Request = WorkspaceFocusRequest

    private let a = UUID()
    private let b = UUID()

    /// Replaces the delay. It ends when the test says so and, like a wake that is already on its way, takes no
    /// notice of a cancellation.
    private actor Delay {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var arrived = 0

        func wait() async {
            arrived += 1
            await withCheckedContinuation { waiting.append($0) }
        }

        func waitForRequests(_ count: Int) async {
            while arrived < count { await Task.yield() }
        }

        func end() {
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    /// The window as the view sees it: which pane has the keyboard, and the outcomes in order.
    @MainActor
    private final class Window {
        var focused: UUID?
        var canReachTarget = true
        var isBlocked = false
        var outcomes: [(target: UUID, outcome: Request.Outcome)] = []

        func ask(_ request: Request, for target: UUID, from holder: UUID?) {
            request.schedule(target, after: .milliseconds(200), from: holder) {
                Request.Conditions(
                    canReachTarget: self.canReachTarget,
                    isBlocked: self.isBlocked,
                    focused: self.focused
                )
            } perform: { outcome in
                self.outcomes.append((target, outcome))
                if outcome == .focusTarget { self.focused = target }
                if outcome == .lowerKeyboard { self.focused = nil }
            }
        }
    }

    private func makeRequest(_ delay: Delay) -> Request {
        Request { _ in await delay.wait() }
    }

    /// Ends every delay and gives the woken tasks time to do what they would do.
    private func wake(_ delay: Delay, requests: Int) async throws {
        await delay.waitForRequests(requests)
        await delay.end()
        try await Task.sleep(for: .milliseconds(50))
    }

    func testChosenPaneGetsTheKeyboardWhenTheRequestIsDue() async throws {
        let delay = Delay(), window = Window(), request = makeRequest(delay)
        window.focused = a
        window.ask(request, for: b, from: a)
        XCTAssertEqual(request.target, b)
        XCTAssertEqual(request.holder, a)
        XCTAssertEqual(window.focused, a)

        try await wake(delay, requests: 1)

        XCTAssertEqual(window.focused, b)
        XCTAssertNil(request.target)
        XCTAssertNil(request.holder)
    }

    func testChoosingTheFirstPaneAgainLeavesTheKeyboardThere() async throws {
        let delay = Delay(), window = Window(), request = makeRequest(delay)
        window.focused = a
        window.ask(request, for: b, from: a)
        await delay.waitForRequests(1)

        // The first pane still has the keyboard, so choosing it only takes the request back.
        request.cancel()
        XCTAssertNil(request.target)
        try await wake(delay, requests: 1)

        XCTAssertEqual(window.focused, a)
        XCTAssertTrue(window.outcomes.isEmpty)
    }

    func testOnlyTheNewestOfTwoRequestsActs() async throws {
        let delay = Delay(), window = Window(), request = makeRequest(delay)
        let c = UUID()
        window.focused = a
        window.ask(request, for: b, from: a)
        await delay.waitForRequests(1)
        window.ask(request, for: c, from: a)
        XCTAssertEqual(request.target, c)

        try await wake(delay, requests: 2)

        XCTAssertEqual(window.outcomes.map(\.target), [c])
        XCTAssertEqual(window.focused, c)
    }

    func testRestoredPaneDoesNotTakeTheKeyboardFromATappedOne() async throws {
        let delay = Delay(), window = Window(), request = makeRequest(delay)
        window.ask(request, for: a, from: nil)
        window.focused = b

        try await wake(delay, requests: 1)

        XCTAssertEqual(window.focused, b)
        XCTAssertEqual(window.outcomes.map(\.outcome), [.nothing])
    }

    func testNothingHappensAfterTheWorkspaceIsLeft() async throws {
        let delay = Delay(), window = Window(), request = makeRequest(delay)
        window.ask(request, for: a, from: nil)
        await delay.waitForRequests(1)
        request.cancel()

        try await wake(delay, requests: 1)

        XCTAssertNil(window.focused)
        XCTAssertTrue(window.outcomes.isEmpty)
    }

    func testCancellationEndsTheRealDelayWithoutActing() async throws {
        let window = Window(), request = Request()
        window.focused = a
        window.ask(request, for: b, from: a)
        await Task.yield()
        request.cancel()

        try await Task.sleep(for: .milliseconds(400))

        XCTAssertEqual(window.focused, a)
        XCTAssertTrue(window.outcomes.isEmpty)
    }

    func testPaneThatMovedToAnotherWindowGetsNoKeyboard() async throws {
        let delay = Delay(), window = Window(), request = makeRequest(delay)
        window.focused = a
        window.ask(request, for: b, from: a)
        window.canReachTarget = false

        try await wake(delay, requests: 1)

        XCTAssertEqual(window.focused, a)
        XCTAssertEqual(window.outcomes.map(\.outcome), [.nothing])
    }

    func testPromptKeepsTheKeyboardAwayButTheChosenPaneComesToTheFront() async throws {
        let delay = Delay(), window = Window(), request = makeRequest(delay)
        window.focused = a
        window.ask(request, for: b, from: a)
        window.isBlocked = true

        try await wake(delay, requests: 1)

        XCTAssertEqual(window.outcomes.map(\.outcome), [.lowerKeyboard])
        XCTAssertNil(window.focused)
        let front = WorkspaceFocusTarget.front(
            keyboardFocused: window.focused, lastFocused: b, members: [a, b], available: [a, b]
        )
        let tray = WorkspaceFocusTarget.resolve(keyboardFocused: window.focused, lastFocused: b, members: [a, b])
        XCTAssertEqual(front, b)
        XCTAssertEqual(tray, b)
    }

    func testOutcomeForEveryStateOfTheKeyboard() {
        func outcome(from holder: UUID?, focused: UUID?, reach: Bool = true, blocked: Bool = false) -> Request.Outcome {
            Request.outcome(
                holder: holder,
                conditions: .init(canReachTarget: reach, isBlocked: blocked, focused: focused)
            )
        }
        XCTAssertEqual(outcome(from: a, focused: a), .focusTarget)
        // Menus can take the keyboard down for a moment, so a keyboard that is down is no new choice.
        XCTAssertEqual(outcome(from: a, focused: nil), .focusTarget)
        XCTAssertEqual(outcome(from: a, focused: b), .nothing)
        XCTAssertEqual(outcome(from: nil, focused: nil), .focusTarget)
        XCTAssertEqual(outcome(from: nil, focused: nil, blocked: true), .nothing)
        XCTAssertEqual(outcome(from: a, focused: b, blocked: true), .nothing)
        XCTAssertEqual(outcome(from: a, focused: a, reach: false, blocked: true), .nothing)
    }
}
