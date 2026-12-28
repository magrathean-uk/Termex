//
//  TermexViewFeedTests.swift
//
//  Termex: what output and a font change may do to the selection and the terminal modes.
//

#if os(macOS) || os(iOS)
import Testing
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@testable import SwiftTerm

@MainActor
@Suite struct TermexViewFeedTests {
    private let esc = "\u{1b}"

    /// Call it in `defer` as soon as the view exists. On iOS a display link keeps the view alive until it is closed.
    private func close(_ view: TerminalView) {
        #if os(iOS)
        view.updateUiClosed()
        #endif
    }

    private func makeView() -> TerminalView {
        TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
    }

    @Test func fontChangeKeepsTheModesOfTheRunningProgram() {
        let view = makeView()
        defer { close(view) }
        let terminal: Terminal = view.terminal
        view.feed(text: "\(esc)[?1h\(esc)[?25l")
        let cols = terminal.cols

        view.font = TTFont.monospacedSystemFont(ofSize: 30, weight: .regular)

        #expect(terminal.cols < cols)
        #expect(terminal.applicationCursor)
        #expect(terminal.cursorHidden)
    }

    // No line feeds here: the Mac view still clears the selection on each of them.
    @Test func selectionEndsOnlyWhenItsOwnTextChanges() {
        let view = makeView()
        defer { close(view) }
        view.feed(text: "\(esc)[1;1Hkeep this\(esc)[3;1Hother")
        view.selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 4, row: 0))
        let text = view.selection.getSelectedText()
        #expect(view.allowMouseReporting)

        view.feed(text: "\(esc)[3;1Hchanged\(esc)[1;6Hthat")
        #expect(view.selection.active)
        #expect(view.selection.getSelectedText() == text)

        view.feed(text: "\(esc)[1;1HK")
        #expect(!view.selection.active)
    }

    @Test func selectionEndsWhenTheOtherScreenIsShown() {
        let view = makeView()
        defer { close(view) }
        view.feed(text: "keep this")
        view.selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 4, row: 0))

        view.feed(text: "\(esc)[?1049h")

        #expect(!view.selection.active)
    }

#if os(iOS)
    @Test func outputCannotReadTheScreen() {
        let view = makeView()
        defer { close(view) }
        let delegate = ReplyCapturingDelegate()
        view.terminalDelegate = delegate
        view.feed(text: "secret\(esc)[7;1;1;1;1;1*y\(esc)]7;file:///tmp\u{07}")

        #expect(String(decoding: delegate.sent, as: UTF8.self).contains("7!~0000"))
        #expect(view.terminal.hostCurrentDirectory == nil)
    }

    @Test func selectionStaysWithItsTextWhileOutputScrolls() {
        let view = makeView()
        defer { close(view) }
        view.feed(text: "first line\r\n")
        view.selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 5, row: 0))
        let text = view.selection.getSelectedText()

        for line in 0..<(view.terminal.rows * 2) {
            view.feed(text: "line \(line)\r\n")
        }

        #expect(view.selection.active)
        #expect(view.selection.getSelectedText() == text)
    }
#endif
}

#if os(iOS)
private final class ReplyCapturingDelegate: TerminalViewDelegate {
    var sent: [UInt8] = []

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(contentsOf: data) }
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
}
#endif
#endif
