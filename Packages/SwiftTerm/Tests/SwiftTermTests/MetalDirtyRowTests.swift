#if os(macOS)
import AppKit
import Metal
import Testing

@testable import SwiftTerm

// Termex: row-rebuild counters for dirty-row preservation (issue #89).
@MainActor
@Suite(.serialized, .enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct MetalDirtyRowTests {
    /// Draws a frame and waits for it to complete; draws requested while a
    /// frame is in flight are refused by the frame coordinator.
    private func settle(_ view: TerminalView) {
        let before = view.metalRendererStatus.presentedFrameCount
        view.drawMetalFrameNow()
        let deadline = Date().addingTimeInterval(1)
        while view.metalRendererStatus.presentedFrameCount == before, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func makeView(rows: Int = 40) throws -> TerminalView {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        view.getTerminal().resize(cols: 80, rows: rows)
        try view.setUseMetal(true)
        view.metalBufferingMode = .adaptive
        for r in 1...rows { view.feed(text: "row \(r)\r\n") }
        view.updateDisplay()
        settle(view)
        settle(view)
        return view
    }

    @Test func oneRowEditRebuildsOneRowPerRow() throws {
        let view = try makeView()
        view.feed(text: "x")
        view.updateDisplay()
        settle(view)
        let stats = view.lastMetalRenderStats
        #expect(stats.rowsRebuilt >= 1)
        #expect(stats.rowsRebuilt <= 3)
        #expect(stats.bufferingMode == .perRowPersistent)
    }

    @Test func coalescedUpdatesKeepEarlierDirtyRows() throws {
        let view = try makeView()
        view.metalDirtyRange = nil
        view.termexMergeMetalDirtyRange(4...6)
        view.termexMergeMetalDirtyRange(19...20)
        #expect(view.metalDirtyRange == 4...20)
        view.termexMergeMetalDirtyRange(nil)
        #expect(view.metalDirtyRange == 4...20)
        view.termexMergeMetalDirtyRange(10...11)
        #expect(view.metalDirtyRange == 4...20)
    }

    @Test func successiveDisplayUpdatesBeforeDrawUnion() throws {
        let view = try makeView()
        view.metalDirtyRange = nil
        view.getTerminal().feed(text: "\u{1b}[3;1Ha")
        view.updateDisplay()
        let first = try #require(view.metalDirtyRange)
        view.getTerminal().feed(text: "\u{1b}[30;1Hb")
        view.updateDisplay()
        let merged = try #require(view.metalDirtyRange)
        #expect(merged.lowerBound <= first.lowerBound)
        #expect(merged.upperBound >= 30)
    }

    @Test func fullScreenRepaintStillAggregates() throws {
        let view = try makeView()
        view.getTerminal().feed(text: "\u{1b}[1;1H")
        for r in 1...40 { view.feed(text: "\u{1b}[\(r);1Hfull \(r)") }
        view.updateDisplay()
        settle(view)
        #expect(view.lastMetalRenderStats.bufferingMode == .perFrameAggregated)
        #expect(view.lastMetalRenderStats.rowsRebuilt >= 30)
    }
}
#endif
