#if os(macOS) || os(iOS) || os(visionOS)
import Foundation
import Testing

@testable import SwiftTerm

// Termex: at most one delayed redraw is on its way, also when an echo or scrolling redraws directly in between.
@MainActor
@Suite struct TermexDisplayQueueTests {
    /// Keeps each callback until the test runs it.
    private final class Schedule {
        private(set) var requests = 0
        private var waiting: [() -> Void] = []
        var outstanding: Int { waiting.count }

        func add(_ callback: @escaping () -> Void) {
            requests += 1
            waiting.append(callback)
        }

        func runNext() {
            guard !waiting.isEmpty else { return }
            waiting.removeFirst()()
        }
    }

    /// Call it in `defer` as soon as the view exists. On iOS a display link keeps the view alive until it is closed.
    private func close(_ view: TerminalView) {
        #if os(iOS) || os(visionOS)
        view.updateUiClosed()
        #endif
    }

    private func makeView() -> (TerminalView, Schedule) {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        let schedule = Schedule()
        // The setup asks for a redraw of its own.
        view.pendingDisplay = false
        view.termexScheduleDisplay = { _, callback in schedule.add(callback) }
        return (view, schedule)
    }

    @Test func anImmediateEchoDoesNotLetASecondCallbackIn() {
        let (view, schedule) = makeView()
        defer { close(view) }
        for _ in 0..<100 {
            view.queuePendingDisplay()
            view.recordUserInput()
            view.feedFinish()
        }
        #expect(schedule.requests == 1)
        #expect(view.pendingDisplay)

        schedule.runNext()
        #expect(!view.pendingDisplay)
        view.queuePendingDisplay()
        #expect(schedule.requests == 2)
        #expect(schedule.outstanding == 1)
    }

    @Test func anEchoIsDrawnWithoutWaitingForTheCallback() {
        let (view, schedule) = makeView()
        defer { close(view) }
        view.feed(text: "output")
        #expect(schedule.outstanding == 1)
        #expect(view.terminal.getUpdateRange() != nil)

        view.recordUserInput()
        view.feed(text: "x")
        #expect(view.terminal.getUpdateRange() == nil)
        #expect(schedule.requests == 1)
    }

    @Test func outputAfterAnEchoIsDrawnByTheCallbackThatIsAlreadyOnItsWay() {
        let (view, schedule) = makeView()
        defer { close(view) }
        view.queuePendingDisplay()
        view.updateDisplay()
        view.feed(text: "later")
        #expect(schedule.requests == 1)
        #expect(view.terminal.getUpdateRange() != nil)

        schedule.runNext()
        #expect(view.terminal.getUpdateRange() == nil)
        #expect(!view.pendingDisplay)
        #expect(schedule.outstanding == 0)
    }

    @Test func scrollingKeepsTheCallbackThatIsOnItsWay() {
        let (view, schedule) = makeView()
        defer { close(view) }
        view.feed(text: String(repeating: "line\r\n", count: 200))
        #expect(schedule.requests == 1)
        view.scrollTo(row: 0)
        view.scrollTo(row: 5)
        view.queuePendingDisplay()
        #expect(schedule.requests == 1)
        #expect(schedule.outstanding == 1)
    }

    @Test func synchronizedOutputKeepsItsRowsForTheRedrawAtTheEnd() {
        let (view, schedule) = makeView()
        defer { close(view) }
        view.queuePendingDisplay()
        view.feed(text: "\u{1b}[?2026hpart")
        #expect(schedule.requests == 1)
        schedule.runNext()
        #expect(!view.pendingDisplay)
        #expect(view.terminal.getUpdateRange() != nil)

        view.feed(text: "\u{1b}[?2026l")
        #expect(schedule.requests == 2)
        schedule.runNext()
        #expect(view.terminal.getUpdateRange() == nil)
    }

    #if os(iOS) || os(visionOS)
    @Test func resumingAsksForOneRedraw() {
        let (view, schedule) = makeView()
        defer { close(view) }
        view.termexSetRenderingSuspended(true)
        #expect(schedule.requests == 0)
        view.updateDisplay()
        view.termexSetRenderingSuspended(false)
        view.queuePendingDisplay()
        #expect(schedule.requests == 1)
    }

    @Test func aCallbackThatComesAfterClosingEndsQuietly() {
        let (view, schedule) = makeView()
        view.queuePendingDisplay()
        view.updateUiClosed()
        schedule.runNext()
        #expect(!view.pendingDisplay)
        #expect(schedule.outstanding == 0)
    }
    #endif
}
#endif
