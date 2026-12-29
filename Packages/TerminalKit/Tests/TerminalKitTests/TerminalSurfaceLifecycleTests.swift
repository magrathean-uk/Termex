import XCTest
@testable import TerminalKit

@MainActor
private final class FakeRenderLoop: TerminalRenderLoop {
    private(set) var suspended = false
    private(set) var suspendEvents = 0
    private(set) var resumeEvents = 0
    private(set) var finalizeEvents = 0

    func setRenderingSuspended(_ suspended: Bool) {
        guard self.suspended != suspended else { return }
        self.suspended = suspended
        if suspended { suspendEvents += 1 } else { resumeEvents += 1 }
    }

    func finalizeRendering() {
        finalizeEvents += 1
        suspended = true
    }
}

@MainActor
final class TerminalSurfaceLifecycleTests: XCTestCase {
    func testResolvePrefersBackgroundedOverHidden() {
        XCTAssertEqual(TerminalSurfaceState.resolve(isPresented: true, isAppActive: true), .visible)
        XCTAssertEqual(TerminalSurfaceState.resolve(isPresented: false, isAppActive: true), .temporarilyHidden)
        XCTAssertEqual(TerminalSurfaceState.resolve(isPresented: true, isAppActive: false), .backgrounded)
        XCTAssertEqual(TerminalSurfaceState.resolve(isPresented: false, isAppActive: false), .backgrounded)
    }

    func testHidingSuspendsOnceAndReturningResumesOnce() {
        let lifecycle = TerminalSurfaceLifecycle()
        let loop = FakeRenderLoop()
        lifecycle.attach(loop)

        lifecycle.setPresented(false)
        lifecycle.setPresented(false)
        XCTAssertEqual(lifecycle.state, .temporarilyHidden)
        XCTAssertEqual(loop.suspendEvents, 1)

        lifecycle.setPresented(true)
        lifecycle.setPresented(true)
        XCTAssertEqual(lifecycle.state, .visible)
        XCTAssertEqual(loop.resumeEvents, 1, "exactly one cursor cycle restart")
        XCTAssertEqual(lifecycle.counters.finalizeCalls, 0, "hiding never finalises")
    }

    func testHiddenToBackgroundedAndBackDoesNotDoubleSuspendOrResumeEarly() {
        let lifecycle = TerminalSurfaceLifecycle()
        let loop = FakeRenderLoop()
        lifecycle.attach(loop)

        lifecycle.setPresented(false)
        lifecycle.setAppActive(false)
        XCTAssertEqual(lifecycle.state, .backgrounded)
        XCTAssertEqual(lifecycle.counters.suspendCalls, 1)

        // App becomes active while the pane is still hidden: stays paused.
        lifecycle.setAppActive(true)
        XCTAssertEqual(lifecycle.state, .temporarilyHidden)
        XCTAssertEqual(lifecycle.counters.resumeCalls, 0)
        XCTAssertTrue(loop.suspended)

        lifecycle.setPresented(true)
        XCTAssertEqual(lifecycle.counters.resumeCalls, 1)
        XCTAssertFalse(loop.suspended)
    }

    func testDisposeFinalisesOnceAndIsTerminal() {
        let lifecycle = TerminalSurfaceLifecycle()
        let loop = FakeRenderLoop()
        lifecycle.attach(loop)

        XCTAssertTrue(lifecycle.dispose())
        XCTAssertFalse(lifecycle.dispose())
        XCTAssertEqual(loop.finalizeEvents, 1)
        XCTAssertEqual(lifecycle.state, .disposed)

        lifecycle.setPresented(false)
        lifecycle.setPresented(true)
        lifecycle.setAppActive(false)
        XCTAssertEqual(lifecycle.state, .disposed)
        XCTAssertEqual(loop.resumeEvents, 0)
    }

    func testRepeatedFinalClosesFinaliseEachRendererExactlyOnce() {
        var loops: [FakeRenderLoop] = []
        for _ in 0..<5 {
            let lifecycle = TerminalSurfaceLifecycle()
            let loop = FakeRenderLoop()
            lifecycle.attach(loop)
            lifecycle.dispose()
            lifecycle.dispose()
            loops.append(loop)
        }
        XCTAssertEqual(loops.map(\.finalizeEvents), [1, 1, 1, 1, 1])
    }

    func testDetachFinalisesOnlyTheOutgoingRendererAndAllowsAnother() {
        let lifecycle = TerminalSurfaceLifecycle()
        let first = FakeRenderLoop()
        lifecycle.attach(first)
        lifecycle.setPresented(false)
        XCTAssertEqual(first.finalizeEvents, 0)

        lifecycle.detach()
        lifecycle.detach()
        XCTAssertEqual(first.finalizeEvents, 1)
        XCTAssertEqual(lifecycle.state, .temporarilyHidden)

        let second = FakeRenderLoop()
        lifecycle.attach(second)
        XCTAssertTrue(second.suspended)
        XCTAssertTrue(lifecycle.dispose())
        lifecycle.detach()
        XCTAssertFalse(lifecycle.dispose())
        XCTAssertEqual(first.finalizeEvents, 1)
        XCTAssertEqual(second.finalizeEvents, 1)
    }

    func testAttachingToHiddenOrDisposedSurfaceAppliesCurrentState() {
        let hidden = TerminalSurfaceLifecycle()
        hidden.setPresented(false)
        let hiddenLoop = FakeRenderLoop()
        hidden.attach(hiddenLoop)
        XCTAssertTrue(hiddenLoop.suspended, "a view created while hidden starts paused")

        let disposed = TerminalSurfaceLifecycle()
        disposed.dispose()
        let lateLoop = FakeRenderLoop()
        disposed.attach(lateLoop)
        XCTAssertEqual(lateLoop.finalizeEvents, 1, "late attach after final close is released")
    }

    func testKeepAwakeNeedsVisibleForegroundConnectedSession() {
        XCTAssertTrue(TerminalSurfaceState.visible.allowsKeepAwake(sessionConnected: true))
        XCTAssertFalse(TerminalSurfaceState.visible.allowsKeepAwake(sessionConnected: false))
        XCTAssertFalse(TerminalSurfaceState.temporarilyHidden.allowsKeepAwake(sessionConnected: true))
        XCTAssertFalse(TerminalSurfaceState.backgrounded.allowsKeepAwake(sessionConnected: true))
        XCTAssertFalse(TerminalSurfaceState.disposed.allowsKeepAwake(sessionConnected: true))
    }
}
