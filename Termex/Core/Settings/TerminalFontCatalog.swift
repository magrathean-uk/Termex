import SwiftUI
import TerminalKit
import UIKit

@MainActor
enum TerminalFontCatalog {
    static let minFontSize: Double = 6.0
    static let maxFontSize: Double = 32.0

    private static let preferredNamedFonts = [
        "Menlo",
        "SF Mono",
        "Monaco",
        "Courier",
        "Courier New",
    ]
    private static var cachedDetectedMonospacedFonts: [String]?

    static var availableFonts: [String] {
        let builtins = TerminalBuiltinFont.allCases.map(\.rawValue)
        let namedFonts = Array(
            Set(preferredNamedFonts + detectedMonospacedFonts())
        )
        .filter { UIFont(name: $0, size: 14) != nil }
        .sorted { fontDisplayName(for: $0).localizedCaseInsensitiveCompare(fontDisplayName(for: $1)) == .orderedAscending }

        return builtins + namedFonts.filter { !builtins.contains($0) }
    }

    static func fontDisplayName(for fontName: String) -> String {
        if let builtin = TerminalBuiltinFont(rawValue: fontName) {
            return builtin.displayName
        }
        return fontName
    }

    static func previewFont(named fontName: String, size: Double) -> Font {
        let resolvedSize = CGFloat(size)
        if let builtin = TerminalBuiltinFont(rawValue: fontName) {
            switch builtin {
            case .systemMonoRegular:
                return .system(size: resolvedSize, weight: .regular, design: .monospaced)
            case .systemMonoMedium:
                return .system(size: resolvedSize, weight: .medium, design: .monospaced)
            case .systemMonoSemibold:
                return .system(size: resolvedSize, weight: .semibold, design: .monospaced)
            }
        }
        return .custom(fontName, size: resolvedSize)
    }

    /// Asks for the installed fonts once and then answers from memory. Tests pass their own `discover`.
    static func detectedMonospacedFonts(
        discover: @MainActor () -> [String] = installedMonospacedFonts
    ) -> [String] {
        if let cachedDetectedMonospacedFonts {
            return cachedDetectedMonospacedFonts
        }

        let detected = discover()
        cachedDetectedMonospacedFonts = detected
        return detected
    }

    private static func installedMonospacedFonts() -> [String] {
        UIFont.familyNames
            .flatMap(UIFont.fontNames(forFamilyName:))
            .filter(isMonospacedFont(named:))
    }

    static func resetDetectedMonospacedFontsCacheForTesting() {
        cachedDetectedMonospacedFonts = nil
    }

    static func isMonospacedFont(named fontName: String) -> Bool {
        guard let font = UIFont(name: fontName, size: 14) else { return false }
        if font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) {
            return true
        }

        let lowered = fontName.lowercased()
        return lowered.contains("mono") || lowered.contains("code") || lowered.contains("courier") || lowered.contains("menlo")
    }
}
