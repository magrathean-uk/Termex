import SwiftUI
import UIKit

/// Floating accessory bar with extra terminal keys.
struct ExtraKeysView: View {
    let ctrlMode: TerminalModifierMode
    let altMode: TerminalModifierMode
    let onHideKeyboard: (() -> Void)?
    let onKey: (ExtraKey, Bool) -> Void
    @ScaledMetric(relativeTo: .body) private var extraKeyHeight: CGFloat = 36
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
        GeometryReader { proxy in
            let hasHideButton = onHideKeyboard != nil
            let gapWidth: CGFloat = hasHideButton ? 8 : 0
            let reservedWidth: CGFloat = hasHideButton ? hideKeyboardSlotWidth + gapWidth : 0
            let barWidth = max(0, proxy.size.width - reservedWidth)

            GlassEffectContainer(spacing: gapWidth) {
                HStack(alignment: .center, spacing: gapWidth) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 2) {
                            ForEach(activeKeys) { key in
                                extraKeyButton(for: key)
                            }
                        }
                        .padding(.horizontal, 6)
                    }
                    .scrollDismissesKeyboard(.never)
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .mask(extraKeyFadeMask)
                    .frame(width: barWidth, height: barHeight)
                    .glassEffect(.regular, in: .capsule)
                    .contentShape(Rectangle())

                    if let onHideKeyboard {
                        hideKeyboardSlot(onHideKeyboard)
                            .frame(width: hideKeyboardSlotWidth, height: barHeight)
                    }
                }
                .frame(width: proxy.size.width, height: barHeight, alignment: .leading)
            }
        }
        .frame(height: barHeight)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(uiColor: theme.backgroundColor))
        .environment(\.colorScheme, theme.preferredChromeColorScheme)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Extra terminal keys")
        .accessibilityIdentifier("terminal.extraKeys")
    }

    /// The glass bar is one key row plus a small inset, so the whole accessory
    /// keeps its previous height.
    private var barHeight: CGFloat { extraKeyHeight + 8 }

    private var hideKeyboardSlotWidth: CGFloat { barHeight }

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

    private func extraKeyButton(for key: ExtraKey) -> some View {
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
        let mode = modifierMode(for: key)

        return HStack(spacing: 3) {
            Text(key.label)
                .font(TermexDesign.Typography.body.monospaced())
            if mode == .locked {
                Image(systemName: "lock.fill")
                    .font(TermexDesign.Typography.caption)
            }
        }
        .padding(.horizontal, 8)
        .frame(minWidth: 44, minHeight: extraKeyHeight)
        .foregroundStyle(mode.isActive ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .background {
            if mode.isActive {
                Capsule().fill(Color.accentColor)
            }
        }
        .contentShape(.capsule)
        .gesture(doubleTap.exclusively(before: singleTap))
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(key.accessibilityName)
        .accessibilityHint(accessibilityHint(for: key))
        .accessibilityValue(accessibilityValue(for: key))
        .accessibilityIdentifier("terminal.extraKey.\(key.rawValue)")
    }

    private func hideKeyboardSlot(_ onHideKeyboard: @escaping () -> Void) -> some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {}

            Button {
                hapticGenerator.impactOccurred()
                onHideKeyboard()
            } label: {
                Label("Hide Keyboard", systemImage: "keyboard.chevron.compact.down")
                    .labelStyle(.iconOnly)
                    .frame(width: barHeight, height: barHeight)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityHint("Hides the keyboard")
            .accessibilityIdentifier("terminal.extraKey.hideKeyboard")
        }
    }

    private var extraKeyFadeMask: some View {
        LinearGradient(
            stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: 0.9),
                .init(color: .black.opacity(0.2), location: 1),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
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
