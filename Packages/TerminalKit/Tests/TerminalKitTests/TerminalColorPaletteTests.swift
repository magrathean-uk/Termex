import Testing
@testable import TerminalKit

struct TerminalColorPaletteTests {
    private func palette(
        ansi: [TerminalRGB]? = nil,
        cursor: UInt32 = 0xFFD84D,
        cursorText: UInt32 = 0x000000,
        selection: UInt32 = 0x3A3A3A
    ) -> TerminalColorPalette {
        let normal: [UInt32] = [0x4D4D4D, 0xFF6B68, 0x5FD35F, 0xE5C44E, 0x6C9EFF, 0xD085E0, 0x4FD1D9, 0xD0D0D0]
        let bright: [UInt32] = [0x8A8A8A, 0xFF9C99, 0x8CF08C, 0xFFE27A, 0x9CBEFF, 0xE6AEF0, 0x86EAF0, 0xFFFFFF]
        return TerminalColorPalette(
            ansi: ansi ?? (normal + bright).map { TerminalRGB(hex: $0) },
            cursor: TerminalRGB(hex: cursor),
            cursorText: TerminalRGB(hex: cursorText),
            selectionBackground: TerminalRGB(hex: selection),
            selectionForeground: TerminalRGB(hex: 0xFFFFFF)
        )!
    }

    private let black = TerminalRGB(hex: 0x000000)
    private let white = TerminalRGB(hex: 0xFFFFFF)

    @Test func contrastRatioMatchesWCAGExtremes() {
        #expect(abs(black.contrastRatio(with: white) - 21) < 0.001)
        #expect(abs(white.contrastRatio(with: white) - 1) < 0.001)
    }

    @Test func requiresExactlySixteenAnsiColours() {
        let c = TerminalRGB(hex: 0x123456)
        #expect(TerminalColorPalette(ansi: [c], cursor: c, cursorText: c, selectionBackground: c, selectionForeground: c) == nil)
    }

    @Test func goodPaletteHasNoIssues() {
        #expect(palette().issues(foreground: white, background: black).isEmpty)
    }

    @Test func flagsIndistinguishableStates() {
        let p = palette(cursor: 0x101010, selection: 0x010101)
        let text = p.issues(foreground: white, background: black).map(\.description)
        #expect(text.contains { $0.contains("Cursor is below") })
        #expect(text.contains { $0.contains("Selection is indistinguishable") })
    }

    @Test func flagsBrightThatMatchesNormal() {
        var ansi = palette().ansi
        ansi[9] = ansi[1]
        let text = palette(ansi: ansi).issues(foreground: white, background: black).map(\.description)
        #expect(text.contains { $0.contains("ANSI 1 and its bright") })
    }

    @Test func faintIsHalfwayToBackground() {
        #expect(white.faint(over: black) == TerminalRGB(red: 128, green: 128, blue: 128))
    }
}
