#if os(iOS)
import Testing
import UIKit

@testable import SwiftTerm

// Termex: covers the suspend/resume/dispose hooks and the bounded display queue.
@MainActor
@Suite struct TermexRenderLifecycleTests {
    @Test func suspendPausesLinkAndResumeIsIdempotent() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        #expect(!view.termexRenderingSuspended)

        view.termexSetRenderingSuspended(true)
        view.termexSetRenderingSuspended(true)
        #expect(view.termexRenderingSuspended)
        #expect(view.link.isPaused)
        #expect(view.termexTicksWhileSuspended == 0)

        view.termexSetRenderingSuspended(false)
        #expect(!view.termexRenderingSuspended)
    }

    @Test func updateUiClosedIsIdempotentAndInvalidatesLink() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        view.updateUiClosed()
        view.updateUiClosed()
        #expect(view.termexRenderingSuspended)
        #if canImport(MetalKit)
        #expect(view.metalView == nil)
        #expect(view.metalRenderer == nil)
        #endif
    }

    @Test func heavyOutputKeepsOneDisplayRequestPending() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        for _ in 0..<5_000 {
            view.queuePendingDisplay()
        }
        #expect(view.pendingDisplay)
        // One scheduled redraw drains the gate; the flood did not queue 5 000 of them.
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(!view.pendingDisplay)
    }
}
#endif
