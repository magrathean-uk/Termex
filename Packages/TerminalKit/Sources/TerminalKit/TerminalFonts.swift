import Foundation

public enum TerminalBuiltinFont: String, CaseIterable, Identifiable, Sendable {
    case systemMonoRegular = "__termex_systemMonoRegular"
    case systemMonoMedium = "__termex_systemMonoMedium"
    case systemMonoSemibold = "__termex_systemMonoSemibold"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .systemMonoRegular:
            return "System Mono"
        case .systemMonoMedium:
            return "System Mono Medium"
        case .systemMonoSemibold:
            return "System Mono Semibold"
        }
    }
}

#if canImport(UIKit)
import UIKit
import CoreText

extension TerminalBuiltinFont {
    func resolve(size: CGFloat) -> UIFont {
        switch self {
        case .systemMonoRegular:
            return .monospacedSystemFont(ofSize: size, weight: .regular)
        case .systemMonoMedium:
            return .monospacedSystemFont(ofSize: size, weight: .medium)
        case .systemMonoSemibold:
            return .monospacedSystemFont(ofSize: size, weight: .semibold)
        }
    }
}

/// The typeface the terminal actually draws with for a requested font name.
public struct TerminalFontResolution {
    public let font: UIFont
    public let requestedName: String
    /// Name to show the user: the built-in's display name, the requested font, or the fallback used.
    public let resolvedName: String
    /// True when the requested font is unavailable and another face stands in for it.
    public let isFallback: Bool

    /// Same order the terminal surface uses: built-in, named font, fallback chain, system mono.
    public static func resolve(name: String, size: CGFloat) -> TerminalFontResolution {
        if let builtin = TerminalBuiltinFont(rawValue: name) {
            return TerminalFontResolution(
                font: builtin.resolve(size: size), requestedName: name,
                resolvedName: builtin.displayName, isFallback: false
            )
        }
        if let font = UIFont(name: name, size: size) {
            return TerminalFontResolution(font: font, requestedName: name, resolvedName: name, isFallback: false)
        }
        for fallback in ["Menlo", "SF Mono", "Courier New", "Courier"] {
            if let font = UIFont(name: fallback, size: size) {
                return TerminalFontResolution(font: font, requestedName: name, resolvedName: fallback, isFallback: true)
            }
        }
        return TerminalFontResolution(
            font: .monospacedSystemFont(ofSize: size, weight: .regular),
            requestedName: name, resolvedName: "System Mono", isFallback: true
        )
    }

    /// "Using Menlo" or "Using Menlo (fallback)".
    public var summary: String {
        isFallback ? "Using \(resolvedName) (fallback)" : "Using \(resolvedName)"
    }

    /// Cell size the way the terminal surface measures it: advance of "W" by line height.
    public var cellSize: CGSize {
        let width = ("W" as NSString).size(withAttributes: [.font: font]).width
        return CGSize(width: width, height: ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)))
    }
}
#endif
