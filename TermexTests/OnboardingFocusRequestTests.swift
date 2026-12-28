import XCTest
@testable import Termex

@MainActor
final class OnboardingFocusRequestTests: XCTestCase {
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

    private let delay = Delay()
    private var focused: [String] = []

    private func makeRequest() -> OnboardingFocusRequest {
        OnboardingFocusRequest { [delay] _ in await delay.wait() }
    }

    private func wake(requests: Int) async throws {
        await delay.waitForRequests(requests)
        await delay.end()
        try await Task.sleep(for: .milliseconds(50))
    }

    func testTheFieldGetsTheCursorWhenTheDelayIsOver() async throws {
        let request = makeRequest()
        request.schedule(after: .milliseconds(160), isWanted: { true }, perform: { self.focused.append("name") })
        await delay.waitForRequests(1)
        XCTAssertEqual(focused, [])

        try await wake(requests: 1)
        XCTAssertEqual(focused, ["name"])
    }

    /// Back, or the end of onboarding, before the delay is over.
    func testNothingHappensAfterACancellation() async throws {
        let request = makeRequest()
        request.schedule(after: .milliseconds(160), isWanted: { true }, perform: { self.focused.append("name") })
        await delay.waitForRequests(1)
        request.cancel()

        try await wake(requests: 1)
        XCTAssertEqual(focused, [])
    }

    /// The user has tapped another field meanwhile.
    func testTheCursorStaysWhenTheRequestIsNoLongerWanted() async throws {
        let request = makeRequest()
        var tapped: String?
        request.schedule(
            after: .milliseconds(160), isWanted: { tapped == nil }, perform: { self.focused.append("name") }
        )
        tapped = "host"

        try await wake(requests: 1)
        XCTAssertEqual(focused, [])
    }

    func testOnlyTheNewestRequestCounts() async throws {
        let request = makeRequest()
        request.schedule(after: .milliseconds(160), isWanted: { true }, perform: { self.focused.append("old") })
        await delay.waitForRequests(1)
        request.schedule(after: .milliseconds(160), isWanted: { true }, perform: { self.focused.append("new") })

        try await wake(requests: 2)
        XCTAssertEqual(focused, ["new"])
    }
}
