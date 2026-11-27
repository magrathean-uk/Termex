import XCTest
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

    func testLineModeFlushesEveryCompletePastedLine() {
        var state = TerminalInputModifierState()
        let settings = TerminalRuntimeSettings(forceLineMode: true)

        let output = TerminalInputRouter.applyTypedInput(
            ArraySlice(Array("a\nb\n".utf8)),
            state: &state,
            settings: settings
        )

        XCTAssertEqual(Array(output), Array("a\nb\n".utf8))
    }

    func testLineModeBracketedPasteIsAppendedToPendingLineAsText() {
        var state = TerminalInputModifierState()
        let settings = TerminalRuntimeSettings(forceLineMode: true)
        let paste = [UInt8(0x1B)] + Array("[200~hello".utf8) + [0x1B] + Array("[201~".utf8)

        let typed = TerminalInputRouter.applyTypedInput(ArraySlice(Array("ab".utf8)), state: &state, settings: settings)
        let pasted = TerminalInputRouter.applyTypedInput(paste[...], state: &state, settings: settings)
        let enter = TerminalInputRouter.applyTypedInput([0x0D][0...], state: &state, settings: settings)

        XCTAssertTrue(typed.isEmpty)
        XCTAssertTrue(pasted.isEmpty, "paste must stay in the line buffer, not emit ESC bytes")
        XCTAssertEqual(Array(enter), Array("abhello\r".utf8), "no bracket markers, no lost text")
    }

    func testLineModeBracketedPasteAloneSurvivesUntilEnter() {
        var state = TerminalInputModifierState()
        let settings = TerminalRuntimeSettings(forceLineMode: true)
        let paste = [UInt8(0x1B)] + Array("[200~hello".utf8) + [0x1B] + Array("[201~".utf8)

        let pasted = TerminalInputRouter.applyTypedInput(paste[...], state: &state, settings: settings)
        let enter = TerminalInputRouter.applyTypedInput([0x0D][0...], state: &state, settings: settings)

        XCTAssertTrue(pasted.isEmpty)
        XCTAssertEqual(Array(enter), Array("hello\r".utf8))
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
}
