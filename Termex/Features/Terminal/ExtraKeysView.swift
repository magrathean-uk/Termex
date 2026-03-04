import SwiftUI

/// Floating accessory bar with extra terminal keys
struct ExtraKeysView: View {
    @Binding var ctrlActive: Bool
    let onKey: (ExtraKey) -> Void
    @ObservedObject private var settings = AppSettings.shared

    var activeKeys: [ExtraKey] {
        let ids = settings.extraKeyIDs
        if ids.isEmpty { return ExtraKey.defaultKeys }
        return ids.compactMap { ExtraKey(rawValue: $0) }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(activeKeys) { key in
                    Button {
                        onKey(key)
                    } label: {
                        Text(key.label)
                            .font(.system(size: 14, weight: .medium, design: .monospaced))
                            .frame(minWidth: 44, minHeight: 36)
                            .background(key == .ctrl && ctrlActive ? Color.accentColor : Color.clear)
                            .background(.ultraThinMaterial)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }
}

enum ExtraKey: String, CaseIterable, Identifiable {
    case esc
    case tab
    case ctrl
    case up
    case down
    case left
    case right
    case pipe
    case tilde
    case slash
    case dash
    case hash
    case pageUp
    case pageDown

    var id: String { rawValue }

    static let defaultKeys: [ExtraKey] = [.esc, .tab, .ctrl, .up, .down, .left, .right, .pipe]

    var label: String {
        switch self {
        case .esc: return "Esc"
        case .tab: return "Tab"
        case .ctrl: return "Ctrl"
        case .up: return "↑"
        case .down: return "↓"
        case .left: return "←"
        case .right: return "→"
        case .pipe: return "|"
        case .tilde: return "~"
        case .slash: return "/"
        case .dash: return "-"
        case .hash: return "#"
        case .pageUp: return "PgUp"
        case .pageDown: return "PgDn"
        }
    }

    /// Escape sequence to send to terminal
    var escapeSequence: [UInt8] {
        switch self {
        case .esc: return [0x1B]
        case .tab: return [0x09]
        case .ctrl: return [] // Modifier, handled separately
        case .up: return [0x1B, 0x5B, 0x41]    // ESC [ A
        case .down: return [0x1B, 0x5B, 0x42]  // ESC [ B
        case .right: return [0x1B, 0x5B, 0x43] // ESC [ C
        case .left: return [0x1B, 0x5B, 0x44]  // ESC [ D
        case .pipe: return [0x7C]
        case .tilde: return [0x7E]
        case .slash: return [0x2F]
        case .dash: return [0x2D]
        case .hash: return [0x23]
        case .pageUp: return [0x1B, 0x5B, 0x35, 0x7E]   // ESC [ 5 ~
        case .pageDown: return [0x1B, 0x5B, 0x36, 0x7E] // ESC [ 6 ~
        }
    }

    /// Ctrl-modified byte (e.g., Ctrl+C = 0x03)
    var ctrlModifiedByte: UInt8? {
        switch self {
        case .esc: return 0x1B
        case .tab: return 0x09
        default: return nil
        }
    }
}

#Preview {
    ExtraKeysView(ctrlActive: .constant(false)) { _ in }
}
