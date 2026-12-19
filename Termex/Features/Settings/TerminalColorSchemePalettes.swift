import SwiftUI
import TerminalKit
import UIKit

/// Coordinated ANSI, cursor and selection colours for each theme. Host-selected colours
/// (true colour, OSC 4/10/11/12) are applied by the terminal engine on top of these.
extension TerminalColorScheme {
    var foregroundRGB: TerminalRGB { TerminalRGB(uiColor: foregroundColor) }

    var backgroundRGB: TerminalRGB { TerminalRGB(uiColor: backgroundColor) }

    var terminalPalette: TerminalColorPalette {
        let spec = paletteSpec
        let ansi = (group == .dark ? Self.darkAnsi : Self.lightAnsi).map { TerminalRGB(hex: $0) }
        // The table length is fixed above; a mismatch is a programming error caught by tests.
        return TerminalColorPalette(
            ansi: ansi,
            cursor: TerminalRGB(hex: spec.cursor),
            cursorText: TerminalRGB(hex: spec.cursorText),
            selectionBackground: TerminalRGB(hex: spec.selection),
            // The surface draws selected text in the default foreground.
            selectionForeground: foregroundRGB
        )!
    }

    /// Dim-to-bright ANSI 0-15 for dark backgrounds.
    private static let darkAnsi: [UInt32] = [
        0x6B6B6B, 0xFF6B68, 0x5FD35F, 0xE5C44E, 0x6C9EFF, 0xD085E0, 0x4FD1D9, 0xD0D0D0,
        0x8F8F8F, 0xFF9C99, 0x8CF08C, 0xFFE27A, 0x9CBEFF, 0xE6AEF0, 0x86EAF0, 0xFFFFFF,
    ]

    /// Darker colours for light backgrounds; bright variants are stronger, not lighter.
    private static let lightAnsi: [UInt32] = [
        0x1E1E1E, 0xB3261E, 0x2E7D32, 0x8A5A00, 0x1F5FBF, 0x8E3FA8, 0x0E7C86, 0x767676,
        0x5A5A5A, 0xD32F2F, 0x1B5E20, 0x6D4700, 0x0D47A1, 0x6A1B9A, 0x00606B, 0x4A4A4A,
    ]

    private var paletteSpec: (cursor: UInt32, cursorText: UInt32, selection: UInt32) {
        switch self {
        case .whiteOnBlack: return (0xFFD84D, 0x000000, 0x292929)
        case .blackOnWhite: return (0xC62828, 0xFFFFFF, 0xD9D9D9)
        case .phosphorGreen: return (0xFFFFFF, 0x05140A, 0x1A351F)
        case .amberCRT: return (0xFFFFFF, 0x1A0F05, 0x3F2C14)
        case .ocean: return (0xFFD84D, 0x08121F, 0x20333F)
        case .nordNight: return (0x88C0D0, 0x2E3340, 0x444956)
        case .solarizedDark: return (0xD9A520, 0x002B36, 0x0B3A46)
        case .paper: return (0xB3261E, 0xFAF7F0, 0xD3D1CD)
        case .sepia: return (0x9C3D10, 0xF5E6CC, 0xD4C2AA)
        case .forestMist: return (0x17743A, 0xF0FAF2, 0xCAD6CD)
        }
    }
}

extension TerminalRGB {
    init(uiColor: UIColor) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func byte(_ value: CGFloat) -> UInt8 { UInt8(max(0, min(255, (value * 255).rounded()))) }
        self.init(red: byte(red), green: byte(green), blue: byte(blue))
    }
}
