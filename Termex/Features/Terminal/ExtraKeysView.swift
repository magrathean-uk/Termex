import SwiftUI

/// Floating accessory bar with extra terminal keys
struct ExtraKeysView: View {
    @Binding var ctrlActive: Bool
    let onKey: (ExtraKey) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ExtraKey.allCases) { key in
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

    var id: String { rawValue }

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
        }
    }

    /// Ctrl-modified byte (e.g., Ctrl+C = 0x03)
    var ctrlModifiedByte: UInt8? {
        switch self {
        case .esc: return 0x1B
        case .tab: return 0x09
        case .up, .down, .left, .right, .pipe, .ctrl: return nil
        }
    }
}

#Preview {
    ExtraKeysView(ctrlActive: .constant(false)) { key in
        print("Pressed: \(key.label)")
    }
}
