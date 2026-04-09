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
#endif
