//
//  TermexViewInputTests.swift
//
//  Termex: scrolling, held keys and link taps of the UIKit view.
//

#if os(iOS)
import MetalKit
import Testing
import UIKit

@testable import SwiftTerm

/// Stands in for the finger and the momentum that a unit test cannot produce.
private final class ScriptedScrollTerminalView: TerminalView {
    var touching = false
    var coasting = false

    override var isTracking: Bool { touching }
    override var isDecelerating: Bool { coasting }
}

// A display link keeps its view alive until the view is closed, so every test closes its view as soon as it has it.
@MainActor
@Suite struct TermexViewInputTests {
    private func fill(_ view: TerminalView, lines: Int) {
        for line in 0..<lines {
            view.feed(text: "line \(line)\r\n")
        }
    }

    @Test func outputAfterAFlickKeepsThePlaceInTheScrollback() {
        let view = ScriptedScrollTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        defer { view.updateUiClosed() }
        fill(view, lines: 200)
        let cellHeight = view.cellDimension.height

        view.touching = true
        view.contentOffset = CGPoint(x: 0, y: 100 * cellHeight)
        view.touching = false
        view.coasting = true
        view.contentOffset = CGPoint(x: 0, y: 40 * cellHeight)
        view.coasting = false
        view.feed(text: "more\r\n")

        #expect(view.terminal.displayBuffer.yDisp == 40)
        #expect(abs(view.contentOffset.y - 40 * cellHeight) < 1)
    }

    @Test func momentumDoesNotFreezeAViewThatFollowsTheOutput() {
        let view = ScriptedScrollTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        defer { view.updateUiClosed() }
        fill(view, lines: 200)

        view.coasting = true
        view.contentOffset = CGPoint(x: 0, y: 40 * view.cellDimension.height)

        #expect(!view.userScrolling)
    }

    @Test func voiceOverPagingKeepsThePlaceInTheScrollback() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        defer { view.updateUiClosed() }
        fill(view, lines: 200)
        let bottom = view.terminal.displayBuffer.yDisp
        #expect(!view.accessibilityScroll(.down))

        #expect(view.accessibilityScroll(.up))
        let row = view.terminal.displayBuffer.yDisp
        #expect(row == bottom - view.terminal.rows)
        view.feed(text: "more\r\n")

        #expect(view.terminal.displayBuffer.yDisp == row)
        #expect(abs(view.contentOffset.y - CGFloat(row) * view.cellDimension.height) < 1)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func lastRowEndsAtTheBottomEdgeOfTheView() throws {
        // The height leaves part of a row over, so the first row is cut off.
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 207))
        defer { view.updateUiClosed() }
        fill(view, lines: 100)
        let cellHeight = view.cellDimension.height
        let metalView = MTKView(frame: view.bounds, device: MTLCreateSystemDefaultDevice())
        let renderer = try MetalTerminalRenderer(view: metalView, terminalView: view)
        let buffer = view.terminal.displayBuffer

        let range = try #require(renderer.visibleRowRange(buffer: buffer, cellHeight: cellHeight, terminalView: view))

        #expect(range.lastRow == buffer.lines.count - 1)
        let bottom = CGFloat(range.lastRow - range.firstRow + 1) * cellHeight - range.shift
        #expect(abs(bottom - view.bounds.height) < 1)
    }

    @Test func cancelledPressEndsTheKeyRepeat() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        defer { view.updateUiClosed() }
        let timer = Timer(timeInterval: 60, repeats: true) { _ in }
        view.keyRepeat = timer
        view.commandActive = true

        view.pressesCancelled([], with: nil)

        #expect(!timer.isValid)
        #expect(view.keyRepeat == nil)
        #expect(!view.commandActive)
    }

    @Test func suspendingEndsTheKeyRepeat() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        defer { view.updateUiClosed() }
        let timer = Timer(timeInterval: 60, repeats: true) { _ in }
        view.keyRepeat = timer

        view.termexSetRenderingSuspended(true)

        #expect(!timer.isValid)
    }

    @Test func tapFindsAWebAddressWithoutAHover() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 200))
        defer { view.updateUiClosed() }
        view.feed(text: "see https://example.com/a now\r\n/etc/hosts")
        let address = Position(col: 10, row: 0)

        #expect(view.termexLinkForTap(at: address)?.link == "https://example.com/a")
        #expect(view.termexLinkForTap(at: Position(col: 0, row: 0))?.link == nil)
        #expect(view.termexLinkForTap(at: Position(col: 2, row: 1))?.link == nil)

        // With a selection, the tap ends the selection.
        view.selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 3, row: 0))
        #expect(view.termexLinkForTap(at: address)?.link == nil)
        view.selection.selectNone()

        view.linkReporting = .none
        #expect(view.termexLinkForTap(at: address)?.link == nil)
    }
}
#endif
