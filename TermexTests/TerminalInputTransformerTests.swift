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
}
