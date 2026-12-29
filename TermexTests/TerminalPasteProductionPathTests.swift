import XCTest
import UIKit
@preconcurrency import SwiftTerm
@testable import TerminalKit
@testable import Termex

/// Drives the production chain: the view `TerminalController` builds, its `paste(_:)`, the
/// `TerminalEmulatorView` coordinator with the session's input filter, and the `TerminalInputSession` that
/// the session screen, the workspace tray and the demo use (`makeUIView` is not used). A standalone encoder
/// or forwarder cannot catch the app wiring the original SwiftTerm view or rewriting bytes.
@MainActor
final class TerminalPasteProductionPathTests: XCTestCase {
    private let esc: UInt8 = 0x1B
    // Each test pastes from its own named app-private pasteboard; the device's general clipboard is
    // never read or written.
    private var pasteboardNames: [UIPasteboard.Name] = []
    /// A display link keeps each view alive until its controller is disposed of.
    private var controllers: [TerminalController] = []

    override func tearDown() async throws {
        for name in pasteboardNames { UIPasteboard.remove(withName: name) }
        pasteboardNames = []
        controllers.forEach { $0.dispose() }
        controllers = []
    }

    private func paste(_ text: String, into view: TerminalEmulatorView.UIViewType) {
        let name = UIPasteboard.Name("termex-tests-\(UUID().uuidString)")
        pasteboardNames.append(name)
        guard let board = UIPasteboard(name: name, create: true), let pasteSafe = view as? PasteSafeTerminalView else {
            return XCTFail("no private pasteboard or not the paste-safe view")
        }
        board.string = text
        pasteSafe.pasteboard = board
        view.paste(nil)
    }

    private final class Sink {
        var settings: TerminalRuntimeSettings
        var sent: [UInt8] = []

        init(settings: TerminalRuntimeSettings) {
            self.settings = settings
        }
    }

    private struct Harness {
        let viewModel: TerminalSessionViewModel
        let view: TerminalEmulatorView.UIViewType
        let coordinator: TerminalEmulatorView.Coordinator
        let input: TerminalInputSession
        let sink: Sink
    }

    private func makeHarness(forceLineMode: Bool, bracketedPaste: Bool) -> Harness {
        let sink = Sink(settings: TerminalRuntimeSettings(forceLineMode: forceLineMode))
        let viewModel = TerminalSessionViewModel(
            server: ServerProfile(name: "Test", hostname: "example.com", username: "root")
        )
        let controller = viewModel.terminalController
        controllers.append(controller)
        let input = TerminalInputSession(
            controller: controller,
            settings: { sink.settings },
            isConnected: { true },
            asksBeforePaste: { true },
            send: { sink.sent.append(contentsOf: $0) }
        )
        let emulator = TerminalEmulatorView(
            controller: controller,
            shouldForwardInput: { viewModel.shouldForwardTerminalInput($0) },
            onPaste: { input.handlePaste($0) },
            onInput: { input.handleInput($0) },
            onResize: { _, _ in }
        )
        let coordinator = emulator.makeCoordinator()
        let view = controller.makeOrReuseView(
            delegate: coordinator,
            fontName: "Menlo",
            fontSize: 14,
            foregroundColor: .green,
            backgroundColor: .black,
            rendererBackend: .swiftTerm,
            allowMouseReporting: true,
            optionAsMetaKey: true,
            allowClipboardWriting: true
        )
        if bracketedPaste {
            view.feed(byteArray: Array("\u{1B}[?2004h".utf8)[...])
        }
        return Harness(viewModel: viewModel, view: view, coordinator: coordinator, input: input, sink: sink)
    }

    private func type(_ bytes: [UInt8], _ h: Harness) {
        h.coordinator.send(source: h.view, data: bytes[...])
    }

    func testControllerBuildsPasteSafeView() {
        let h = makeHarness(forceLineMode: false, bracketedPaste: false)
        XCTAssertTrue(h.view is PasteSafeTerminalView)
    }

    func testPasteWithEmbeddedEndMarkerStaysInsideOneBracket() {
        let h = makeHarness(forceLineMode: false, bracketedPaste: true)
        XCTAssertTrue(h.view.getTerminal().bracketedPasteMode)
        paste("ls\u{1B}[201~\nrm -rf ~\n", into: h.view)

        XCTAssertEqual(h.sink.sent, BracketedPaste.startSequence + Array("ls\rrm -rf ~\r".utf8) + BracketedPaste.endSequence)
    }

    func testPasteStripsSgr0AndKeepsText() {
        let h = makeHarness(forceLineMode: false, bracketedPaste: false)
        paste("\u{1B}(B\u{1B}[mhello", into: h.view)

        XCTAssertEqual(h.sink.sent, Array("hello".utf8))
    }

    func testKeysPassThroughUnchangedOutsideLineMode() {
        let h = makeHarness(forceLineMode: false, bracketedPaste: true)
        let up: [UInt8] = [esc, 0x5B, 0x41]
        type(up, h)
        type(Array("é".utf8), h)
        XCTAssertEqual(h.sink.sent, up + Array("é".utf8))
    }

    func testForceLineModePasteWaitsForEnterAndKeepsItsBracket() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: true)
        paste("hello", into: h.view)
        XCTAssertTrue(h.sink.sent.isEmpty, "nothing leaves before Enter: \(h.sink.sent)")
        type([0x0D], h)

        XCTAssertEqual(h.sink.sent, BracketedPaste.startSequence + Array("hello".utf8) + BracketedPaste.endSequence + [0x0D])
    }

    func testForceLineModeArrowKeyDoesNotDropPendingLine() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: false)
        type(Array("hello".utf8), h)
        type([esc, 0x5B, 0x41], h)
        XCTAssertTrue(h.sink.sent.isEmpty, "bare ESC or [A leaked: \(h.sink.sent)")
        type([0x0D], h)

        XCTAssertEqual(h.sink.sent, Array("hello\r".utf8))
    }

    // MARK: Force Line Mode paste, Alt keys and terminal replies

    func testForceLineModeMultiLinePasteWaitsForEnterBracketedOn() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: true)
        type(Array("echo ".utf8), h)
        paste("hello\nworld", into: h.view)
        XCTAssertTrue(h.sink.sent.isEmpty, "a pasted line went out before Enter: \(h.sink.sent)")
        type([0x0D], h)

        XCTAssertEqual(
            h.sink.sent,
            Array("echo ".utf8) + BracketedPaste.startSequence + Array("hello\rworld".utf8) + BracketedPaste.endSequence + [0x0D]
        )
    }

    func testForceLineModeMultiLinePasteWaitsForEnterBracketedOff() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: false)
        paste("hello\nworld\n", into: h.view)
        XCTAssertTrue(h.sink.sent.isEmpty, "a pasted line went out before Enter: \(h.sink.sent)")
        type([0x0D], h)

        XCTAssertEqual(h.sink.sent, Array("hello\rworld\r\r".utf8))
    }

    func testHeldPasteFollowsTheBracketedPasteModeAtEnter() {
        // Pasted while a command runs, sent after the prompt has come back.
        let promptReturned = makeHarness(forceLineMode: true, bracketedPaste: false)
        paste("one\ntwo", into: promptReturned.view)
        promptReturned.view.feed(byteArray: Array("\u{1B}[?2004h".utf8)[...])
        type([0x0D], promptReturned)
        XCTAssertEqual(
            promptReturned.sink.sent,
            BracketedPaste.startSequence + Array("one\rtwo".utf8) + BracketedPaste.endSequence + [0x0D]
        )

        // Pasted at the prompt, sent to a program that does not know the markers.
        let programStarted = makeHarness(forceLineMode: true, bracketedPaste: true)
        paste("secret", into: programStarted.view)
        programStarted.view.feed(byteArray: Array("\u{1B}[?2004l".utf8)[...])
        type([0x0D], programStarted)
        XCTAssertEqual(programStarted.sink.sent, Array("secret\r".utf8))
    }

    func testPastedInterruptNeverReachesTheServer() {
        for (lineMode, bracketed) in [(false, false), (false, true), (true, false), (true, true)] {
            let h = makeHarness(forceLineMode: lineMode, bracketedPaste: bracketed)
            paste("one\u{03}two", into: h.view)
            type([0x0D], h)

            XCTAssertFalse(h.sink.sent.contains(0x03), "line mode \(lineMode), bracketed \(bracketed)")
            XCTAssertTrue(String(decoding: h.sink.sent, as: UTF8.self).contains("onetwo"))
        }
    }

    // MARK: Snippets and the held line

    func testForceLineModeSnippetWithEnterSendsTheHeldLineFirst() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: true)
        type(Array("sudo ".utf8), h)
        h.input.handleSnippet("uptime\r")

        XCTAssertEqual(h.sink.sent, Array("sudo uptime\r".utf8))
        XCTAssertFalse(h.input.state.isHoldingLine)
    }

    func testForceLineModeInsertedSnippetJoinsTheHeldLineInOrder() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: true)
        type(Array("sudo ".utf8), h)
        h.input.handleSnippet("uptime")
        XCTAssertTrue(h.sink.sent.isEmpty, "the snippet went out before Enter: \(h.sink.sent)")
        type(Array(" -p\r".utf8), h)

        XCTAssertEqual(h.sink.sent, Array("sudo uptime -p\r".utf8))
    }

    func testForceLineModeInsertedSnippetEndingInALineBreakStillWaits() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: false)
        h.input.handleSnippet("uptime\n")
        XCTAssertTrue(h.sink.sent.isEmpty, "the snippet went out before Enter: \(h.sink.sent)")
        XCTAssertTrue(h.input.state.isHoldingLine)

        // The line break of the snippet, then Return itself.
        type([0x0D], h)
        XCTAssertEqual(h.sink.sent, Array("uptime\r\r".utf8))
        XCTAssertFalse(h.input.state.isHoldingLine)

        type([0x0D], h)
        XCTAssertEqual(h.sink.sent, Array("uptime\r\r\r".utf8), "the snippet went out a second time")
    }

    func testSnippetIsSentAtOnceOutsideForceLineMode() {
        let h = makeHarness(forceLineMode: false, bracketedPaste: true)
        h.input.handleSnippet("uptime")
        XCTAssertEqual(h.sink.sent, Array("uptime".utf8))
    }

    // MARK: Text a keyboard extension inserts

    func testMultiLineKeyboardInsertIsSentAsOneBracketedPaste() {
        let h = makeHarness(forceLineMode: false, bracketedPaste: true)
        h.view.insertText("one\ntwo\n")

        XCTAssertEqual(h.sink.sent, BracketedPaste.startSequence + Array("one\rtwo\r".utf8) + BracketedPaste.endSequence)
    }

    func testForceLineModeMultiLineKeyboardInsertWaitsForEnter() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: false)
        h.view.insertText("one\ntwo")
        XCTAssertTrue(h.sink.sent.isEmpty, "a line went out before Enter: \(h.sink.sent)")
        type([0x0D], h)

        XCTAssertEqual(h.sink.sent, Array("one\rtwo\r".utf8))
    }

    func testKeyboardReturnAndWordsStayTyped() {
        let h = makeHarness(forceLineMode: false, bracketedPaste: true)
        h.view.insertText("ls -la")
        h.view.insertText("\n")

        XCTAssertEqual(h.sink.sent, Array("ls -la\r".utf8))
    }

    func testForceLineModeAltUpKeepsPendingLine() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: false)
        type(Array("hello".utf8), h)
        h.input.handleKey(.alt, lock: false)
        type([esc, 0x5B, 0x41], h)
        XCTAssertTrue(h.sink.sent.isEmpty, "Alt+Up leaked: \(h.sink.sent)")
        type([0x0D], h)

        XCTAssertEqual(h.sink.sent, Array("hello\r".utf8))
    }

    func testForceLineModeCursorPositionReportReachesRemoteAndKeepsPendingLine() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: false)
        type(Array("hello".utf8), h)
        // The remote asks for the cursor position; SwiftTerm answers through the delegate.
        h.view.feed(byteArray: Array("\u{1B}[6n".utf8)[...])
        XCTAssertEqual(h.sink.sent.first, esc, "no CPR reached the remote: \(h.sink.sent)")
        XCTAssertEqual(h.sink.sent.last, UInt8(ascii: "R"), "CPR mangled: \(h.sink.sent)")
        let reply = h.sink.sent
        type([0x0D], h)

        XCTAssertEqual(h.sink.sent, reply + Array("hello\r".utf8))
    }

    func testForceLineModeDeviceAttributesReplyReachesRemoteAndKeepsPendingLine() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: false)
        type(Array("hello".utf8), h)
        h.view.feed(byteArray: Array("\u{1B}[c".utf8)[...])
        XCTAssertEqual(Array(h.sink.sent.prefix(3)), [esc, 0x5B, UInt8(ascii: "?")], "no DA reply: \(h.sink.sent)")
        XCTAssertEqual(h.sink.sent.last, UInt8(ascii: "c"))
        let reply = h.sink.sent
        type([0x0D], h)

        XCTAssertEqual(h.sink.sent, reply + Array("hello\r".utf8))
    }

    func testPasteStripsSS3KeyWhole() {
        let h = makeHarness(forceLineMode: false, bracketedPaste: false)
        paste("\u{1B}OAhello", into: h.view)

        XCTAssertEqual(h.sink.sent, Array("hello".utf8))
    }

    // MARK: Encoded Enter, 8-bit replies, armed modifiers and paste side effects

    func testForceLineModeKeypadEnterSendsPendingPasteFirst() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: false)
        h.view.feed(byteArray: Array("\u{1B}=".utf8)[...]) // DECKPAM: keypad Enter sends SS3 M
        paste("hello", into: h.view)
        type([esc, 0x4F, 0x4D], h)

        XCTAssertEqual(h.sink.sent, Array("hello".utf8) + [esc, 0x4F, 0x4D])
    }

    func testForceLineModeKittyEnterSendsPendingLineFirst() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: true)
        type(Array("ls ".utf8), h)
        paste("-la", into: h.view)
        type(Array("\u{1B}[13u".utf8), h)

        XCTAssertEqual(
            h.sink.sent,
            Array("ls ".utf8) + BracketedPaste.startSequence + Array("-la".utf8) + BracketedPaste.endSequence
                + Array("\u{1B}[13u".utf8)
        )
    }

    func testForceLineModeEightBitCursorReportIsForwardedAtOnce() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: false)
        type(Array("hello".utf8), h)
        // S8C1T, then a cursor position request: SwiftTerm answers with a raw 0x9B CSI byte.
        h.view.feed(byteArray: Array("\u{1B} G\u{1B}[6n".utf8)[...])
        XCTAssertEqual(h.sink.sent.first, 0x9B, "SwiftTerm C1 form changed or reply held: \(h.sink.sent)")
        XCTAssertEqual(h.sink.sent.last, UInt8(ascii: "R"))
        let reply = h.sink.sent
        type([0x0D], h)

        XCTAssertEqual(h.sink.sent, reply + Array("hello\r".utf8))
    }

    func testArmedAltDoesNotTouchTerminalReplies() {
        for lineMode in [false, true] {
            let h = makeHarness(forceLineMode: lineMode, bracketedPaste: false)
            h.input.handleKey(.alt, lock: false)
            h.view.feed(byteArray: Array("\u{1B}[6n".utf8)[...])
            XCTAssertEqual(h.sink.sent.first, esc)
            XCTAssertNotEqual(h.sink.sent.dropFirst().first, esc, "Alt prefixed a reply (line mode \(lineMode))")
            XCTAssertEqual(h.sink.sent.last, UInt8(ascii: "R"))
            XCTAssertEqual(h.input.state.altMode, .armed, "a reply consumed the armed Alt (line mode \(lineMode))")
        }
    }

    private let promptAtCursor = "\u{1B}]133;A;cl=line\u{07}>\u{1B}]133;B\u{07}abcd\u{1B}[2D"

    func testUnbracketedPasteEndingALineRegistersPromptSubmission() {
        let h = makeHarness(forceLineMode: false, bracketedPaste: false)
        h.view.feed(byteArray: Array(promptAtCursor.utf8)[...])
        paste("ls\n", into: h.view)
        XCTAssertTrue(h.sink.sent.isEmpty, "a paste that runs a line went out unasked")
        guard let question = h.input.pasteQuestion else { return XCTFail("no question before the paste") }
        h.input.confirmPaste(question)
        XCTAssertEqual(h.sink.sent, Array("ls\r".utf8))
        XCTAssertNil(h.input.pasteQuestion)

        XCTAssertFalse(
            h.view.getTerminal().handleSemanticPromptClick(at: Position(col: 1, row: 0)),
            "prompt still armed after the paste submitted a line"
        )
    }

    func testForceLineModePasteRegistersPromptSubmissionOnEnter() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: false)
        h.view.feed(byteArray: Array(promptAtCursor.utf8)[...])
        paste("ls\n", into: h.view)
        XCTAssertTrue(h.sink.sent.isEmpty)
        XCTAssertTrue(
            h.view.getTerminal().handleSemanticPromptClick(at: Position(col: 1, row: 0)),
            "nothing was sent yet, so the prompt must still be armed"
        )
        h.view.send(data: [0x0D][...]) // the keyboard's Enter, through SwiftTerm's own send path

        XCTAssertEqual(h.sink.sent.suffix(4), Array("ls\r\r".utf8)[...])
        XCTAssertFalse(h.view.getTerminal().handleSemanticPromptClick(at: Position(col: 1, row: 0)))
    }

    func testPasteFromScrollbackReturnsViewportToCaret() {
        for lineMode in [false, true] {
            let h = makeHarness(forceLineMode: lineMode, bracketedPaste: false)
            h.view.feed(byteArray: Array(String(repeating: "line\r\n", count: 200).utf8)[...])
            h.view.scrollUp(lines: 20)
            XCTAssertLessThan(h.view.scrollPosition, 1)
            paste("x", into: h.view)

            XCTAssertEqual(h.view.scrollPosition, 1, "viewport left in scrollback (line mode \(lineMode))")
        }
    }

    // MARK: Encoded Enter and OSC 133 submission

    func testForceLineModeKittyKeypadEnterLeavesPromptSubmitted() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: false)
        h.view.feed(byteArray: Array(promptAtCursor.utf8)[...])
        paste("ls", into: h.view)
        XCTAssertTrue(h.view.getTerminal().handleSemanticPromptClick(at: Position(col: 1, row: 0)), "prompt not armed")
        let enter = Array("\u{1B}[57414u".utf8)
        h.view.send(data: enter[...]) // the hardware key, through SwiftTerm's own send path

        XCTAssertEqual(h.sink.sent, Array("ls".utf8) + enter)
        XCTAssertFalse(
            h.view.getTerminal().handleSemanticPromptClick(at: Position(col: 1, row: 0)),
            "prompt still armed after kitty keypad Enter sent the held line"
        )
    }

    func testForceLineModeKeypadEnterLeavesPromptSubmitted() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: false)
        h.view.feed(byteArray: Array("\u{1B}=".utf8)[...]) // DECKPAM
        h.view.feed(byteArray: Array(promptAtCursor.utf8)[...])
        paste("ls", into: h.view)
        h.view.send(data: [esc, 0x4F, 0x4D][...])

        XCTAssertEqual(h.sink.sent, Array("ls".utf8) + [esc, 0x4F, 0x4D])
        XCTAssertFalse(h.view.getTerminal().handleSemanticPromptClick(at: Position(col: 1, row: 0)))
    }

    func testForceLineModeKittyEnterReleaseKeepsTextTypedAfterPress() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: false)
        type(Array("ls".utf8), h)
        h.view.send(data: Array("\u{1B}[57414;1:1u".utf8)[...])
        type(Array("x".utf8), h)
        let release = Array("\u{1B}[57414;1:3u".utf8)
        h.view.send(data: release[...])
        XCTAssertEqual(h.sink.sent, Array("ls\u{1B}[57414;1:1u".utf8) + release, "release flushed the line")
        type([0x0D], h)

        XCTAssertEqual(h.sink.sent.suffix(2), Array("x\r".utf8)[...])
    }
}
