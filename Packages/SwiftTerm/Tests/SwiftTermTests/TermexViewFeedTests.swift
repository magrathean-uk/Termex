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

    private func makeView() -> TerminalView {
        TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
    }

    @Test func fontChangeKeepsTheModesOfTheRunningProgram() {
        let view = makeView()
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
        view.feed(text: "keep this")
        view.selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 4, row: 0))

        view.feed(text: "\(esc)[?1049h")

        #expect(!view.selection.active)
    }

#if os(iOS)
    @Test func selectionStaysWithItsTextWhileOutputScrolls() {
        let view = makeView()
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
#endif
