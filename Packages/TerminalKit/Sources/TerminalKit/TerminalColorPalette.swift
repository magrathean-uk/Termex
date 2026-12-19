import Foundation

/// An sRGB colour with 8-bit channels. Platform-neutral so palettes can be checked without UIKit.
public struct TerminalRGB: Equatable, Hashable, Sendable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// `0xRRGGBB`.
    public init(hex: UInt32) {
        self.init(
            red: UInt8((hex >> 16) & 0xFF),
            green: UInt8((hex >> 8) & 0xFF),
            blue: UInt8(hex & 0xFF)
        )
    }

    /// WCAG relative luminance.
    public var relativeLuminance: Double {
        func linear(_ channel: UInt8) -> Double {
            let value = Double(channel) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG contrast ratio, 1 (identical) to 21 (black on white).
    public func contrastRatio(with other: TerminalRGB) -> Double {
        let a = relativeLuminance
        let b = other.relativeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Mixes towards `other`; `fraction` 0.5 is the midpoint.
    public func blended(towards other: TerminalRGB, fraction: Double) -> TerminalRGB {
        func mix(_ a: UInt8, _ b: UInt8) -> UInt8 {
            UInt8(max(0, min(255, (Double(a) + (Double(b) - Double(a)) * fraction).rounded())))
        }
        return TerminalRGB(red: mix(red, other.red), green: mix(green, other.green), blue: mix(blue, other.blue))
    }

    /// Faint text (SGR 2) as the terminal view draws it: halfway to the background.
    public func faint(over background: TerminalRGB) -> TerminalRGB {
        blended(towards: background, fraction: 0.5)
    }
}

/// The colours a theme gives the terminal surface beyond its default foreground and background.
/// Host-selected colours (true colour, OSC 4/10/11/12) are applied by the terminal engine on top.
public struct TerminalColorPalette: Equatable, Sendable {
    public static let ansiColorCount = 16

    /// Colours 0-7 followed by the bright colours 8-15.
    public let ansi: [TerminalRGB]
    public let cursor: TerminalRGB
    /// Text under a block cursor.
    public let cursorText: TerminalRGB
    public let selectionBackground: TerminalRGB
    public let selectionForeground: TerminalRGB

    /// Returns nil unless exactly 16 ANSI colours are supplied.
    public init?(
        ansi: [TerminalRGB],
        cursor: TerminalRGB,
        cursorText: TerminalRGB,
        selectionBackground: TerminalRGB,
        selectionForeground: TerminalRGB
    ) {
        guard ansi.count == Self.ansiColorCount else { return nil }
        self.ansi = ansi
        self.cursor = cursor
        self.cursorText = cursorText
        self.selectionBackground = selectionBackground
        self.selectionForeground = selectionForeground
    }

    /// Every state a user must tell apart against the theme's default colours.
    public struct Issue: Equatable, Sendable, CustomStringConvertible {
        public let description: String
    }

    /// Contrast problems against the given defaults; empty means every state is distinguishable.
    public func issues(foreground: TerminalRGB, background: TerminalRGB) -> [Issue] {
        var found: [String] = []
        for (index, colour) in ansi.enumerated() {
            if colour.contrastRatio(with: background) < 2.0 {
                found.append("ANSI \(index) is nearly invisible on the background")
            }
        }
        for index in 1...6 where ansi[index].contrastRatio(with: background) < 3.0 {
            found.append("ANSI \(index) is below 3:1 on the background")
        }
        for index in 9...14 where ansi[index].contrastRatio(with: background) < 3.0 {
            found.append("ANSI \(index) is below 3:1 on the background")
        }
        for index in 0..<8 where Self.distance(ansi[index], ansi[index + 8]) < 40 {
            found.append("ANSI \(index) and its bright variant look the same")
        }
        if foreground.faint(over: background).contrastRatio(with: background) < 1.5 {
            found.append("Faint text is lost against the background")
        }
        if foreground.faint(over: background).contrastRatio(with: background)
            >= foreground.contrastRatio(with: background) - 0.5 {
            found.append("Faint text looks the same as normal text")
        }
        if foreground.contrastRatio(with: background) < 4.5 {
            found.append("Default text is below 4.5:1 (it is also the inverse background)")
        }
        if cursor.contrastRatio(with: background) < 3.0 {
            found.append("Cursor is below 3:1 on the background")
        }
        if cursorText.contrastRatio(with: cursor) < 4.5 {
            found.append("Text under the cursor is below 4.5:1")
        }
        if selectionBackground.contrastRatio(with: background) < 1.2 {
            found.append("Selection is indistinguishable from the background")
        }
        if selectionForeground.contrastRatio(with: selectionBackground) < 3.0 {
            found.append("Selected text is below 3:1")
        }
        if Self.distance(cursor, selectionBackground) < 60 {
            found.append("Cursor and selection look the same")
        }
        return found.map(Issue.init(description:))
    }

    private static func distance(_ a: TerminalRGB, _ b: TerminalRGB) -> Int {
        abs(Int(a.red) - Int(b.red)) + abs(Int(a.green) - Int(b.green)) + abs(Int(a.blue) - Int(b.blue))
    }
}
