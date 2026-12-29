import XCTest
import TerminalKit
@testable import Termex

final class TerminalInputTransformerTests: XCTestCase {
    func testCtrlCMapsToSIGINT() {
        var state = TerminalInputModifierState()
        state.activate(.ctrl)

        let output = TerminalInputTransformer.transform([UInt8(ascii: "c")][0...], state: &state)

        XCTAssertEqual(Array(output), [0x03])
        XCTAssertEqual(state.ctrlMode, .inactive)
        XCTAssertEqual(state.altMode, .inactive)
    }

    func testCtrlSpecialMappings() {
        let cases: [(UInt8, UInt8)] = [
            (UInt8(ascii: "["), 0x1B),
            (UInt8(ascii: "\\"), 0x1C),
            (UInt8(ascii: "]"), 0x1D),
            (UInt8(ascii: "^"), 0x1E),
            (UInt8(ascii: "_"), 0x1F),
            (0x20, 0x00),
            (UInt8(ascii: "@"), 0x00),
            (UInt8(ascii: "/"), 0x1F),
            (UInt8(ascii: "?"), 0x7F),
            (UInt8(ascii: "1"), UInt8(ascii: "1")),
            (UInt8(ascii: "2"), 0x00),
            (UInt8(ascii: "3"), 0x1B),
            (UInt8(ascii: "4"), 0x1C),
            (UInt8(ascii: "5"), 0x1D),
            (UInt8(ascii: "6"), 0x1E),
            (UInt8(ascii: "7"), 0x1F),
            (UInt8(ascii: "8"), 0x7F),
            (UInt8(ascii: "9"), UInt8(ascii: "9")),
        ]

        for (input, expected) in cases {
            var state = TerminalInputModifierState()
            state.activate(.ctrl)

            let output = TerminalInputTransformer.transform([input][0...], state: &state)

            XCTAssertEqual(Array(output), [expected], "input \(input)")
            XCTAssertEqual(state.ctrlMode, .inactive)
        }
    }

    func testAltPrefixesEscape() {
        var state = TerminalInputModifierState()
        state.activate(.alt)

        let output = TerminalInputTransformer.transform([UInt8(ascii: "x")][0...], state: &state)

        XCTAssertEqual(Array(output), [0x1B, UInt8(ascii: "x")])
        XCTAssertEqual(state.altMode, .inactive)
    }

    func testLockedCtrlPersistsAcrossUses() {
        var state = TerminalInputModifierState()
        state.activate(.ctrl, lock: true)

        let first = TerminalInputTransformer.transform([UInt8(ascii: "c")][0...], state: &state)
        let second = TerminalInputTransformer.transform([UInt8(ascii: "d")][0...], state: &state)

        XCTAssertEqual(Array(first), [0x03])
        XCTAssertEqual(Array(second), [0x04])
        XCTAssertEqual(state.ctrlMode, .locked)
    }

    func testArmedCtrlIsReleasedByAKeyWithoutACtrlForm() {
        var state = TerminalInputModifierState()
        state.activate(.ctrl)

        let output = TerminalInputTransformer.transform([0xC3, 0xA9][0...], state: &state)

        XCTAssertEqual(Array(output), [0xC3, 0xA9])
        XCTAssertEqual(state.ctrlMode, .inactive)
        let next = TerminalInputTransformer.transform([UInt8(ascii: "d")][0...], state: &state)
        XCTAssertEqual(Array(next), [UInt8(ascii: "d")], "Ctrl was applied to a later key")
    }

    func testAltStillPrefixesWhenCtrlCannotMapChunk() {
        var state = TerminalInputModifierState()
        state.activate(.ctrl)
        state.activate(.alt)

        let output = TerminalInputTransformer.transform([0xC3, 0xA9][0...], state: &state)

        XCTAssertEqual(Array(output), [0x1B, 0xC3, 0xA9])
        XCTAssertEqual(state.ctrlMode, .inactive)
        XCTAssertEqual(state.altMode, .inactive)
    }

    func testToggleAndLockTransitions() {
        var state = TerminalInputModifierState()

        state.activate(.ctrl)
        XCTAssertEqual(state.ctrlMode, .armed)

        state.activate(.ctrl, lock: true)
        XCTAssertEqual(state.ctrlMode, .locked)

        state.activate(.ctrl)
        XCTAssertEqual(state.ctrlMode, .inactive)
    }

    func testExtraKeyCtrlArmsNextTypedKeyPath() {
        var state = TerminalInputModifierState()

        XCTAssertNil(TerminalInputRouter.applyExtraKey(.ctrl, lock: false, state: &state))
        let output = TerminalInputRouter.applyTypedInput([UInt8(ascii: "c")][0...], state: &state)

        XCTAssertEqual(Array(output), [0x03])
        XCTAssertEqual(state.ctrlMode, .inactive)
    }

    func testExtraKeyAltArmsNextTypedKeyPath() {
        var state = TerminalInputModifierState()

        XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: false, state: &state))
        let output = TerminalInputRouter.applyTypedInput([UInt8(ascii: "f")][0...], state: &state)

        XCTAssertEqual(Array(output), [0x1B, UInt8(ascii: "f")])
        XCTAssertEqual(state.altMode, .inactive)
    }

    func testTypedInputUsesOnlyTheSelectedBytesAndReturnsZeroBasedOutput() {
        let bytes: [UInt8] = [0x7F, 0x61, 0x7F, 0x7F]
        for backspace in [false, true] {
            var state = TerminalInputModifierState()
            let settings = TerminalRuntimeSettings(deleteSendsBackspace: backspace)
            let output = TerminalInputRouter.applyTypedInput(bytes[1...2], state: &state, settings: settings)
            XCTAssertEqual(output.startIndex, 0)
            XCTAssertEqual(Array(output), [0x61, backspace ? 0x08 : 0x7F])
        }
    }

    func testDeleteCanSendBackspaceWhenRuntimeRequestsIt() {
        var state = TerminalInputModifierState()
        let output = TerminalInputRouter.applyTypedInput(
            [0x7F][0...],
            state: &state,
            settings: TerminalRuntimeSettings(deleteSendsBackspace: true)
        )

        XCTAssertEqual(Array(output), [0x08])
    }

    func testLineModeBuffersUntilEnter() {
        var state = TerminalInputModifierState()
        let settings = TerminalRuntimeSettings(forceLineMode: true)

        let first = TerminalInputRouter.applyTypedInput(ArraySlice(Array("ls".utf8)), state: &state, settings: settings)
        let second = TerminalInputRouter.applyTypedInput([0x0D][0...], state: &state, settings: settings)

        XCTAssertTrue(first.isEmpty)
        XCTAssertEqual(Array(second), Array("ls\r".utf8))
    }

    func testLineModeTypedChunkFlushesEveryCompleteLine() {
        var state = TerminalInputModifierState()
        let settings = TerminalRuntimeSettings(forceLineMode: true)

        let output = TerminalInputRouter.applyTypedInput(
            ArraySlice(Array("a\nb\n".utf8)),
            state: &state,
            settings: settings
        )

        XCTAssertEqual(Array(output), Array("a\nb\n".utf8))
    }

    func testLineModeInBandBracketedPasteJoinsPendingLineAndKeepsItsBracket() {
        var state = TerminalInputModifierState()
        let settings = TerminalRuntimeSettings(forceLineMode: true)
        let paste = [UInt8(0x1B)] + Array("[200~hello".utf8) + [0x1B] + Array("[201~".utf8)

        let typed = TerminalInputRouter.applyTypedInput(ArraySlice(Array("ab".utf8)), state: &state, settings: settings)
        let pasted = TerminalInputRouter.applyTypedInput(paste[...], state: &state, settings: settings)
        let enter = TerminalInputRouter.applyTypedInput([0x0D][0...], state: &state, settings: settings, bracketedPaste: true)

        XCTAssertTrue(typed.isEmpty)
        XCTAssertTrue(pasted.isEmpty, "paste must stay in the line buffer, not emit ESC bytes")
        XCTAssertEqual(
            Array(enter),
            Array("ab".utf8) + BracketedPaste.startSequence + Array("hello".utf8) + BracketedPaste.endSequence + [0x0D],
            "typed text raw, pasted text in one bracket, no lost text"
        )
    }

    func testLineModeInBandBracketedPasteAloneWaitsForEnter() {
        var state = TerminalInputModifierState()
        let settings = TerminalRuntimeSettings(forceLineMode: true)
        let paste = [UInt8(0x1B)] + Array("[200~hello".utf8) + [0x1B] + Array("[201~".utf8)

        let pasted = TerminalInputRouter.applyTypedInput(paste[...], state: &state, settings: settings)
        let enter = TerminalInputRouter.applyTypedInput([0x0D][0...], state: &state, settings: settings, bracketedPaste: true)

        XCTAssertTrue(pasted.isEmpty)
        XCTAssertEqual(Array(enter), BracketedPaste.startSequence + Array("hello".utf8) + BracketedPaste.endSequence + [0x0D])
    }

    func testLineModeKeySequencesNeverClearOrCorruptPendingLine() {
        let sequences: [[UInt8]] = [
            [0x1B, 0x5B, 0x41],                   // Up
            [0x1B, 0x4F, 0x42],                   // Down (application cursor)
            [0x1B, 0x5B, 0x31, 0x35, 0x7E],       // F5
            [0x1B, 0x5B, 0x31, 0x3B, 0x35, 0x43], // Ctrl-Right
        ]
        for sequence in sequences {
            var state = TerminalInputModifierState()
            let settings = TerminalRuntimeSettings(forceLineMode: true)

            _ = TerminalInputRouter.applyTypedInput(ArraySlice(Array("hello".utf8)), state: &state, settings: settings)
            let key = TerminalInputRouter.applyTypedInput(sequence[...], state: &state, settings: settings)
            let enter = TerminalInputRouter.applyTypedInput([0x0D][0...], state: &state, settings: settings)

            XCTAssertTrue(key.isEmpty, "\(sequence) must not reach the session in line mode")
            XCTAssertEqual(Array(enter), Array("hello\r".utf8), "\(sequence) corrupted the pending line")
        }
    }

    func testLineModeArrowAndEditingKeysPassThroughImmediatelyOnAnEmptyLine() {
        let sequences: [[UInt8]] = [
            [0x1B, 0x5B, 0x41],             // Up
            [0x1B, 0x4F, 0x42],             // Down (application cursor)
            [0x1B, 0x5B, 0x35, 0x7E],       // PageUp
            [0x1B, 0x5B, 0x31, 0x35, 0x7E], // F5
            [0x9B, 0x41],                   // C1 Up
        ]
        for sequence in sequences {
            var state = TerminalInputModifierState()
            XCTAssertEqual(typed(sequence, &state), sequence, "\(sequence) was not sent at once")
            XCTAssertFalse(state.isHoldingLine)
            XCTAssertFalse(state.droppedKeyWhileHoldingLine)
        }
    }

    func testLineModeToolbarArrowIsSentOnEmptyLineAndDroppedWithHintWhenTextPending() {
        var state = TerminalInputModifierState()
        XCTAssertEqual(toolbar(.up, &state), Array(ExtraKey.up.escapeSequence))

        _ = typed("ls", &state)
        XCTAssertTrue(toolbar(.up, &state).isEmpty)
        XCTAssertTrue(state.droppedKeyWhileHoldingLine)
        let status = ExtraKeyLineModeStatus(
            isEnabled: true, isHolding: state.isHoldingLine, droppedKeyHint: state.droppedKeyWhileHoldingLine
        )
        XCTAssertEqual(status.message, "Tab and arrow keys are ignored while line mode holds text")

        // The hint goes with the next input, and with the line once it is sent.
        _ = typed("x", &state)
        XCTAssertFalse(state.droppedKeyWhileHoldingLine)
        _ = toolbar(.left, &state)
        XCTAssertEqual(typed([0x0D], &state), Array("lsx\r".utf8))
        XCTAssertFalse(state.droppedKeyWhileHoldingLine)
    }

    func testLineModeKeyAfterTextInTheSameChunkIsDroppedButKeyBeforeItIsSent() {
        var state = TerminalInputModifierState()
        let up: [UInt8] = [0x1B, 0x5B, 0x41]
        XCTAssertEqual(typed(up + Array("a".utf8) + up, &state), up)
        XCTAssertTrue(state.droppedKeyWhileHoldingLine)
        XCTAssertEqual(typed([0x0D], &state), Array("a\r".utf8))
    }

    func testLineModeBareEscapeStillPassesThroughAndClearsLine() {
        var state = TerminalInputModifierState()
        let settings = TerminalRuntimeSettings(forceLineMode: true)

        _ = TerminalInputRouter.applyTypedInput(ArraySlice(Array("hello".utf8)), state: &state, settings: settings)
        let esc = TerminalInputRouter.applyTypedInput([0x1B][0...], state: &state, settings: settings)
        let enter = TerminalInputRouter.applyTypedInput([0x0D][0...], state: &state, settings: settings)

        XCTAssertEqual(Array(esc), [0x1B])
        XCTAssertEqual(Array(enter), [0x0D])
    }

    func testLineModeAltBracketAndAltOAreAltKeysThatJoinPendingLine() {
        // D43: not a key sequence (nothing follows in the chunk), so an Alt key that waits for Enter.
        for key in [UInt8(ascii: "["), UInt8(ascii: "O")] {
            var state = TerminalInputModifierState()
            let settings = TerminalRuntimeSettings(forceLineMode: true)
            _ = TerminalInputRouter.applyTypedInput(ArraySlice(Array("ls".utf8)), state: &state, settings: settings)
            let out = TerminalInputRouter.applyTypedInput([0x1B, key][0...], state: &state, settings: settings)
            XCTAssertTrue(out.isEmpty, "Alt+\(key) reached the remote before Enter")
            let enter = TerminalInputRouter.applyTypedInput([0x0D][0...], state: &state, settings: settings)
            XCTAssertEqual(Array(enter), Array("ls".utf8) + [0x1B, key, 0x0D])
        }
    }

    func testLineModeMalformedEscapePrefixIsNotSwallowedAsKeySequence() {
        // Alt armed plus text can look like ESC O ... / ESC [ ...; Enter must still flush the line.
        var state = TerminalInputModifierState()
        let settings = TerminalRuntimeSettings(forceLineMode: true)

        let out = TerminalInputRouter.applyTypedInput([0x1B, 0x4F, 0x0D][0...], state: &state, settings: settings)

        XCTAssertEqual(Array(out), [0x1B, 0x4F, 0x0D], "CR must not be eaten as an SS3 final byte")
    }

    func testLineModePassesControlCImmediatelyAndClearsBufferedLine() {
        var state = TerminalInputModifierState()
        let settings = TerminalRuntimeSettings(forceLineMode: true)

        _ = TerminalInputRouter.applyTypedInput(ArraySlice(Array("partial".utf8)), state: &state, settings: settings)
        let interrupt = TerminalInputRouter.applyTypedInput([0x03][0...], state: &state, settings: settings)
        let next = TerminalInputRouter.applyTypedInput(ArraySlice(Array("ls\n".utf8)), state: &state, settings: settings)

        XCTAssertEqual(Array(interrupt), [0x03])
        XCTAssertEqual(Array(next), Array("ls\n".utf8))
    }

    // MARK: Force Line Mode: pastes, key sequences and terminal replies

    private let lineMode = TerminalRuntimeSettings(forceLineMode: true)

    private func typed(
        _ bytes: [UInt8],
        _ state: inout TerminalInputModifierState,
        bracketedPaste: Bool = false
    ) -> [UInt8] {
        Array(TerminalInputRouter.applyTypedInput(
            bytes[...], state: &state, settings: lineMode, bracketedPaste: bracketedPaste
        ))
    }

    private func typed(_ text: String, _ state: inout TerminalInputModifierState) -> [UInt8] {
        typed(Array(text.utf8), &state)
    }

    /// Puts text into the held line, typed or as a paste.
    private func enter(_ text: String, pasted: Bool, _ state: inout TerminalInputModifierState) {
        if pasted {
            _ = TerminalInputRouter.applyPaste(TerminalPaste(text: text, bracketed: true), state: &state, settings: lineMode)
        } else {
            _ = typed(text, &state)
        }
    }

    private func bracket(_ text: String) -> [UInt8] {
        BracketedPaste.startSequence + Array(text.utf8) + BracketedPaste.endSequence
    }

    func testLineModeMultiLinePasteWaitsForEnterAndIsSentInOneBracket() {
        var state = TerminalInputModifierState()
        let pasted = TerminalInputRouter.applyPaste(
            TerminalPaste(text: "hello\nworld\r\n", bracketed: true), state: &state, settings: lineMode
        )
        XCTAssertTrue(pasted.isEmpty, "nothing pasted may reach the remote before Enter: \(Array(pasted))")
        XCTAssertEqual(typed([0x0D], &state, bracketedPaste: true), bracket("hello\rworld\r") + [0x0D])
        XCTAssertTrue(typed("x", &state).isEmpty, "pending line cleared after Enter")
        XCTAssertEqual(typed([0x0D], &state), Array("x\r".utf8))
    }

    func testLineModeMultiLinePasteUnbracketedIsSentAsTextOnEnter() {
        var state = TerminalInputModifierState()
        XCTAssertTrue(typed("echo ", &state).isEmpty)
        let pasted = TerminalInputRouter.applyPaste(
            TerminalPaste(text: "a\nb", bracketed: false), state: &state, settings: lineMode
        )
        XCTAssertTrue(pasted.isEmpty)
        XCTAssertEqual(typed([0x0D], &state), Array("echo a\rb\r".utf8))
    }

    func testLineModePasteFollowsTheBracketedPasteModeAtEnter() {
        for bracketedAtPaste in [false, true] {
            let inBand = BracketedPaste.startSequence + Array("a\rb".utf8) + BracketedPaste.endSequence
            for bracketedAtEnter in [false, true] {
                let expected = (bracketedAtEnter ? bracket("a\rb") : Array("a\rb".utf8)) + [0x0D]
                var pasted = TerminalInputModifierState()
                let mode = "bracketed at paste \(bracketedAtPaste), at Enter \(bracketedAtEnter)"
                let sentByPaste = TerminalInputRouter.applyPaste(
                    TerminalPaste(text: "a\nb", bracketed: bracketedAtPaste), state: &pasted, settings: lineMode
                )
                XCTAssertEqual(Array(sentByPaste), [], "the paste went out before Enter, \(mode)")
                XCTAssertEqual(typed([0x0D], &pasted, bracketedPaste: bracketedAtEnter), expected, mode)

                var arrivedAsInput = TerminalInputModifierState()
                let sentAsInput = typed(inBand, &arrivedAsInput, bracketedPaste: bracketedAtPaste)
                XCTAssertEqual(sentAsInput, [], "the paste in the input went out before Enter, \(mode)")
                XCTAssertEqual(typed([0x0D], &arrivedAsInput, bracketedPaste: bracketedAtEnter), expected, mode)
            }
        }
    }

    func testLineModePasteIsSanitisedAndEndMarkerUnforgeable() {
        var state = TerminalInputModifierState()
        _ = TerminalInputRouter.applyPaste(
            TerminalPaste(text: "ls\u{1B}[201~\nrm -rf ~\u{1B}OA", bracketed: true), state: &state, settings: lineMode
        )
        XCTAssertEqual(typed([0x0D], &state, bracketedPaste: true), bracket("ls\rrm -rf ~") + [0x0D])
    }

    func testLineModeTypedAroundPastesKeepsEachPasteBracketed() {
        var state = TerminalInputModifierState()
        _ = typed("a", &state)
        _ = TerminalInputRouter.applyPaste(TerminalPaste(text: "P", bracketed: true), state: &state, settings: lineMode)
        _ = TerminalInputRouter.applyPaste(TerminalPaste(text: "Q", bracketed: true), state: &state, settings: lineMode)
        _ = typed("b", &state)
        _ = TerminalInputRouter.applyPaste(TerminalPaste(text: "R", bracketed: true), state: &state, settings: lineMode)
        XCTAssertEqual(typed([0x0D], &state, bracketedPaste: true), Array("a".utf8) + bracket("PQ") + Array("b".utf8) + bracket("R") + [0x0D])
    }

    func testLineModeBackspaceEditsPastedTextToo() {
        var state = TerminalInputModifierState()
        _ = TerminalInputRouter.applyPaste(TerminalPaste(text: "ab", bracketed: true), state: &state, settings: lineMode)
        _ = typed([0x7F], &state)
        _ = typed([0x7F], &state)
        _ = typed([0x7F], &state)
        _ = typed("c", &state)
        XCTAssertEqual(
            typed([0x0D], &state, bracketedPaste: true), Array("c\r".utf8), "an emptied paste leaves no empty bracket"
        )
    }

    func testOutsideLineModePasteIsSentAtOnce() {
        var state = TerminalInputModifierState()
        let out = TerminalInputRouter.applyPaste(
            TerminalPaste(text: "a\u{1B}[201~\nb", bracketed: true), state: &state, settings: TerminalRuntimeSettings()
        )
        XCTAssertEqual(Array(out), bracket("a\rb"))
        let plain = TerminalInputRouter.applyPaste(
            TerminalPaste(text: "a\nb", bracketed: false), state: &state, settings: TerminalRuntimeSettings()
        )
        XCTAssertEqual(Array(plain), Array("a\rb".utf8))
    }

    func testToolbarModifiersLeaveAPasteAloneAndWaitForTheNextKey() {
        for lock in [false, true] {
            let mode: TerminalModifierMode = lock ? .locked : .armed

            var alt = TerminalInputModifierState()
            alt.activate(.alt, lock: lock)
            let bracketed = TerminalInputRouter.applyPaste(
                TerminalPaste(text: "one two", bracketed: true), state: &alt, settings: TerminalRuntimeSettings()
            )
            XCTAssertEqual(Array(bracketed), bracket("one two"))
            XCTAssertEqual(alt.altMode, mode)

            var ctrl = TerminalInputModifierState()
            ctrl.activate(.ctrl, lock: lock)
            let single = TerminalInputRouter.applyPaste(
                TerminalPaste(text: "c", bracketed: false), state: &ctrl, settings: TerminalRuntimeSettings()
            )
            XCTAssertEqual(Array(single), [UInt8(ascii: "c")])
            XCTAssertEqual(ctrl.ctrlMode, mode)
        }
    }

    func testLineModeAltArmedKeySequencesAreDroppedAndKeepPendingLine() {
        let keys: [[UInt8]] = [
            [0x1B, 0x5B, 0x41],                         // Up
            [0x1B, 0x4F, 0x41],                         // Up (application)
            [0x1B, 0x5B, 0x31, 0x3B, 0x33, 0x41],       // Alt+Up encoded by xterm modifiers
            [0x1B, 0x5B, 0x48], [0x1B, 0x4F, 0x46],     // Home, End (application)
            [0x1B, 0x5B, 0x35, 0x7E], [0x1B, 0x5B, 0x36, 0x7E], // PageUp, PageDown
            [0x1B, 0x4F, 0x50], [0x1B, 0x4F, 0x53],     // F1, F4
            [0x1B, 0x5B, 0x31, 0x3B, 0x32, 0x50],       // Shift+F1
            [0x1B, 0x5B, 0x32, 0x34, 0x7E],             // F12
            [0x1B, 0x5B, 0x32, 0x34, 0x3B, 0x35, 0x7E], // Ctrl+F12
        ]
        for key in keys {
            // Toolbar Alt armed, then the hardware key: the transformer adds the ESC prefix.
            var state = TerminalInputModifierState()
            _ = typed("hello", &state)
            XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: false, state: &state))
            XCTAssertTrue(typed(key, &state).isEmpty, "Alt+\(key) leaked")
            XCTAssertEqual(typed([0x0D], &state), Array("hello\r".utf8), "Alt+\(key) lost the pending line")

            // The same key with the ESC prefix already in the bytes.
            var raw = TerminalInputModifierState()
            _ = typed("hello", &raw)
            XCTAssertTrue(typed([0x1B] + key, &raw).isEmpty, "ESC+\(key) leaked")
            XCTAssertEqual(typed([0x0D], &raw), Array("hello\r".utf8), "ESC+\(key) lost the pending line")

            // And plain.
            var plain = TerminalInputModifierState()
            _ = typed("hello", &plain)
            XCTAssertTrue(typed(key, &plain).isEmpty, "\(key) leaked")
            XCTAssertEqual(typed([0x0D], &plain), Array("hello\r".utf8), "\(key) lost the pending line")
        }
    }

    func testLineModeTerminalRepliesAreForwardedAtOnceAndKeepPendingLine() {
        let replies: [[UInt8]] = [
            Array("\u{1B}[24;80R".utf8),           // cursor position report
            Array("\u{1B}[1;2R".utf8),             // CPR on row 1 (not modified F3; SwiftTerm sends F3 as SS3 R)
            Array("\u{1B}[?65;1;9c".utf8),         // primary device attributes
            Array("\u{1B}[>0;276;0c".utf8),        // secondary device attributes
            Array("\u{1B}[0n".utf8),               // status report
            Array("\u{1B}[?2004;1$y".utf8),        // DECRQM reply
            Array("\u{1B}[I".utf8),                // focus in
            Array("\u{1B}]11;rgb:0000/0000/0000\u{1B}\\".utf8), // OSC reply, ST
            Array("\u{1B}]10;rgb:ffff/ffff/ffff\u{07}".utf8),     // OSC reply, BEL
            Array("\u{1B}P1$r0m\u{1B}\\".utf8),   // DCS DECRQSS reply
        ]
        for reply in replies {
            var state = TerminalInputModifierState()
            _ = typed("hello", &state)
            XCTAssertEqual(typed(reply, &state), reply, "reply \(reply) must go out unchanged at once")
            XCTAssertEqual(typed([0x0D], &state), Array("hello\r".utf8), "reply \(reply) touched the pending line")
        }
    }

    func testLineModeAltPrintableJoinsPendingLineAndLoneEscapeKeepsItsRule() {
        // D43: toolbar Alt armed, then a hardware printable key: one Alt key that joins the line.
        var state = TerminalInputModifierState()
        _ = typed("hello", &state)
        XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: false, state: &state))
        XCTAssertTrue(typed("b", &state).isEmpty, "Alt+b reached the remote before Enter")
        XCTAssertEqual(state.altMode, .inactive)
        XCTAssertEqual(typed([0x0D], &state), Array("hello".utf8) + [0x1B] + Array("b\r".utf8))

        // A lone ESC (nothing after it in the chunk) still clears the line and is sent at once.
        var lone = TerminalInputModifierState()
        _ = typed("hello", &lone)
        XCTAssertEqual(typed([0x1B], &lone), [0x1B])
        XCTAssertEqual(typed([0x0D], &lone), [0x0D])
    }

    // MARK: Force Line Mode: Alt keys (D43)

    func testLineModeHardwareAltPrintableJoinsPendingLine() {
        // Alt+Hyphen and Alt+e-acute from a hardware keyboard arrive as ESC plus the character.
        for key in [[UInt8(ascii: "-")], Array("é".utf8)] {
            var state = TerminalInputModifierState()
            XCTAssertTrue(typed("hello", &state).isEmpty)
            XCTAssertTrue(typed([0x1B] + key, &state).isEmpty, "Alt+\(key) reached the remote before Enter")
            XCTAssertEqual(typed([0x0D], &state), Array("hello".utf8) + [0x1B] + key + [0x0D])
        }
    }

    func testLineModeToolbarArmedAltThenToolbarHyphenJoinsPendingLine() {
        var state = TerminalInputModifierState()
        XCTAssertTrue(typed("hello", &state).isEmpty)
        XCTAssertTrue(toolbar(.alt, &state).isEmpty)
        XCTAssertTrue(toolbar(.dash, &state).isEmpty, "toolbar Alt+Hyphen reached the remote before Enter")
        XCTAssertEqual(state.altMode, .inactive)
        XCTAssertEqual(typed([0x0D], &state), Array("hello".utf8) + [0x1B, 0x2D, 0x0D])
    }

    func testLineModeToolbarLockedAltThenToolbarHyphenJoinsPendingLine() {
        // Unlocked again before Enter: one send holding the line, the Alt key and CR.
        var unlocked = TerminalInputModifierState()
        XCTAssertTrue(typed("hello", &unlocked).isEmpty)
        XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: true, state: &unlocked, settings: lineMode))
        XCTAssertTrue(toolbar(.dash, &unlocked).isEmpty, "locked Alt+Hyphen reached the remote before Enter")
        XCTAssertEqual(unlocked.altMode, .locked)
        XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: true, state: &unlocked, settings: lineMode))
        XCTAssertEqual(unlocked.altMode, .inactive)
        XCTAssertEqual(typed([0x0D], &unlocked), Array("hello".utf8) + [0x1B, 0x2D, 0x0D])

        // Still locked at Enter: Enter is Alt+Enter (ESC CR), which sends the line first, then itself.
        var locked = TerminalInputModifierState()
        XCTAssertTrue(typed("hello", &locked).isEmpty)
        XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: true, state: &locked, settings: lineMode))
        XCTAssertTrue(toolbar(.dash, &locked).isEmpty, "locked Alt+Hyphen reached the remote before Enter")
        XCTAssertEqual(typed([0x0D], &locked), Array("hello".utf8) + [0x1B, 0x2D, 0x1B, 0x0D])
        XCTAssertEqual(locked.altMode, .locked)
        XCTAssertEqual(typed([0x0D], &locked), [0x1B, 0x0D], "the line was sent twice")
    }

    func testLineModeBackspaceDeletesWholeAltKey() {
        for key in [[UInt8(ascii: "-")], Array("é".utf8)] {
            var state = TerminalInputModifierState()
            _ = typed("hello", &state)
            _ = typed([0x1B] + key, &state)
            XCTAssertTrue(typed([0x7F], &state).isEmpty)
            XCTAssertEqual(typed([0x0D], &state), Array("hello\r".utf8), "Backspace left half an Alt key")
        }
    }

    func testLineModeAltControlKeysJoinPendingLineOrAreSentAtOnceOnEmptyLine() {
        // D46: ESC plus a control byte other than CR/LF, DEL or BS (Alt+Tab, Alt+Ctrl+C, Alt+Esc) would
        // send ESC before Enter while text is pending, so it joins the line as one key; Backspace deletes
        // it whole. With nothing pending it keeps its rule and is sent at once.
        for key in [[UInt8(0x1B), 0x09], [0x1B, 0x03], [0x1B, 0x1B]] {
            var state = TerminalInputModifierState()
            _ = typed("hello", &state)
            XCTAssertTrue(typed(key, &state).isEmpty, "\(key) reached the remote before Enter")
            XCTAssertEqual(typed([0x0D], &state), Array("hello".utf8) + key + [0x0D])

            var deleted = TerminalInputModifierState()
            _ = typed("hello", &deleted)
            _ = typed(key, &deleted)
            XCTAssertTrue(typed([0x7F], &deleted).isEmpty)
            XCTAssertEqual(typed([0x0D], &deleted), Array("hello\r".utf8), "Backspace left part of \(key)")

            var empty = TerminalInputModifierState()
            XCTAssertEqual(typed(key, &empty), key)
            XCTAssertEqual(typed([0x0D], &empty), [0x0D])
        }
    }

    // MARK: Force Line Mode: Alt-prefixed chunks (D46)

    func testLineModeLockedToolbarAltBackspaceActsAsBackspace() {
        // Check finding 1: hello, lock toolbar Alt, Hyphen, then keyboard Backspace (ESC DEL, or ESC BS
        // with Delete sends Backspace). It deletes the Alt key; nothing is sent and hello is kept.
        let settingsList = [lineMode, TerminalRuntimeSettings(deleteSendsBackspace: true, forceLineMode: true)]
        for settings in settingsList {
            var state = TerminalInputModifierState()
            func key(_ bytes: [UInt8]) -> [UInt8] {
                Array(TerminalInputRouter.applyTypedInput(bytes[...], state: &state, settings: settings))
            }
            XCTAssertTrue(key(Array("hello".utf8)).isEmpty)
            XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: true, state: &state, settings: settings))
            XCTAssertTrue(toolbar(.dash, &state, settings: settings).isEmpty)
            XCTAssertTrue(key([0x7F]).isEmpty, "locked Alt+Backspace sent bytes before Enter")
            XCTAssertEqual(state.altMode, .locked)
            XCTAssertTrue(key([0x7F]).isEmpty, "locked Alt+Backspace sent bytes before Enter")
            XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: true, state: &state, settings: settings))
            XCTAssertEqual(key([0x0D]), Array("hell\r".utf8), "locked Alt+Backspace did not act as Backspace")
        }
    }

    func testLineModeAltBackspaceActsAsBackspace() {
        // Armed toolbar Alt and hardware Alt+Backspace (ESC DEL and ESC BS) alike.
        for chunk in [[UInt8(0x1B), 0x7F], [0x1B, 0x08]] {
            var hardware = TerminalInputModifierState()
            _ = typed("hello", &hardware)
            XCTAssertTrue(typed(chunk, &hardware).isEmpty, "\(chunk) sent bytes before Enter")
            XCTAssertEqual(typed([0x0D], &hardware), Array("hell\r".utf8))
        }
        var armed = TerminalInputModifierState()
        _ = typed("hello", &armed)
        XCTAssertTrue(toolbar(.alt, &armed).isEmpty)
        XCTAssertTrue(typed([0x7F], &armed).isEmpty, "armed Alt+Backspace sent bytes before Enter")
        XCTAssertEqual(armed.altMode, .inactive)
        XCTAssertEqual(typed([0x0D], &armed), Array("hell\r".utf8))

        // On an empty line it is sent at once, like bare Backspace.
        var empty = TerminalInputModifierState()
        XCTAssertEqual(typed([0x1B, 0x7F], &empty), [0x1B, 0x7F])
        XCTAssertEqual(typed([0x0D], &empty), [0x0D])
    }

    func testLineModeBackspaceEditsARecalledCommandOnceNoTextIsHeld() {
        var state = TerminalInputModifierState()
        let up: [UInt8] = [0x1B, 0x5B, 0x41]
        XCTAssertEqual(typed(up, &state), up)
        XCTAssertEqual(typed([0x7F], &state), [0x7F])
        XCTAssertEqual(typed([0x08], &state), [0x08])
        XCTAssertTrue(typed("ab", &state).isEmpty)
        XCTAssertTrue(typed([0x7F], &state).isEmpty, "Backspace edits the held text first")
        XCTAssertEqual(typed([0x0D], &state), Array("a\r".utf8))
    }

    func testLineModeKeepsTheLineWhenEnterFindsNoConnection() {
        let enters: [[UInt8]] = [[0x0D], [0x0A], [0x1B, 0x0D], [0x1B, 0x4F, 0x4D], Array("\u{1B}[13u".utf8)]
        for enter in enters {
            var state = TerminalInputModifierState()
            _ = typed("ls", &state)
            let offline = TerminalInputRouter.applyTypedInput(enter[...], state: &state, settings: lineMode, canSubmit: false)
            XCTAssertTrue(offline.isEmpty, "\(enter) let go of the line")
            XCTAssertTrue(state.keptLineWhileDisconnected)
            XCTAssertFalse(state.takeEncodedEnterSubmission(), "\(enter) was reported as a submission")

            XCTAssertEqual(typed(enter, &state), Array("ls".utf8) + enter)
            XCTAssertFalse(state.keptLineWhileDisconnected)
        }
    }

    func testLineModeKeepsLinesApartWhenAChunkFindsNoConnection() {
        var state = TerminalInputModifierState()
        let offline = TerminalInputRouter.applyTypedInput(
            Array("a\rb\r".utf8)[...], state: &state, settings: lineMode, canSubmit: false
        )
        XCTAssertTrue(offline.isEmpty)
        XCTAssertEqual(typed([0x0D], &state), Array("a\rb\r".utf8))
    }

    func testLineModeMetaOptionKeyWithToolbarAltCollapsesToOneAltKey() {
        // Check finding 2: hardware Option+Hyphen in legacy Meta mode (ESC -) with the toolbar Alt armed
        // or locked arrives as ESC ESC -. It is the Alt key ESC - and joins the line.
        for lock in [false, true] {
            var state = TerminalInputModifierState()
            _ = typed("hello", &state)
            XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: lock, state: &state, settings: lineMode))
            XCTAssertTrue(typed([0x1B, 0x2D], &state).isEmpty, "Alt+Meta Hyphen (lock \(lock)) sent bytes before Enter")
            if lock {
                XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: true, state: &state, settings: lineMode))
            }
            XCTAssertEqual(state.altMode, .inactive)
            XCTAssertEqual(typed([0x0D], &state), Array("hello".utf8) + [0x1B, 0x2D, 0x0D])

            var deleted = TerminalInputModifierState()
            _ = typed("hello", &deleted)
            XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: lock, state: &deleted, settings: lineMode))
            _ = typed([0x1B, 0x2D], &deleted)
            if lock {
                XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: true, state: &deleted, settings: lineMode))
            }
            XCTAssertTrue(typed([0x7F], &deleted).isEmpty)
            XCTAssertEqual(typed([0x0D], &deleted), Array("hello\r".utf8), "Backspace left part of the Alt key")
        }
        // Any number of repeated prefixes collapse to one; a prefixed key sequence is still dropped.
        var state = TerminalInputModifierState()
        _ = typed("hello", &state)
        XCTAssertTrue(typed([0x1B, 0x1B, 0x1B, 0x2D], &state).isEmpty)
        XCTAssertTrue(typed([0x1B, 0x1B, 0x1B, 0x5B, 0x41], &state).isEmpty, "a prefixed arrow reached the remote")
        XCTAssertEqual(typed([0x0D], &state), Array("hello".utf8) + [0x1B, 0x2D, 0x0D])
    }

    func testLineModeLoneEscapeChunkKeepsItsRule() {
        // D46: only a chunk that is exactly one lone ESC is sent at once and clears the line.
        var state = TerminalInputModifierState()
        _ = typed("hello", &state)
        XCTAssertEqual(typed([0x1B], &state), [0x1B])
        XCTAssertEqual(typed([0x0D], &state), [0x0D])
        XCTAssertEqual(toolbar(.esc, &state), [0x1B])
    }

    func testLineModeAltArmedInBandPasteIsBufferedNotForwarded() {
        // Toolbar Alt armed while a paste arrives as input bytes (a view without a paste handler).
        var state = TerminalInputModifierState()
        XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: false, state: &state))
        let paste = BracketedPaste.startSequence + Array("hi\n".utf8) + BracketedPaste.endSequence
        XCTAssertTrue(typed(paste, &state).isEmpty, "an Alt-prefixed paste marker must not reach the remote")
        XCTAssertEqual(typed([0x0D], &state, bracketedPaste: true), bracket("hi\n") + [0x0D])
    }

    // MARK: Encoded Enter keys, 8-bit replies and armed modifiers

    func testLineModeEncodedEnterKeysSendPendingLineThenTheKey() {
        let enters: [[UInt8]] = [
            [0x1B, 0x4F, 0x4D],                                   // keypad Enter (DECKPAM)
            [0x1B, 0x1B, 0x4F, 0x4D],                             // Alt + keypad Enter
            Array("\u{1B}[13u".utf8),                             // kitty Enter
            Array("\u{1B}[13;2u".utf8),                           // kitty Shift+Enter
            Array("\u{1B}[13;1:1u".utf8),                         // kitty Enter, press event
            Array("\u{1B}[57414u".utf8),                          // kitty keypad Enter
        ]
        for enter in enters {
            var state = TerminalInputModifierState()
            _ = typed("ls ", &state)
            _ = TerminalInputRouter.applyPaste(TerminalPaste(text: "-la", bracketed: true), state: &state, settings: lineMode)
            XCTAssertEqual(typed(enter, &state, bracketedPaste: true), Array("ls ".utf8) + bracket("-la") + enter, "\(enter)")
            XCTAssertTrue(typed("x", &state).isEmpty)
            XCTAssertEqual(typed([0x0D], &state), Array("x\r".utf8), "\(enter) left the line dirty")
        }
    }

    func testLineModeKittyPrintableReportIsStillForwardedAsIs() {
        var state = TerminalInputModifierState()
        _ = typed("hello", &state)
        XCTAssertEqual(typed(Array("\u{1B}[97u".utf8), &state), Array("\u{1B}[97u".utf8))
        XCTAssertEqual(typed([0x0D], &state), Array("hello\r".utf8))
    }

    func testLineModeEightBitRepliesAreForwardedAndKeepPendingLine() {
        let replies: [[UInt8]] = [
            [0x9B] + Array("24;80R".utf8),                        // C1 CPR
            [0x9B] + Array("?65;1c".utf8),                        // C1 DA
            [0x9D] + Array("11;rgb:0000/0000/0000".utf8) + [0x9C], // C1 OSC ... C1 ST
            [0x9D] + Array("10;rgb:ffff/ffff/ffff".utf8) + [0x07], // C1 OSC ... BEL
            [0x90] + Array("1$r0m".utf8) + [0x9C],                 // C1 DCS ... C1 ST
        ]
        for reply in replies {
            var state = TerminalInputModifierState()
            _ = typed("hello", &state)
            XCTAssertEqual(typed(reply, &state), reply, "\(reply) not forwarded at once")
            XCTAssertEqual(typed([0x0D], &state), Array("hello\r".utf8), "\(reply) touched the pending line")
        }
    }

    func testLineModeEightBitKeyIsDroppedLikeItsSevenBitForm() {
        var state = TerminalInputModifierState()
        _ = typed("hello", &state)
        XCTAssertTrue(typed([0x8F, 0x41], &state).isEmpty, "C1 SS3 Up")
        XCTAssertTrue(typed([0x9B, 0x42], &state).isEmpty, "C1 CSI Down")
        XCTAssertEqual(typed([0x0D], &state), Array("hello\r".utf8))
    }

    func testLineModeUTF8ContinuationBytesAreNeverC1() {
        // U+015B is C5 9B: its continuation byte equals C1 CSI and must stay text.
        var state = TerminalInputModifierState()
        XCTAssertTrue(typed("\u{015B}1;2R", &state).isEmpty)
        XCTAssertTrue(typed("\u{015B}", &state).isEmpty)
        XCTAssertEqual(typed([0x0D], &state), Array("\u{015B}1;2R\u{015B}\r".utf8))
    }

    func testArmedModifiersSkipTerminalRepliesInEveryMode() {
        let replies: [[UInt8]] = [
            Array("\u{1B}[24;80R".utf8), Array("\u{1B}[?65;1c".utf8), Array("\u{1B}[0n".utf8),
            Array("\u{1B}]11;rgb:0000/0000/0000\u{07}".utf8), [0x9B] + Array("1;1R".utf8),
        ]
        for settings in [TerminalRuntimeSettings(), lineMode] {
            for reply in replies {
                var state = TerminalInputModifierState()
                XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: false, state: &state))
                let out = TerminalInputRouter.applyTypedInput(reply[...], state: &state, settings: settings)
                XCTAssertEqual(Array(out), reply, "Alt touched \(reply)")
                XCTAssertEqual(state.altMode, .armed, "\(reply) consumed Alt")
                let next = TerminalInputRouter.applyTypedInput([UInt8(ascii: "x")][...], state: &state, settings: settings)
                if settings.forceLineMode {
                    // D43: Alt+x is one key that joins the pending line.
                    XCTAssertTrue(next.isEmpty, "Alt+x reached the remote before Enter")
                    let enter = TerminalInputRouter.applyTypedInput([0x0D][...], state: &state, settings: settings)
                    XCTAssertEqual(Array(enter), [0x1B, UInt8(ascii: "x"), 0x0D], "Alt still applies to the next key")
                } else {
                    XCTAssertEqual(Array(next), [0x1B, UInt8(ascii: "x")], "Alt still applies to the next key")
                }
            }
        }
        // A key sequence still takes the armed Alt.
        var state = TerminalInputModifierState()
        XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: false, state: &state))
        let up = TerminalInputRouter.applyTypedInput([0x1B, 0x5B, 0x41][...], state: &state, settings: TerminalRuntimeSettings())
        XCTAssertEqual(Array(up), Array("\u{1B}[1;3A".utf8))
        XCTAssertEqual(state.altMode, .inactive)
    }

    func testLineModeBackspaceDeletesWholeUTF8Character() {
        var state = TerminalInputModifierState()
        _ = typed("a\u{E9}", &state)   // é is C3 A9
        _ = typed([0x7F], &state)
        XCTAssertEqual(typed([0x0D], &state), Array("a\r".utf8), "half a character reached the remote")

        _ = TerminalInputRouter.applyPaste(TerminalPaste(text: "x\u{1F600}", bracketed: true), state: &state, settings: lineMode)
        _ = typed([0x7F], &state)
        XCTAssertEqual(typed([0x0D], &state, bracketedPaste: true), bracket("x") + [0x0D])
    }

    func testLineModeBackspaceDeletesWholeVisibleCharacters() {
        let characters = [
            "\u{2764}\u{FE0F}",             // heart with a variation selector
            "\u{1F1EC}\u{1F1E7}",           // flag
            "e\u{301}",                     // letter with a combining accent
            "\u{0E17}\u{0E35}\u{0E48}",     // Thai syllable with a vowel and a tone mark
            "\u{1F469}\u{200D}\u{1F4BB}",   // joined emoji
        ]
        for character in characters {
            var plain = TerminalInputModifierState()
            _ = typed("ab" + character, &plain)
            XCTAssertTrue(typed([0x7F], &plain).isEmpty)
            XCTAssertEqual(typed([0x0D], &plain), Array("ab\r".utf8), "part of \(character) stayed in the line")

            var alt = TerminalInputModifierState()
            _ = typed("ab", &alt)
            _ = typed([0x1B] + Array(character.utf8), &alt)
            _ = typed([0x7F], &alt)
            XCTAssertEqual(typed([0x0D], &alt), Array("ab\r".utf8), "part of Alt+\(character) stayed in the line")
        }

        // Bytes that are no text lose one byte, and the text before them stays.
        var broken = TerminalInputModifierState()
        _ = typed(Array("ab".utf8) + [0xFF], &broken)
        _ = typed([0x7F], &broken)
        XCTAssertEqual(typed([0x0D], &broken), Array("ab\r".utf8))
    }

    func testLineModeBackspaceDeletesWholeCharactersSplitBetweenTypedAndPastedText() {
        // The text before the split, the text after it, and the number of characters in both.
        let splits = [
            ("abe", "\u{301}", 3),                                      // letter, then its accent
            ("ab\u{1F1EC}", "\u{1F1E7}", 3),                            // the halves of one flag
            ("a\u{1F1EC}", "\u{1F1E7}\u{1F1EB}\u{1F1F7}", 3),           // two flags, split inside the first
            ("ab\u{1F469}\u{200D}", "\u{1F4BB}", 3),                    // joined emoji
            ("ab\u{0E17}", "\u{0E35}\u{0E48}", 3),                      // Thai vowel and tone mark
            ("abe", "\u{301}c", 4),                                     // a character after the split one
        ]
        for (first, second, count) in splits {
            for pastesFirst in [false, true] {
                var single = TerminalInputModifierState()
                _ = typed(first + second, &single)
                var split = TerminalInputModifierState()
                enter(first, pasted: pastesFirst, &split)
                enter(second, pasted: !pastesFirst, &split)

                for step in 1...count {
                    XCTAssertTrue(typed([0x7F], &single).isEmpty)
                    XCTAssertTrue(typed([0x7F], &split).isEmpty)
                    XCTAssertEqual(
                        split.heldBytes, single.heldBytes,
                        "Backspace \(step) in \(first)|\(second), first part pasted: \(pastesFirst)"
                    )
                }
                XCTAssertFalse(split.isHoldingLine, "\(first)|\(second) left an empty run")
            }
        }
    }

    func testLineModeBackspaceAcrossTypedAndPastedTextKeepsTheOtherBrackets() {
        // An accent typed after a paste takes its letter out of the paste; the rest stays bracketed.
        var pasted = TerminalInputModifierState()
        enter("abe", pasted: true, &pasted)
        enter("\u{301}", pasted: false, &pasted)
        _ = typed([0x7F], &pasted)
        _ = typed("c", &pasted)
        XCTAssertEqual(typed([0x0D], &pasted, bracketedPaste: true), bracket("ab") + Array("c\r".utf8))

        // One character over three runs. The runs that it empties send no bracket.
        var three = TerminalInputModifierState()
        enter("x", pasted: true, &three)
        enter("e", pasted: false, &three)
        enter("\u{301}", pasted: true, &three)
        enter("\u{302}", pasted: false, &three)
        _ = typed([0x7F], &three)
        XCTAssertEqual(typed([0x0D], &three, bracketedPaste: true), bracket("x") + [0x0D])

        // An Alt key goes whole with the accent that was pasted after it.
        var alt = TerminalInputModifierState()
        _ = typed("ab", &alt)
        _ = typed([0x1B] + Array("e".utf8), &alt)
        enter("\u{301}", pasted: true, &alt)
        _ = typed([0x7F], &alt)
        XCTAssertEqual(typed([0x0D], &alt, bracketedPaste: true), Array("ab\r".utf8))

        // A character pasted after Alt+Esc does not take that key with it.
        var altEscape = TerminalInputModifierState()
        _ = typed("ab", &altEscape)
        _ = typed([0x1B, 0x1B], &altEscape)
        enter("c", pasted: true, &altEscape)
        _ = typed([0x7F], &altEscape)
        XCTAssertEqual(typed([0x0D], &altEscape), Array("ab".utf8) + [0x1B, 0x1B, 0x0D])

        // Nor does a letter typed after Alt+Esc, alone or with a pasted accent. An Alt key after it goes whole,
        // and so does Alt+Esc itself.
        for (key, accent) in [("e", ""), ("e", "\u{301}"), ("\u{1B}e", ""), ("\u{1B}e", "\u{301}")] {
            var state = TerminalInputModifierState()
            _ = typed("ab", &state)
            _ = typed([0x1B, 0x1B], &state)
            _ = typed(key, &state)
            enter(accent, pasted: true, &state)
            _ = typed([0x7F], &state)
            XCTAssertEqual(state.heldBytes, Array("ab".utf8) + [0x1B, 0x1B])
            _ = typed([0x7F], &state)
            XCTAssertEqual(state.heldBytes, Array("ab".utf8))
        }

        // Bytes that are no text do not keep a character after them from going whole, and stay themselves.
        var broken = TerminalInputModifierState()
        enter("a", pasted: true, &broken)
        _ = typed([0xFF], &broken)
        enter("e", pasted: true, &broken)
        enter("\u{301}", pasted: false, &broken)
        _ = typed([0x7F], &broken)
        XCTAssertEqual(broken.heldBytes, Array("a".utf8) + [0xFF])
        _ = typed([0x7F], &broken)
        XCTAssertEqual(typed([0x0D], &broken, bracketedPaste: true), bracket("a") + [0x0D])
    }

    func testLineModeEightBitStringReplyKeepsUTF8PayloadWhole() {
        // 0x9C is also a UTF-8 continuation byte (U+011C is C4 9C): it must not end a C1 OSC early.
        let reply: [UInt8] = [0x9D] + Array("2;\u{011C}".utf8) + [0x07]
        var state = TerminalInputModifierState()
        _ = typed("hello", &state)
        XCTAssertEqual(typed(reply, &state), reply)
        XCTAssertEqual(typed([0x0D], &state), Array("hello\r".utf8))
    }

    // MARK: Kitty Enter events

    func testLineModeKittyEnterReleaseIsForwardedAndKeepsTextTypedAfterThePress() {
        for code in ["13", "57414"] {
            var state = TerminalInputModifierState()
            _ = typed("ls", &state)
            let press = Array("\u{1B}[\(code);1:1u".utf8)
            let release = Array("\u{1B}[\(code);1:3u".utf8)
            XCTAssertEqual(typed(press, &state), Array("ls".utf8) + press)
            XCTAssertTrue(state.takeEncodedEnterSubmission(), "a press that sent the line is a submission")
            XCTAssertTrue(typed("x", &state).isEmpty)
            XCTAssertEqual(typed(release, &state), release, "release \(code) must go out unchanged, line untouched")
            XCTAssertFalse(state.takeEncodedEnterSubmission(), "a release is not a submission")
            XCTAssertEqual(typed([0x0D], &state), Array("x\r".utf8), "release \(code) flushed the pending line")
        }
    }

    func testLineModeKittyEnterRepeatIsDroppedAndKeepsPendingLine() {
        for repeatEvent in ["\u{1B}[13;1:2u", "\u{1B}[57414;5:2u", "\u{1B}\u{1B}[13;1:2u"] {
            var state = TerminalInputModifierState()
            _ = typed("x", &state)
            XCTAssertTrue(typed(Array(repeatEvent.utf8), &state).isEmpty, "\(repeatEvent.debugDescription) leaked")
            XCTAssertFalse(state.takeEncodedEnterSubmission())
            XCTAssertEqual(typed([0x0D], &state), Array("x\r".utf8), "\(repeatEvent.debugDescription) flushed the line")
        }
    }

    func testLineModeEncodedEnterPressIsReportedAsSubmissionOnce() {
        for enter in ["\u{1B}OM", "\u{1B}[13u", "\u{1B}[57414u", "\u{1B}[57414;1:1u"] {
            var state = TerminalInputModifierState()
            _ = typed("ls", &state)
            _ = typed(Array(enter.utf8), &state)
            XCTAssertTrue(state.takeEncodedEnterSubmission(), enter.debugDescription)
            XCTAssertFalse(state.takeEncodedEnterSubmission(), "taken once: \(enter.debugDescription)")
        }
        var plain = TerminalInputModifierState()
        _ = typed("ls\r", &plain)
        XCTAssertFalse(plain.takeEncodedEnterSubmission(), "a raw CR is seen by SwiftTerm's own scanner")
    }

    // MARK: Force Line Mode: toolbar extra keys (#48)

    /// A toolbar key tapped as the session screen's handleExtraKey applies it.
    private func toolbar(_ key: ExtraKey, _ state: inout TerminalInputModifierState, settings: TerminalRuntimeSettings? = nil) -> [UInt8] {
        Array(TerminalInputRouter.applyExtraKey(key, lock: false, state: &state, settings: settings ?? lineMode) ?? [])
    }

    func testLineModeToolbarPrintableKeysJoinPendingLine() {
        var state = TerminalInputModifierState()
        XCTAssertTrue(typed("hello", &state).isEmpty)
        for key in [ExtraKey.dash, .pipe, .slash, .tilde, .hash] {
            XCTAssertTrue(toolbar(key, &state).isEmpty, "toolbar \(key) reached the remote before Enter")
        }
        XCTAssertEqual(typed([0x0D], &state), Array("hello-|/~#\r".utf8))
    }

    func testLineModeToolbarCursorAndFunctionKeysAreDroppedAndLineKept() {
        let keys: [ExtraKey] = [.up, .down, .left, .right, .home, .end, .pageUp, .pageDown,
                                .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12]
        for key in keys {
            var state = TerminalInputModifierState()
            _ = typed("ls", &state)
            XCTAssertTrue(toolbar(key, &state).isEmpty, "toolbar \(key) reached the remote in line mode")
            XCTAssertEqual(typed([0x0D], &state), Array("ls\r".utf8), "toolbar \(key) changed the pending line")
        }
    }

    func testLineModeToolbarAltCursorKeyIsDroppedAndLineKept() {
        var state = TerminalInputModifierState()
        _ = typed("ls", &state)
        XCTAssertTrue(toolbar(.alt, &state).isEmpty)
        XCTAssertTrue(toolbar(.up, &state).isEmpty, "toolbar Alt+Up reached the remote in line mode")
        XCTAssertEqual(state.altMode, .inactive)
        XCTAssertEqual(typed([0x0D], &state), Array("ls\r".utf8))
    }

    func testLineModeTabKeepsTheHeldLineAndShowsTheHint() {
        for viaToolbar in [false, true] {
            var state = TerminalInputModifierState()
            _ = typed("cat /etc/ho", &state)
            let sent = viaToolbar ? toolbar(.tab, &state) : typed([0x09], &state)
            XCTAssertTrue(sent.isEmpty, "Tab reached the remote before Enter")
            XCTAssertTrue(state.droppedKeyWhileHoldingLine)
            XCTAssertEqual(typed("sts\r", &state), Array("cat /etc/hosts\r".utf8))
            XCTAssertEqual(viaToolbar ? toolbar(.tab, &state) : typed([0x09], &state), [0x09], "Tab on an empty line")
        }
    }

    func testLineModeToolbarEscAndTabMatchHardwareKeys() {
        for (key, byte) in [(ExtraKey.esc, UInt8(0x1B)), (.tab, 0x09)] {
            var viaToolbar = TerminalInputModifierState()
            var viaHardware = TerminalInputModifierState()
            _ = typed("ab", &viaToolbar)
            _ = typed("ab", &viaHardware)
            XCTAssertEqual(toolbar(key, &viaToolbar), typed([byte], &viaHardware), "toolbar \(key)")
            _ = typed("c", &viaToolbar)
            _ = typed("c", &viaHardware)
            XCTAssertEqual(typed([0x0D], &viaToolbar), typed([0x0D], &viaHardware), "toolbar \(key) left a different line")
        }
    }

    func testLineModeToolbarCtrlThenToolbarKeyMatchesHardwareKey() {
        var viaToolbar = TerminalInputModifierState()
        var viaHardware = TerminalInputModifierState()
        _ = typed("ab", &viaToolbar)
        _ = typed("ab", &viaHardware)
        XCTAssertTrue(toolbar(.ctrl, &viaToolbar).isEmpty)
        XCTAssertTrue(toolbar(.ctrl, &viaHardware).isEmpty)
        XCTAssertEqual(toolbar(.dash, &viaToolbar), typed("-", &viaHardware))
        XCTAssertEqual(viaToolbar.ctrlMode, viaHardware.ctrlMode)
        XCTAssertEqual(typed([0x0D], &viaToolbar), typed([0x0D], &viaHardware))
    }

    func testToolbarModifiersEncodeCursorAndFunctionKeysAsXtermDoes() {
        let plain = TerminalRuntimeSettings()
        let cases: [(key: ExtraKey, ctrl: Bool, alt: Bool, expected: String)] = [
            (.left, true, false, "\u{1B}[1;5D"),
            (.left, false, true, "\u{1B}[1;3D"),
            (.home, true, true, "\u{1B}[1;7H"),
            (.pageUp, true, false, "\u{1B}[5;5~"),
            (.f1, false, true, "\u{1B}[1;3P"),
            (.f3, true, false, "\u{1B}[1;5R"),
            (.f12, true, false, "\u{1B}[24;5~"),
        ]
        for (key, ctrl, alt, expected) in cases {
            for applicationCursor in [false, true] {
                var state = TerminalInputModifierState()
                if ctrl { state.activate(.ctrl) }
                if alt { state.activate(.alt) }
                let out = TerminalInputRouter.applyExtraKey(
                    key, lock: false, state: &state, settings: plain, applicationCursor: applicationCursor
                )
                XCTAssertEqual(Array(out ?? []), Array(expected.utf8), "\(key)")
                XCTAssertEqual(state.ctrlMode, .inactive)
                XCTAssertEqual(state.altMode, .inactive)
            }
        }

        // A hardware key that already carries Shift keeps it.
        var state = TerminalInputModifierState()
        state.activate(.ctrl)
        let shifted = TerminalInputRouter.applyTypedInput(Array("\u{1B}[1;2C".utf8)[...], state: &state, settings: plain)
        XCTAssertEqual(Array(shifted), Array("\u{1B}[1;6C".utf8))
    }

    func testLineModeTreatsToolbarCtrlF3AsAKeyNotAsACursorReport() {
        var state = TerminalInputModifierState()
        _ = typed("ls", &state)
        state.activate(.ctrl)
        XCTAssertTrue(toolbar(.f3, &state).isEmpty, "Ctrl+F3 reached the remote while text was held")
        XCTAssertTrue(state.droppedKeyWhileHoldingLine)
        XCTAssertEqual(typed([0x0D], &state), Array("ls\r".utf8))

        state.activate(.ctrl)
        XCTAssertEqual(toolbar(.f3, &state), Array("\u{1B}[1;5R".utf8))
    }

    func testToolbarCursorKeysFollowApplicationCursorMode() {
        let keys: [(ExtraKey, UInt8)] = [
            (.up, 0x41), (.down, 0x42), (.right, 0x43), (.left, 0x44), (.home, 0x48), (.end, 0x46),
        ]
        for (key, final) in keys {
            var state = TerminalInputModifierState()
            let on = TerminalInputRouter.applyExtraKey(key, lock: false, state: &state, applicationCursor: true)
            let off = TerminalInputRouter.applyExtraKey(key, lock: false, state: &state, applicationCursor: false)
            XCTAssertEqual(Array(on ?? []), [0x1B, 0x4F, final], "\(key)")
            XCTAssertEqual(Array(off ?? []), [0x1B, 0x5B, final], "\(key)")
        }
        XCTAssertEqual(ExtraKey.pageUp.sequence(applicationCursor: true), ExtraKey.pageUp.escapeSequence)
    }

    func testToolbarKeysAreSentAtOnceOutsideLineMode() {
        var state = TerminalInputModifierState()
        let plain = TerminalRuntimeSettings()
        XCTAssertEqual(toolbar(.dash, &state, settings: plain), [0x2D])
        XCTAssertEqual(toolbar(.up, &state, settings: plain), [0x1B, 0x5B, 0x41])
        XCTAssertEqual(toolbar(.f5, &state, settings: plain), Array("\u{1B}[15~".utf8))
        XCTAssertEqual(toolbar(.esc, &state, settings: plain), [0x1B])
    }
}

// MARK: - Extra keys tray (#67)

final class ExtraKeyLayoutTests: XCTestCase {
    func testEmptySavedSetResolvesToNoKeys() {
        XCTAssertTrue(ExtraKeyLayout.resolve(ids: []).isEmpty)
    }

    func testResolveKeepsOrderAndDropsUnknownAndRepeatedIDs() {
        let keys = ExtraKeyLayout.resolve(ids: ["tab", "bogus", "esc", "tab", "up"])
        XCTAssertEqual(keys, [.tab, .esc, .up])
    }

    func testEnabledSummaryCountsTheKeysTheTrayShows() {
        XCTAssertEqual(ExtraKeyLayout.enabledSummary(ids: ["tab", "bogus", "tab"]), "1 enabled")
        XCTAssertEqual(ExtraKeyLayout.enabledSummary(ids: ["bogus"]), "0 enabled")
        XCTAssertEqual(ExtraKeyLayout.enabledSummary(ids: []), "0 enabled")
        XCTAssertEqual(ExtraKeyLayout.enabledSummary(ids: ExtraKey.defaultKeys.map(\.rawValue)), "9 enabled")
    }

    func testEveryKeyHasItsOwnSpokenName() {
        let names = ExtraKey.allCases.map(\.accessibilityName)
        XCTAssertEqual(Set(names).count, ExtraKey.allCases.count)
        for name in names {
            XCTAssertTrue(name.contains(where: \.isLetter), name)
        }
    }

    func testOnlyCtrlAndAltLock() {
        for key in ExtraKey.allCases {
            XCTAssertEqual(ExtraKeyLayout.isLockable(key), key == .ctrl || key == .alt, "\(key)")
        }
    }

    func testArrowsRepeatAndGroupTogether() {
        XCTAssertTrue(ExtraKeyLayout.repeatsWhenHeld(.left))
        XCTAssertFalse(ExtraKeyLayout.repeatsWhenHeld(.esc))
        let groups = ExtraKeyLayout.groups(ExtraKey.defaultKeys)
        XCTAssertEqual(groups, [[.esc], [.tab], [.ctrl], [.alt], [.up, .down, .left, .right], [.pipe]])
    }

    func testTwoRapidArrowTapsDeliverTwoEvents() {
        var state = TerminalInputModifierState()
        for _ in 0..<2 {
            let bytes = TerminalInputRouter.applyExtraKey(.up, lock: false, state: &state)
            XCTAssertEqual(Array(bytes ?? []), [0x1B, 0x5B, 0x41])
        }
    }

    func testArrowTapAfterScrollCancelsARepeatingHold() {
        var press = RepeatingKeyPress()
        press.begin(.up)
        press.didRepeat(at: 10)
        // Scrolling cancelled the hold without a button action. The next tap is a different press.
        press.begin(.up)
        XCTAssertFalse(press.consumesRelease(for: .up, at: 10.15))
    }

    func testRepeatingHoldConsumesOnlyItsOwnReleaseAction() {
        var press = RepeatingKeyPress()
        press.begin(.up)
        press.didRepeat(at: 10)
        XCTAssertFalse(press.consumesRelease(for: .down, at: 10.1))
        XCTAssertTrue(press.consumesRelease(for: .up, at: 10.1))
        XCTAssertFalse(press.consumesRelease(for: .up, at: 10.1))
    }

    func testLineModeStatusAndHeldLine() {
        var state = TerminalInputModifierState()
        XCTAssertFalse(state.isHoldingLine)
        let lineMode = TerminalRuntimeSettings(forceLineMode: true)
        _ = TerminalInputRouter.applyTypedInput(Array("ls".utf8)[...], state: &state, settings: lineMode)
        XCTAssertTrue(state.isHoldingLine)
        _ = TerminalInputRouter.applyExtraKey(.up, lock: false, state: &state, settings: lineMode)
        XCTAssertTrue(state.isHoldingLine, "an arrow neither sends nor clears the held line")
        _ = TerminalInputRouter.applyTypedInput([0x0D][...], state: &state, settings: lineMode)
        XCTAssertFalse(state.isHoldingLine)

        XCTAssertNil(ExtraKeyLineModeStatus(isEnabled: false, isHolding: true).message)
        XCTAssertEqual(ExtraKeyLineModeStatus(isEnabled: true).message, "Line mode: input sent on Return")
        XCTAssertEqual(ExtraKeyLineModeStatus(isEnabled: true, isHolding: true).message,
                       "Line mode: holding input, sent on Return")
        XCTAssertEqual(ExtraKeyLineModeStatus(isEnabled: true, isHolding: true, heldLines: 3).message,
                       "Line mode: holding 3 lines, sent on Return")
        XCTAssertEqual(ExtraKeyLineModeStatus(isEnabled: true, isHolding: true, notSentHint: true).message,
                       "Line mode: not connected, so the held text was not sent")
    }

    // MARK: Taps on Ctrl and Alt

    /// A tap as the tray handles it: the tracker decides, the router applies.
    private func tap(
        _ key: ExtraKey,
        at time: TimeInterval,
        _ taps: inout ModifierTapTracker,
        _ state: inout TerminalInputModifierState
    ) {
        let mode = key == .ctrl ? state.ctrlMode : state.altMode
        switch taps.tap(key, mode: mode, at: time) {
        case .toggle:
            _ = TerminalInputRouter.applyExtraKey(key, lock: false, state: &state)
        case .lock:
            _ = TerminalInputRouter.applyExtraKey(key, lock: true, state: &state)
        case .ignore:
            break
        }
    }

    func testFirstTapArmsAtOnceSoAQuickKeyGetsTheModifier() {
        var taps = ModifierTapTracker()
        var state = TerminalInputModifierState()
        tap(.ctrl, at: 10, &taps, &state)
        let interrupt = TerminalInputRouter.applyTypedInput([UInt8(ascii: "c")][...], state: &state)
        XCTAssertEqual(Array(interrupt), [0x03])

        // The key has used the modifier, so a tap straight after it arms again and does not lock.
        tap(.ctrl, at: 10.2, &taps, &state)
        XCTAssertEqual(state.ctrlMode, .armed)
    }

    func testDoubleTapLocksAndAnotherTapUnlocks() {
        var taps = ModifierTapTracker()
        var state = TerminalInputModifierState()
        tap(.alt, at: 10, &taps, &state)
        tap(.alt, at: 10.2, &taps, &state)
        XCTAssertEqual(state.altMode, .locked)
        tap(.alt, at: 10.3, &taps, &state)
        XCTAssertEqual(state.altMode, .inactive)
    }

    func testDoubleTapOnAnArmedKeyLocksAndOnALockedKeyUnlocks() {
        var taps = ModifierTapTracker()
        var armed = TerminalInputModifierState()
        tap(.ctrl, at: 10, &taps, &armed)
        tap(.ctrl, at: 20, &taps, &armed)
        XCTAssertEqual(armed.ctrlMode, .inactive, "a slow second tap turns the key off")
        tap(.ctrl, at: 20.2, &taps, &armed)
        XCTAssertEqual(armed.ctrlMode, .locked)

        tap(.ctrl, at: 30, &taps, &armed)
        tap(.ctrl, at: 30.2, &taps, &armed)
        XCTAssertEqual(armed.ctrlMode, .inactive)
    }

    func testTapsOnTwoKeysAreNotADoubleTap() {
        var taps = ModifierTapTracker()
        var state = TerminalInputModifierState()
        tap(.ctrl, at: 10, &taps, &state)
        tap(.alt, at: 10.1, &taps, &state)
        XCTAssertEqual(state.ctrlMode, .armed)
        XCTAssertEqual(state.altMode, .armed)
    }
}
