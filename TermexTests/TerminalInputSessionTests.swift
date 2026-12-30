import Foundation
import SwiftUI
import TerminalKit
import XCTest
@testable import Termex

@MainActor
final class TerminalInputSessionTests: XCTestCase {
    /// The session's surroundings, which a test can change between two keys.
    private final class Surroundings {
        var settings = TerminalRuntimeSettings()
        var isConnected = true
        var asksBeforePaste = true
        var sent: [UInt8] = []
    }

    private func makeSession(forceLineMode: Bool = false) -> (input: TerminalInputSession, around: Surroundings) {
        let around = Surroundings()
        around.settings.forceLineMode = forceLineMode
        let input = TerminalInputSession(
            controller: TerminalController(),
            settings: { around.settings },
            isConnected: { around.isConnected },
            asksBeforePaste: { around.asksBeforePaste },
            send: { around.sent.append(contentsOf: $0) }
        )
        return (input, around)
    }

    private func type(_ text: String, _ input: TerminalInputSession) {
        input.handleInput(Array(text.utf8)[...])
    }

    // MARK: Paste question

    func testPasteWithLineBreaksWaitsForConsentWithoutBracketedPaste() throws {
        let (input, around) = makeSession()
        XCTAssertFalse(input.handlePaste(TerminalPaste(text: "one\ntwo", bracketed: false)))
        XCTAssertTrue(around.sent.isEmpty)
        let question = try XCTUnwrap(input.pasteQuestion)
        XCTAssertEqual(question.lineCount, 2)
        XCTAssertTrue(question.message.contains("one"))
        XCTAssertTrue(question.message.contains("two"))

        input.confirmPaste(question)
        XCTAssertEqual(around.sent, Array("one\rtwo".utf8))
        XCTAssertNil(input.pasteQuestion)
    }

    func testCancelledPasteSendsNothing() {
        let (input, around) = makeSession()
        _ = input.handlePaste(TerminalPaste(text: "ls\n", bracketed: false))
        input.cancelPaste()
        XCTAssertNil(input.pasteQuestion)
        XCTAssertTrue(around.sent.isEmpty)
    }

    func testPasteThatRunsNothingOrIsSwitchedOffGoesOutAtOnce() {
        let (input, around) = makeSession()
        XCTAssertTrue(input.handlePaste(TerminalPaste(text: "one two", bracketed: false)))
        XCTAssertTrue(input.handlePaste(TerminalPaste(text: "one\ntwo", bracketed: true)))
        around.asksBeforePaste = false
        XCTAssertTrue(input.handlePaste(TerminalPaste(text: "one\ntwo", bracketed: false)))

        XCTAssertNil(input.pasteQuestion)
        XCTAssertEqual(
            around.sent,
            Array("one two".utf8) + BracketedPaste.startSequence + Array("one\rtwo".utf8)
                + BracketedPaste.endSequence + Array("one\rtwo".utf8)
        )
    }

    func testForceLineModeHoldsAPasteWithoutAQuestion() {
        let (input, around) = makeSession(forceLineMode: true)
        XCTAssertFalse(input.handlePaste(TerminalPaste(text: "one\ntwo", bracketed: false)))
        XCTAssertNil(input.pasteQuestion)
        XCTAssertEqual(input.lineModeStatus.heldLines, 2)
        type("\r", input)
        XCTAssertEqual(around.sent, Array("one\rtwo\r".utf8))
    }

    func testPasteConfirmedAfterForceLineModeWasSwitchedOnIsHeld() throws {
        let (input, around) = makeSession()
        _ = input.handlePaste(TerminalPaste(text: "one\ntwo", bracketed: false))
        around.settings.forceLineMode = true
        input.confirmPaste(try XCTUnwrap(input.pasteQuestion))
        XCTAssertTrue(around.sent.isEmpty)
        XCTAssertTrue(input.state.isHoldingLine)
    }

    // MARK: Force Line Mode

    func testTypedTextKeysAndPastesReachTheServerInOrderOnReturn() {
        let (input, around) = makeSession(forceLineMode: true)
        type("echo ", input)
        XCTAssertFalse(input.handlePaste(TerminalPaste(text: "a", bracketed: false)))
        input.handleKey(.pipe, lock: false)
        input.handleKey(.up, lock: false)
        XCTAssertTrue(input.lineModeStatus.droppedKeyHint)
        type("b", input)
        XCTAssertTrue(around.sent.isEmpty, "something went out before Return: \(around.sent)")
        XCTAssertEqual(input.lineModeStatus.heldText, "echo a|b")

        around.isConnected = false
        type("\r", input)
        XCTAssertTrue(around.sent.isEmpty)
        XCTAssertTrue(input.lineModeStatus.notSentHint)

        around.isConnected = true
        type("\r", input)
        XCTAssertEqual(around.sent, Array("echo a|b\r".utf8))
        XCTAssertNil(input.lineModeStatus.heldText)
    }

    // MARK: Showing the held text

    func testShownHeldTextStaysForItsOwnLineOnly() {
        let (input, around) = makeSession(forceLineMode: true)
        var reveal = HeldTextReveal()
        reveal.toggle(for: input.lineModeStatus)
        type("first", input)
        XCTAssertFalse(reveal.shows(input.lineModeStatus), "a request without held text counted for the next line")

        reveal.toggle(for: input.lineModeStatus)
        XCTAssertTrue(reveal.shows(input.lineModeStatus))
        reveal.toggle(for: input.lineModeStatus)
        XCTAssertFalse(reveal.shows(input.lineModeStatus))
        reveal.toggle(for: input.lineModeStatus)

        // More input, a dropped key and a Return without a connection all keep the line.
        type(" more", input)
        input.handleKey(.up, lock: false)
        _ = input.handlePaste(TerminalPaste(text: "one\ntwo", bracketed: false))
        type("\u{7F}", input)
        XCTAssertTrue(reveal.shows(input.lineModeStatus))
        around.isConnected = false
        type("\r", input)
        XCTAssertTrue(reveal.shows(input.lineModeStatus))

        around.isConnected = true
        type("\r", input)
        XCTAssertFalse(reveal.shows(input.lineModeStatus))
        type("second", input)
        XCTAssertEqual(input.lineModeStatus.heldText, "second")
        XCTAssertFalse(reveal.shows(input.lineModeStatus), "the next line was shown without a request")
    }

    func testEveryEndOfTheHeldLineHidesTheNextOne() {
        let endings: [(name: String, end: (TerminalInputSession) -> Void)] = [
            ("Return with more text in one chunk", { $0.handleInput(Array("\rsecret".utf8)[...]) }),
            ("Escape", { $0.handleKey(.esc, lock: false) }),
            ("Control-C", { $0.handleInput([0x03]) }),
            ("Backspace", { $0.handleInput([0x7F]) }),
            ("a new session", { $0.reset() }),
        ]
        for ending in endings {
            let (input, _) = makeSession(forceLineMode: true)
            var reveal = HeldTextReveal()
            type("a", input)
            reveal.toggle(for: input.lineModeStatus)
            XCTAssertTrue(reveal.shows(input.lineModeStatus), ending.name)
            ending.end(input)
            XCTAssertFalse(reveal.shows(input.lineModeStatus), ending.name)
            type("secret", input)
            XCTAssertNotNil(input.lineModeStatus.heldText, ending.name)
            XCTAssertFalse(reveal.shows(input.lineModeStatus), ending.name)
        }
    }

    func testLeavingTheAppHidesTheHeldTextAndKeepsTheLine() {
        for phase in [ScenePhase.inactive, .background] {
            let (input, around) = makeSession(forceLineMode: true)
            var reveal = HeldTextReveal()
            type("secret", input)
            reveal.toggle(for: input.lineModeStatus)
            reveal.sceneChanged(to: .active)
            XCTAssertTrue(reveal.shows(input.lineModeStatus), "\(phase)")

            reveal.sceneChanged(to: phase)
            XCTAssertFalse(reveal.shows(input.lineModeStatus), "\(phase)")
            reveal.sceneChanged(to: .active)
            XCTAssertFalse(reveal.shows(input.lineModeStatus), "\(phase): coming back showed the text again")
            type("\r", input)
            XCTAssertEqual(around.sent, Array("secret\r".utf8), "\(phase)")
        }
    }

    func testLineLeftBySwitchingForceLineModeOffIsSentOrDiscardedOnlyOnRequest() {
        for sends in [true, false] {
            let (input, around) = makeSession(forceLineMode: true)
            type("uptime", input)
            XCTAssertFalse(input.hasLeftoverLine)
            around.settings.forceLineMode = false
            XCTAssertTrue(input.hasLeftoverLine)
            XCTAssertFalse(input.leftoverLineMessage.contains("uptime"), "the text was shown without a request")
            XCTAssertTrue(input.leftoverLineTextMessage.contains("uptime"))
            var reveal = HeldTextReveal()
            XCTAssertFalse(reveal.shows(input.leftoverLineStatus))
            reveal.toggle(for: input.leftoverLineStatus)
            XCTAssertTrue(reveal.shows(input.leftoverLineStatus))
            if sends { input.sendLeftoverLine() } else { input.discardLeftoverLine() }
            XCTAssertEqual(around.sent, sends ? Array("uptime".utf8) : [])
            XCTAssertFalse(input.state.isHoldingLine)

            around.settings.forceLineMode = true
            around.sent = []
            type("\r", input)
            XCTAssertEqual(around.sent, [0x0D], "the old text came back")
        }
    }

    func testLeftoverLineWaitsForAConnection() {
        let (input, around) = makeSession(forceLineMode: true)
        type("uptime", input)
        around.settings.forceLineMode = false
        around.isConnected = false
        XCTAssertFalse(input.hasLeftoverLine)
        input.sendLeftoverLine()
        input.discardLeftoverLine()
        XCTAssertTrue(input.state.isHoldingLine, "text was lost while nothing could be sent")
    }

    func testEveryViewOfASessionSharesItsInputUntilItEnds() {
        let viewModel = TerminalSessionViewModel(
            server: ServerProfile(name: "Test", hostname: "example.com", username: "root")
        )
        viewModel.input.handleKey(.ctrl, lock: true)
        XCTAssertEqual(viewModel.input.state.ctrlMode, .locked)
        viewModel.disconnect()
        XCTAssertEqual(viewModel.input.state, TerminalInputModifierState())
    }

    // MARK: Preview

    func testPreviewCountsLinesAndShowsWhatWouldBeHidden() {
        XCTAssertEqual(TerminalInputPreview.lineCount(of: []), 0)
        XCTAssertEqual(TerminalInputPreview.lineCount(of: Array("a".utf8)), 1)
        XCTAssertEqual(TerminalInputPreview.lineCount(of: Array("a\rb\r".utf8)), 2)
        XCTAssertEqual(TerminalInputPreview.lineCount(of: Array("a\r\nb".utf8)), 2)

        XCTAssertEqual(TerminalInputPreview.text(for: Array("a\r\nb\u{1B}c".utf8)), "a\u{21B5}\nb\u{2325}c")
        XCTAssertEqual(TerminalInputPreview.text(for: Array("a\u{202E}b".utf8)), "a\u{FFFD}b")
    }

    func testPreviewIsCutAndSaysSo() {
        let long = TerminalInputPreview.text(for: Array(String(repeating: "x", count: 5000).utf8))
        XCTAssertEqual(long, String(repeating: "x", count: TerminalInputPreview.characterLimit) + "\u{2026}")
        let tall = TerminalInputPreview.text(for: Array(String(repeating: "x\r", count: 50).utf8))
        XCTAssertEqual(tall, String(repeating: "x\u{21B5}\n", count: TerminalInputPreview.lineLimit) + "\u{2026}")
        let exact = TerminalInputPreview.text(for: Array(String(repeating: "x", count: 400).utf8))
        XCTAssertFalse(exact.hasSuffix("\u{2026}"))
    }
}

final class TerminalLinkTextTests: XCTestCase {
    private let target = "https://example.com/login"

    func testTextThatNamesAnotherAddressIsReported() {
        let texts = [
            "https://example.org/login", "http://example.com/login", "www.example.org", "example.org/login",
            "see https://example.org/login.", "(example.org)", "192.0.2.1", "example.org:8080",
            "https://example.org@example.com/login", "exa\u{200B}mple.org", "example\u{FF0E}org",
        ]
        for text in texts {
            XCTAssertTrue(TerminalLinkText.names(anotherAddressThan: target, in: text), text)
        }
    }

    func testTheSameAddressAndPlainWordsAreNotReported() {
        for text in [
            "https://example.com/login", "HTTPS://Example.COM/login/", "example.com/login", "<https://example.com/login>.",
            "documentation", "version 1.2", "log in...", "50% of 3.5 MB", "",
        ] {
            XCTAssertFalse(TerminalLinkText.names(anotherAddressThan: target, in: text), text)
        }
        XCTAssertFalse(
            TerminalLinkText.names(anotherAddressThan: "https://example.com/a_(b)", in: "https://example.com/a_(b)")
        )
    }
}

final class TerminalBellLimiterTests: XCTestCase {
    func testABurstRingsOnceAndALaterBellRingsAgain() {
        var limiter = TerminalBellLimiter()
        XCTAssertTrue(limiter.accepts(bellAt: 10))
        for step in 1...50 {
            XCTAssertFalse(limiter.accepts(bellAt: 10 + Double(step) * 0.1), "bell \(step) of the burst rang")
        }
        XCTAssertTrue(limiter.accepts(bellAt: 15.3))
    }
}
