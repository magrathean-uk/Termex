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

    func testUnmappableCtrlInputStaysArmed() {
        var state = TerminalInputModifierState()
        state.activate(.ctrl)

        let output = TerminalInputTransformer.transform([0xC3, 0xA9][0...], state: &state)

        XCTAssertEqual(Array(output), [0xC3, 0xA9])
        XCTAssertEqual(state.ctrlMode, .armed)
    }

    func testAltStillPrefixesWhenCtrlCannotMapChunk() {
        var state = TerminalInputModifierState()
        state.activate(.ctrl)
        state.activate(.alt)

        let output = TerminalInputTransformer.transform([0xC3, 0xA9][0...], state: &state)

        XCTAssertEqual(Array(output), [0x1B, 0xC3, 0xA9])
        XCTAssertEqual(state.ctrlMode, .armed)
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
        let enter = TerminalInputRouter.applyTypedInput([0x0D][0...], state: &state, settings: settings)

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
        let enter = TerminalInputRouter.applyTypedInput([0x0D][0...], state: &state, settings: settings)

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

    func testLineModeBareEscapeStillPassesThroughAndClearsLine() {
        var state = TerminalInputModifierState()
        let settings = TerminalRuntimeSettings(forceLineMode: true)

        _ = TerminalInputRouter.applyTypedInput(ArraySlice(Array("hello".utf8)), state: &state, settings: settings)
        let esc = TerminalInputRouter.applyTypedInput([0x1B][0...], state: &state, settings: settings)
        let enter = TerminalInputRouter.applyTypedInput([0x0D][0...], state: &state, settings: settings)

        XCTAssertEqual(Array(esc), [0x1B])
        XCTAssertEqual(Array(enter), [0x0D])
    }

    func testLineModeAltBracketAndAltOStillBehaveAsEscPlusKey() {
        for key in [UInt8(ascii: "["), UInt8(ascii: "O")] {
            var state = TerminalInputModifierState()
            let settings = TerminalRuntimeSettings(forceLineMode: true)
            let out = TerminalInputRouter.applyTypedInput([0x1B, key][0...], state: &state, settings: settings)
            XCTAssertEqual(Array(out), [0x1B], "Alt+key is not a key sequence")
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

    private func typed(_ bytes: [UInt8], _ state: inout TerminalInputModifierState) -> [UInt8] {
        Array(TerminalInputRouter.applyTypedInput(bytes[...], state: &state, settings: lineMode))
    }

    private func typed(_ text: String, _ state: inout TerminalInputModifierState) -> [UInt8] {
        typed(Array(text.utf8), &state)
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
        XCTAssertEqual(typed([0x0D], &state), bracket("hello\nworld\r\n") + [0x0D])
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
        XCTAssertEqual(typed([0x0D], &state), Array("echo a\nb\r".utf8))
    }

    func testLineModePasteIsSanitisedAndEndMarkerUnforgeable() {
        var state = TerminalInputModifierState()
        _ = TerminalInputRouter.applyPaste(
            TerminalPaste(text: "ls\u{1B}[201~\nrm -rf ~\u{1B}OA", bracketed: true), state: &state, settings: lineMode
        )
        XCTAssertEqual(typed([0x0D], &state), bracket("ls\nrm -rf ~") + [0x0D])
    }

    func testLineModeTypedAroundPastesKeepsEachPasteBracketed() {
        var state = TerminalInputModifierState()
        _ = typed("a", &state)
        _ = TerminalInputRouter.applyPaste(TerminalPaste(text: "P", bracketed: true), state: &state, settings: lineMode)
        _ = TerminalInputRouter.applyPaste(TerminalPaste(text: "Q", bracketed: true), state: &state, settings: lineMode)
        _ = typed("b", &state)
        _ = TerminalInputRouter.applyPaste(TerminalPaste(text: "R", bracketed: true), state: &state, settings: lineMode)
        XCTAssertEqual(typed([0x0D], &state), Array("a".utf8) + bracket("PQ") + Array("b".utf8) + bracket("R") + [0x0D])
    }

    func testLineModeBackspaceEditsPastedTextToo() {
        var state = TerminalInputModifierState()
        _ = TerminalInputRouter.applyPaste(TerminalPaste(text: "ab", bracketed: true), state: &state, settings: lineMode)
        _ = typed([0x7F], &state)
        _ = typed([0x7F], &state)
        _ = typed([0x7F], &state)
        _ = typed("c", &state)
        XCTAssertEqual(typed([0x0D], &state), Array("c\r".utf8), "an emptied paste leaves no empty bracket")
    }

    func testOutsideLineModePasteIsSentAtOnce() {
        var state = TerminalInputModifierState()
        let out = TerminalInputRouter.applyPaste(
            TerminalPaste(text: "a\u{1B}[201~\nb", bracketed: true), state: &state, settings: TerminalRuntimeSettings()
        )
        XCTAssertEqual(Array(out), bracket("a\nb"))
        let plain = TerminalInputRouter.applyPaste(
            TerminalPaste(text: "a\nb", bracketed: false), state: &state, settings: TerminalRuntimeSettings()
        )
        XCTAssertEqual(Array(plain), Array("a\nb".utf8))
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

    func testLineModeLoneEscapeAndAltPrintableKeepTheirRule() {
        var state = TerminalInputModifierState()
        _ = typed("hello", &state)
        XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: false, state: &state))
        XCTAssertEqual(typed("b", &state), [0x1B], "Alt+b: ESC passes through, line cleared")
        XCTAssertEqual(typed([0x0D], &state), Array("b\r".utf8))
    }

    func testLineModeAltArmedInBandPasteIsBufferedNotForwarded() {
        // Toolbar Alt armed while a paste arrives as input bytes (a view without a paste handler).
        var state = TerminalInputModifierState()
        XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: false, state: &state))
        let paste = BracketedPaste.startSequence + Array("hi\n".utf8) + BracketedPaste.endSequence
        XCTAssertTrue(typed(paste, &state).isEmpty, "an Alt-prefixed paste marker must not reach the remote")
        XCTAssertEqual(typed([0x0D], &state), bracket("hi\n") + [0x0D])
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
            XCTAssertEqual(typed(enter, &state), Array("ls ".utf8) + bracket("-la") + enter, "\(enter)")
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
                    XCTAssertEqual(Array(next), [0x1B], "Alt still applies to the next key")
                } else {
                    XCTAssertEqual(Array(next), [0x1B, UInt8(ascii: "x")], "Alt still applies to the next key")
                }
            }
        }
        // A key sequence still takes the armed Alt.
        var state = TerminalInputModifierState()
        XCTAssertNil(TerminalInputRouter.applyExtraKey(.alt, lock: false, state: &state))
        let up = TerminalInputRouter.applyTypedInput([0x1B, 0x5B, 0x41][...], state: &state, settings: TerminalRuntimeSettings())
        XCTAssertEqual(Array(up), [0x1B, 0x1B, 0x5B, 0x41])
        XCTAssertEqual(state.altMode, .inactive)
    }

    func testLineModeBackspaceDeletesWholeUTF8Character() {
        var state = TerminalInputModifierState()
        _ = typed("a\u{E9}", &state)   // é is C3 A9
        _ = typed([0x7F], &state)
        XCTAssertEqual(typed([0x0D], &state), Array("a\r".utf8), "half a character reached the remote")

        _ = TerminalInputRouter.applyPaste(TerminalPaste(text: "x\u{1F600}", bracketed: true), state: &state, settings: lineMode)
        _ = typed([0x7F], &state)
        XCTAssertEqual(typed([0x0D], &state), bracket("x") + [0x0D])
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
}
