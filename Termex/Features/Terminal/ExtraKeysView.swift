import SwiftUI
import UIKit

/// Floating accessory bar with extra terminal keys.
struct ExtraKeysView: View {
    let ctrlMode: TerminalModifierMode
    let altMode: TerminalModifierMode
    let onHideKeyboard: (() -> Void)?
    let onKey: (ExtraKey, Bool) -> Void
    private var settings = AppSettings.shared
    private var theme: TerminalColorScheme { settings.terminalColorScheme }

    private let hapticGenerator = UIImpactFeedbackGenerator(style: .light)

    init(
        ctrlMode: TerminalModifierMode,
        altMode: TerminalModifierMode,
        onHideKeyboard: (() -> Void)? = nil,
        onKey: @escaping (ExtraKey, Bool) -> Void
    ) {
        self.ctrlMode = ctrlMode
        self.altMode = altMode
        self.onHideKeyboard = onHideKeyboard
        self.onKey = onKey
    }

    var activeKeys: [ExtraKey] {
        let ids = settings.extraKeyIDs
        if ids.isEmpty { return ExtraKey.defaultKeys }
        return ids.compactMap { ExtraKey(rawValue: $0) }
    }

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(activeKeys) { key in
                        let doubleTap = TapGesture(count: 2)
                            .onEnded {
                                hapticGenerator.impactOccurred()
                                onKey(key, true)
                            }
                        let singleTap = TapGesture()
                            .onEnded {
                                hapticGenerator.impactOccurred()
                                onKey(key, false)
                            }

                        VStack(spacing: 2) {
                            Text(key.label)
                                .font(.system(size: 14, weight: .medium, design: .monospaced))
                            if modifierMode(for: key) == .locked {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 9, weight: .bold))
                            }
                        }
                        .frame(minWidth: 44, minHeight: 36)
                        .foregroundStyle(foregroundColor(for: key))
                        .background(buttonBackground(for: key))
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .gesture(doubleTap.exclusively(before: singleTap))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(key.accessibilityName)
                        .accessibilityHint(accessibilityHint(for: key))
                        .accessibilityValue(accessibilityValue(for: key))
                        .accessibilityIdentifier("terminal.extraKey.\(key.rawValue)")
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)

            if let onHideKeyboard {
                Button {
                    hapticGenerator.impactOccurred()
                    onHideKeyboard()
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 36)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color(uiColor: theme.chromeForegroundColor).opacity(theme == .whiteOnBlack ? 0.92 : 0.88))
                .background(buttonBackground(isActive: false))
                .accessibilityLabel("Hide Keyboard")
                .accessibilityHint("Hides the keyboard")
                .accessibilityIdentifier("terminal.extraKey.hideKeyboard")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            Rectangle()
                .fill(Color(uiColor: theme.chromeBackgroundColor).opacity(theme == .whiteOnBlack ? 0.94 : 0.98))
                .overlay(alignment: .top) {
                    Divider()
                        .overlay(Color(uiColor: theme.chromeBorderColor))
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Extra terminal keys")
        .accessibilityIdentifier("terminal.extraKeys")
    }

    private func modifierMode(for key: ExtraKey) -> TerminalModifierMode {
        switch key {
        case .ctrl:
            ctrlMode
        case .alt:
            altMode
        default:
            .inactive
        }
    }

    private func buttonBackground(for key: ExtraKey) -> some View {
        buttonBackground(isActive: modifierMode(for: key).isActive, isLocked: modifierMode(for: key) == .locked)
    }

    private func buttonBackground(isActive: Bool, isLocked: Bool = false) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(isActive ? .accentColor : Color(uiColor: theme.chromeElevatedColor))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isActive ? .accentColor.opacity(0.9) : Color(uiColor: theme.chromeBorderColor), lineWidth: isLocked ? 2 : 1)
            )
    }

    private func backgroundColor(for key: ExtraKey) -> Color {
        if modifierMode(for: key).isActive {
            return .accentColor
        }
        return Color(uiColor: theme.chromeElevatedColor)
    }

    private func borderColor(for key: ExtraKey) -> Color {
        if modifierMode(for: key).isActive {
            return .accentColor.opacity(0.9)
        }
        return Color(uiColor: theme.chromeBorderColor)
    }

    private func foregroundColor(for key: ExtraKey) -> Color {
        if modifierMode(for: key).isActive {
            return theme.group == .light ? .black : .white
        }
        return Color(uiColor: theme.chromeForegroundColor).opacity(theme == .whiteOnBlack ? 0.92 : 0.88)
    }

    private func accessibilityHint(for key: ExtraKey) -> String {
        switch key {
        case .ctrl:
            return "Double tap to lock Control. Single tap applies it to the next key."
        case .alt:
            return "Double tap to lock Alt. Single tap applies it to the next key."
        default:
            return "Double tap to send \(key.accessibilityName) to terminal"
        }
    }

    private func accessibilityValue(for key: ExtraKey) -> String {
        switch modifierMode(for: key) {
        case .inactive:
            return "inactive"
        case .armed:
            return "armed"
        case .locked:
            return "locked"
        }
    }
}

enum ExtraKey: String, CaseIterable, Identifiable {
    case esc
    case tab
    case ctrl
    case alt
    case home
    case end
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
    case f1
    case f2
    case f3
    case f4
    case f5
    case f6
    case f7
    case f8
    case f9
    case f10
    case f11
    case f12

    var id: String { rawValue }

    static let defaultKeys: [ExtraKey] = [.esc, .tab, .ctrl, .alt, .up, .down, .left, .right, .pipe]

    var label: String {
        switch self {
        case .esc: return "Esc"
        case .tab: return "Tab"
        case .ctrl: return "Ctrl"
        case .alt: return "Alt"
        case .home: return "Home"
        case .end: return "End"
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
        case .f1: return "F1"
        case .f2: return "F2"
        case .f3: return "F3"
        case .f4: return "F4"
        case .f5: return "F5"
        case .f6: return "F6"
        case .f7: return "F7"
        case .f8: return "F8"
        case .f9: return "F9"
        case .f10: return "F10"
        case .f11: return "F11"
        case .f12: return "F12"
        }
    }

    /// Escape sequence to send to terminal.
    var escapeSequence: [UInt8] {
        switch self {
        case .esc: return [0x1B]
        case .tab: return [0x09]
        case .ctrl, .alt: return [] // Modifiers, handled separately
        case .home: return [0x1B, 0x5B, 0x48]
        case .end: return [0x1B, 0x5B, 0x46]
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
        case .f1: return [0x1B, 0x4F, 0x50]
        case .f2: return [0x1B, 0x4F, 0x51]
        case .f3: return [0x1B, 0x4F, 0x52]
        case .f4: return [0x1B, 0x4F, 0x53]
        case .f5: return [0x1B, 0x5B, 0x31, 0x35, 0x7E]
        case .f6: return [0x1B, 0x5B, 0x31, 0x37, 0x7E]
        case .f7: return [0x1B, 0x5B, 0x31, 0x38, 0x7E]
        case .f8: return [0x1B, 0x5B, 0x31, 0x39, 0x7E]
        case .f9: return [0x1B, 0x5B, 0x32, 0x30, 0x7E]
        case .f10: return [0x1B, 0x5B, 0x32, 0x31, 0x7E]
        case .f11: return [0x1B, 0x5B, 0x32, 0x33, 0x7E]
        case .f12: return [0x1B, 0x5B, 0x32, 0x34, 0x7E]
        }
    }

    var accessibilityName: String {
        switch self {
        case .esc: return "Escape"
        case .tab: return "Tab"
        case .ctrl: return "Control"
        case .alt: return "Alt"
        case .home: return "Home"
        case .end: return "End"
        case .up: return "Arrow Up"
        case .down: return "Arrow Down"
        case .left: return "Arrow Left"
        case .right: return "Arrow Right"
        case .pipe: return "Pipe"
        case .tilde: return "Tilde"
        case .slash: return "Slash"
        case .dash: return "Dash"
        case .hash: return "Hash"
        case .pageUp: return "Page Up"
        case .pageDown: return "Page Down"
        case .f1: return "Function 1"
        case .f2: return "Function 2"
        case .f3: return "Function 3"
        case .f4: return "Function 4"
        case .f5: return "Function 5"
        case .f6: return "Function 6"
        case .f7: return "Function 7"
        case .f8: return "Function 8"
        case .f9: return "Function 9"
        case .f10: return "Function 10"
        case .f11: return "Function 11"
        case .f12: return "Function 12"
        }
    }
}

enum ExtraKeyPreset: String, CaseIterable, Identifiable {
    case standard
    case navigation
    case coding
    case functionRow

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "Standard"
        case .navigation: return "Navigation"
        case .coding: return "Coding"
        case .functionRow: return "Function Row"
        }
    }

    var detail: String {
        switch self {
        case .standard:
            return "Core shell controls with arrows and a pipe."
        case .navigation:
            return "Faster cursor movement with Home, End, and page navigation."
        case .coding:
            return "Common symbols for shell work, paths, and quick edits."
        case .functionRow:
            return "Keep F1 through F12 close for terminal apps and remote tools."
        }
    }

    var keys: [ExtraKey] {
        switch self {
        case .standard:
            return ExtraKey.defaultKeys
        case .navigation:
            return [.esc, .tab, .ctrl, .alt, .home, .end, .pageUp, .pageDown, .up, .down, .left, .right]
        case .coding:
            return [.esc, .tab, .ctrl, .alt, .pipe, .slash, .dash, .tilde, .hash, .home, .end]
        case .functionRow:
            return [.esc, .tab, .ctrl, .alt, .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12]
        }
    }
}

#Preview {
    ExtraKeysView(ctrlMode: .inactive, altMode: .inactive) { _, _ in }
}
