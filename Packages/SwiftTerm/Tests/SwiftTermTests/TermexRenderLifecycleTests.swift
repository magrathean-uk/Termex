#if os(iOS)
import MetalKit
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

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @Test func appActivityIsStillFollowedAfterASuspend() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        view.textBlinkApplicationActive = true

        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        await waitUntil { !view.textBlinkApplicationActive }
        #expect(!view.textBlinkApplicationActive)
        view.termexSetRenderingSuspended(true)
        view.termexSetRenderingSuspended(false)

        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await waitUntil { view.textBlinkApplicationActive }
        #expect(view.textBlinkApplicationActive)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func frameFailuresInTheBackgroundDoNotEndMetal() throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        try view.setUseMetal(true)
        defer { view.updateUiClosed() }
        let report = MetalRendererRecoveryReport(reason: .activeFrame,
                                                 failureDuration: 0,
                                                 commandBufferStatus: .error,
                                                 commandBufferError: nil)

        // Two failures within 30 seconds would switch to Core Graphics.
        for _ in 0..<2 {
            let renderer = try #require(view.metalRenderer)
            view.textBlinkApplicationActive = false
            view.termexSetRenderingSuspended(true)
            view.metalRenderer(renderer, requiresRecovery: report)
            #expect(view.metalRenderer === renderer)

            view.textBlinkApplicationActive = true
            view.termexSetRenderingSuspended(false)
            #expect(view.metalRenderer !== renderer)
        }
        #expect(view.isUsingMetalRenderer)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func changedRowsAreKeptWhileDrawingIsPaused() throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        try view.setUseMetal(true)
        defer { view.updateUiClosed() }
        let renderer = try #require(view.metalRenderer)
        let metalView = try #require(view.metalView)
        view.textBlinkApplicationActive = false
        view.termexSetRenderingSuspended(true)
        view.metalDirtyRange = 0...2

        renderer.draw(in: metalView)

        #expect(view.metalDirtyRange == 0...2)
    }
}
#endif
