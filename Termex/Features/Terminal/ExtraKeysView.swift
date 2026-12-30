import Foundation
import SwiftUI
import UIKit

/// What the accessory bar shows about Force Line Mode.
struct ExtraKeyLineModeStatus: Equatable {
    var isEnabled = false
    /// True while text is held locally until Return.
    var isHolding = false
    /// True when the latest Tab, arrow, editing or function key was ignored because text is held.
    var droppedKeyHint = false
    /// True when the latest Return found no connection and the text is still held.
    var notSentHint = false
    var heldLines = 0
    /// The first part of the held text (`TerminalInputPreview`). The tray shows it only on request, because
    /// it can be a password that the server does not echo.
    var heldText: String?
    /// The line that `heldText` belongs to.
    var heldLineID: UUID?

    var message: String? {
        guard isEnabled else { return nil }
        if isHolding && notSentHint {
            return "Line mode: not connected, so the held text was not sent"
        }
        if isHolding && droppedKeyHint {
            return "Tab and arrow keys are ignored while line mode holds text"
        }
        if isHolding && heldLines > 1 {
            return "Line mode: holding \(heldLines) lines, sent on Return"
        }
        return isHolding
            ? "Line mode: holding input, sent on Return"
            : "Line mode: input sent on Return"
    }
}

/// The user's request to see the held text. It counts for the line it was made for: the next one can be the
/// password that this one asks for, so it starts hidden.
struct HeldTextReveal {
    private var lineID: UUID?

    func shows(_ status: ExtraKeyLineModeStatus) -> Bool {
        status.heldText != nil && lineID != nil && lineID == status.heldLineID
    }

    mutating func toggle(for status: ExtraKeyLineModeStatus) {
        lineID = shows(status) ? nil : status.heldLineID
    }

    /// Ends the request when the app is no longer in front, so that a password is not in the picture that the
    /// app switcher keeps. Coming back does not bring it back.
    mutating func sceneChanged(to phase: ScenePhase) {
        if phase != .active { lineID = nil }
    }
}

/// Files target carried by the accessory row: transfer progress plus the file actions.
struct ExtraKeysFilesControl {
    var transfersAvailable: Bool
    /// Aggregate progress 0...1 while a transfer runs; nil otherwise.
    var progress: Double?
    /// True once the shell has reported its folder, so shell integration works.
    var reportsFolder: Bool
    var onUpload: () -> Void
    var onBrowse: () -> Void
    var onQueue: () -> Void
    var onShellIntegration: () -> Void
}

/// Pure rules for the tray, shared by the terminal and the Settings preview.
enum ExtraKeyLayout {
    /// Key height at the default text size.
    static let nominalKeyHeight: CGFloat = 36
    /// Glass bar = key row plus this inset.
    static let barInset: CGFloat = 8
    /// Padding above and below the bar.
    static let verticalPadding: CGFloat = 4
    /// Whole accessory row at the default text size (52 points).
    static let nominalAccessoryHeight: CGFloat = nominalKeyHeight + barInset + verticalPadding * 2

    /// Key for the per-device "collapse the accessory row" choice.
    static let collapsedDefaultsKey = "terminal.accessoryRowCollapsed"

    /// Collapsing applies only while a hardware keyboard is attached, so touch-only users keep their keys.
    static func isAccessoryVisible(collapsed: Bool, hardwareKeyboardConnected: Bool) -> Bool {
        !(collapsed && hardwareKeyboardConnected)
    }

    /// Saved ids to keys: unknown and repeated ids are dropped, order kept. An empty list means no
    /// extra keys; the defaults apply only when nothing has been saved (`AppSettings` seeds them).
    static func resolve(ids: [String]) -> [ExtraKey] {
        var seen = Set<ExtraKey>()
        return ids.compactMap { ExtraKey(rawValue: $0) }.filter { seen.insert($0).inserted }
    }

    /// The Settings row counts the keys that the tray shows, not the saved ids.
    static func enabledSummary(ids: [String]) -> String {
        "\(resolve(ids: ids).count) enabled"
    }

    static func isArrow(_ key: ExtraKey) -> Bool {
        [.up, .down, .left, .right].contains(key)
    }

    /// Only Ctrl and Alt lock.
    static func isLockable(_ key: ExtraKey) -> Bool {
        key == .ctrl || key == .alt
    }

    /// Keys that repeat while held.
    static func repeatsWhenHeld(_ key: ExtraKey) -> Bool {
        isArrow(key) || key == .pageUp || key == .pageDown
    }

    /// Consecutive arrow keys form one group; every other key is a group of its own.
    static func groups(_ keys: [ExtraKey]) -> [[ExtraKey]] {
        var result: [[ExtraKey]] = []
        for key in keys {
            if isArrow(key), let last = result.last, let first = last.first, isArrow(first) {
                result[result.count - 1].append(key)
            } else {
                result.append([key])
            }
        }
        return result
    }
}

/// Tells the second tap of a double tap on Ctrl or Alt from a first tap. The first tap acts at once: a
/// key typed straight after it must already find the modifier armed.
struct ModifierTapTracker {
    enum Action {
        case toggle
        case lock
        case ignore
    }

    /// Longest pause between the two taps of a double tap.
    static let doubleTapInterval: TimeInterval = 0.4

    private var firstTap: (key: ExtraKey, mode: TerminalModifierMode, time: TimeInterval)?

    /// `mode` is the mode of `key` just before this tap.
    mutating func tap(_ key: ExtraKey, mode: TerminalModifierMode, at time: TimeInterval) -> Action {
        if let first = firstTap, first.key == key, time - first.time <= Self.doubleTapInterval {
            switch (first.mode, mode) {
            case (.inactive, .armed), (.armed, .inactive):
                firstTap = nil
                return .lock
            case (.locked, .inactive):
                // The first tap has unlocked the key; the second does not arm it again.
                firstTap = nil
                return .ignore
            default:
                // A typed key has used the modifier in between, so this is a new first tap.
                break
            }
        }
        firstTap = (key: key, mode: mode, time: time)
        return .toggle
    }
}

/// A held button can send its action on release, even after the repeat task has stopped.
struct RepeatingKeyPress {
    private var key: ExtraKey?
    private var repeatedAt: TimeInterval?

    mutating func begin(_ key: ExtraKey) {
        self.key = key
        repeatedAt = nil
    }

    mutating func didRepeat(at time: TimeInterval) {
        repeatedAt = time
    }

    mutating func consumesRelease(for key: ExtraKey, at time: TimeInterval) -> Bool {
        guard key == self.key, let repeatedAt else { return false }
        self.repeatedAt = nil
        return time - repeatedAt < 0.25
    }
}

/// Reports when a key goes down and up again, without changing how it looks.
private struct RepeatingKeyStyle: ButtonStyle {
    let onPress: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, isPressed in
                onPress(isPressed)
            }
    }
}

/// Floating accessory bar with extra terminal keys.
struct ExtraKeysView: View {
    let ctrlMode: TerminalModifierMode
    let altMode: TerminalModifierMode
    let lineMode: ExtraKeyLineModeStatus
    let onHideKeyboard: (() -> Void)?
    let filesControl: ExtraKeysFilesControl?
    let onKey: (ExtraKey, Bool) -> Void
    @ScaledMetric(relativeTo: .body) private var extraKeyHeight: CGFloat = ExtraKeyLayout.nominalKeyHeight
    @State private var hasMoreToTheRight = false
    @State private var repeatTask: Task<Void, Never>?
    @State private var repeatingPress = RepeatingKeyPress()
    @State private var modifierTaps = ModifierTapTracker()
    @State private var heldTextReveal = HeldTextReveal()
    @Environment(\.scenePhase) private var scenePhase
    private var settings = AppSettings.shared
    private var theme: TerminalColorScheme { settings.terminalColorScheme }

    private let hapticGenerator = UIImpactFeedbackGenerator(style: .light)

    init(
        ctrlMode: TerminalModifierMode,
        altMode: TerminalModifierMode,
        lineMode: ExtraKeyLineModeStatus = ExtraKeyLineModeStatus(),
        onHideKeyboard: (() -> Void)? = nil,
        filesControl: ExtraKeysFilesControl? = nil,
        onKey: @escaping (ExtraKey, Bool) -> Void
    ) {
        self.ctrlMode = ctrlMode
        self.altMode = altMode
        self.lineMode = lineMode
        self.onHideKeyboard = onHideKeyboard
        self.filesControl = filesControl
        self.onKey = onKey
    }

    /// The saved keys in saved order. An empty saved set is shown as empty, as Settings shows it.
    var activeKeys: [ExtraKey] {
        ExtraKeyLayout.resolve(ids: settings.extraKeyIDs)
    }

    var body: some View {
        VStack(spacing: 4) {
            if let message = lineMode.message {
                lineModeRow(message)
            }
            keyRow
        }
        .padding(.horizontal, 8)
        .padding(.vertical, ExtraKeyLayout.verticalPadding)
        .background(Color(uiColor: theme.backgroundColor))
        .environment(\.colorScheme, theme.preferredChromeColorScheme)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Extra terminal keys")
        .accessibilityIdentifier("terminal.extraKeys")
        .onDisappear { cancelRepeat() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { cancelRepeat() }
            // Without animation, so that the app switcher picture has no half-faded text.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { heldTextReveal.sceneChanged(to: phase) }
        }
    }

    /// The note about Force Line Mode and, on request, the text it holds. The held text gets at most two
    /// lines here, so that the terminal keeps its rows as far as possible.
    private func lineModeRow(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(message)
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("terminal.extraKeys.lineMode")
                if lineMode.heldText != nil {
                    Button {
                        heldTextReveal.toggle(for: lineMode)
                    } label: {
                        Text(heldTextReveal.shows(lineMode) ? "Hide Text" : "Show Text")
                            .font(TermexDesign.Typography.caption)
                            // Easier to hit than one line of small text.
                            .contentShape(Rectangle().inset(by: -12))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityHint("Shows or hides the text that Return sends")
                    .accessibilityIdentifier("terminal.extraKeys.heldTextToggle")
                }
            }
            if heldTextReveal.shows(lineMode), let heldText = lineMode.heldText {
                Text(verbatim: heldText.replacingOccurrences(of: "\n", with: " "))
                    .font(TermexDesign.Typography.caption.monospaced())
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("terminal.extraKeys.heldText")
            }
        }
        .padding(.horizontal, 4)
    }

    private var keyRow: some View {
        GeometryReader { proxy in
            let slotCount = (onHideKeyboard != nil ? 1 : 0) + (filesControl != nil ? 1 : 0)
            let hasHideButton = slotCount > 0
            let gapWidth: CGFloat = hasHideButton ? 8 : 0
            let reservedWidth: CGFloat = CGFloat(slotCount) * (hideKeyboardSlotWidth + gapWidth)
            let barWidth = max(0, proxy.size.width - reservedWidth)
            let keys = activeKeys

            GlassEffectContainer(spacing: gapWidth) {
                HStack(alignment: .center, spacing: gapWidth) {
                    if !keys.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 2) {
                                ForEach(Array(ExtraKeyLayout.groups(keys).enumerated()), id: \.offset) { _, group in
                                    HStack(spacing: 0) {
                                        ForEach(group) { key in
                                            extraKeyButton(for: key)
                                        }
                                    }
                                    .padding(.horizontal, group.count > 1 ? 4 : 0)
                                }
                            }
                            .padding(.horizontal, 6)
                        }
                        .scrollDismissesKeyboard(.never)
                        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                        .onScrollGeometryChange(for: Bool.self) { geometry in
                            geometry.contentOffset.x + geometry.containerSize.width
                                < geometry.contentSize.width - 1
                        } action: { _, more in
                            hasMoreToTheRight = more
                        }
                        .mask(extraKeyFadeMask)
                        .frame(width: barWidth, height: barHeight)
                        .glassEffect(.regular, in: .capsule)
                        .contentShape(Rectangle())
                    } else if hasHideButton {
                        Spacer(minLength: 0)
                    }

                    if let onHideKeyboard {
                        hideKeyboardSlot(onHideKeyboard)
                            .frame(width: hideKeyboardSlotWidth, height: barHeight)
                    }

                    if let filesControl {
                        filesSlot(filesControl)
                            .frame(width: hideKeyboardSlotWidth, height: barHeight)
                    }
                }
                .frame(width: proxy.size.width, height: barHeight, alignment: .leading)
            }
        }
        .frame(height: barHeight)
    }

    /// The glass bar is one key row plus a small inset, so the whole accessory
    /// keeps its previous height.
    private var barHeight: CGFloat { extraKeyHeight + ExtraKeyLayout.barInset }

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

    private func send(_ key: ExtraKey, lock: Bool) {
        hapticGenerator.impactOccurred()
        onKey(key, lock)
    }

    private func tapModifier(_ key: ExtraKey) {
        switch modifierTaps.tap(key, mode: modifierMode(for: key), at: ProcessInfo.processInfo.systemUptime) {
        case .toggle:
            send(key, lock: false)
        case .lock:
            send(key, lock: true)
        case .ignore:
            break
        }
    }

    /// Lifting the finger after a hold also runs the button's action. The hold has sent its keys already,
    /// so that action sends nothing, whether it runs before or after the press state changes. A tap on
    /// another key just after a repeat is a key of its own and is sent.
    private func tapRepeatingKey(_ key: ExtraKey) {
        guard !repeatingPress.consumesRelease(for: key, at: ProcessInfo.processInfo.systemUptime) else { return }
        send(key, lock: false)
    }

    private func startRepeat(_ key: ExtraKey) {
        stopRepeat()
        repeatingPress.begin(key)
        repeatTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            while !Task.isCancelled {
                repeatingPress.didRepeat(at: ProcessInfo.processInfo.systemUptime)
                send(key, lock: false)
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    private func stopRepeat() {
        repeatTask?.cancel()
        repeatTask = nil
    }

    private func cancelRepeat() {
        stopRepeat()
        repeatingPress = RepeatingKeyPress()
    }

    @ViewBuilder
    private func gestureTarget(_ content: some View, for key: ExtraKey) -> some View {
        if ExtraKeyLayout.isLockable(key) {
            content.onTapGesture { tapModifier(key) }
        } else if ExtraKeyLayout.repeatsWhenHeld(key) {
            // A tap is one event at once, so two rapid taps are two events; holding repeats. The press
            // state of a button ends when the finger lifts, and also when the tray scrolls.
            Button {
                tapRepeatingKey(key)
            } label: {
                content
            }
            .buttonStyle(RepeatingKeyStyle { isPressed in
                if isPressed {
                    startRepeat(key)
                } else {
                    stopRepeat()
                }
            })
        } else {
            content.onTapGesture { send(key, lock: false) }
        }
    }

    private func extraKeyButton(for key: ExtraKey) -> some View {
        let mode = modifierMode(for: key)

        let label = HStack(spacing: 3) {
            Text(key.label)
                .font(TermexDesign.Typography.body.monospaced())
            if mode == .locked {
                Image(systemName: "lock.fill")
                    .font(TermexDesign.Typography.caption)
            }
        }
        .padding(.horizontal, 8)
        .frame(minWidth: 44, minHeight: extraKeyHeight)
        // Locked is filled with a lock; armed (next key only) is outlined.
        .foregroundStyle(mode == .locked ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .background {
            if mode == .locked {
                Capsule().fill(Color.accentColor)
            } else if mode == .armed {
                Capsule().strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
        .contentShape(.capsule)

        return gestureTarget(label, for: key)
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
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .tint(.primary)
            .frame(width: barHeight, height: barHeight)
            .accessibilityHint("Hides the keyboard")
            .accessibilityIdentifier("terminal.extraKey.hideKeyboard")
        }
    }

    /// Files target at the trailing end: a native menu whose icon carries transfer progress.
    private func filesSlot(_ files: ExtraKeysFilesControl) -> some View {
        Menu {
            Button("Browse Files", systemImage: "folder", action: files.onBrowse)
                .disabled(!files.transfersAvailable)
                .accessibilityIdentifier("terminal.transfer.download")
            Button("Upload", systemImage: "arrow.up.doc", action: files.onUpload)
                .disabled(!files.transfersAvailable)
                .accessibilityIdentifier("terminal.transfer.upload")
            Button("Transfers", systemImage: "list.bullet", action: files.onQueue)
                .accessibilityIdentifier("terminal.transfer.queue")
            // It stays when the integration works: the sheet also removes it from the server.
            Button(
                files.reportsFolder ? "Shell Integration" : "Enable Shell Integration",
                systemImage: files.reportsFolder ? "checkmark.circle" : "questionmark.circle",
                action: files.onShellIntegration
            )
            .accessibilityIdentifier("terminal.transfer.cwdInfo")
        } label: {
            // The glass style adds its own space around the icon. A label of the full height would make the
            // button larger than its slot, and it would cover the note and Show Text above it.
            Image(systemName: "folder")
                .overlay {
                    if let progress = files.progress {
                        Gauge(value: progress, in: 0...1) { EmptyView() }
                            .gaugeStyle(.accessoryCircularCapacity)
                            .tint(.green)
                            .scaleEffect(0.55)
                            .fixedSize()
                            .allowsHitTesting(false)
                    }
                }
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .tint(.primary)
        .frame(width: barHeight, height: barHeight)
        .accessibilityLabel("Files")
        .accessibilityValue(files.progress.map { "Transfer \(Int(($0 * 100).rounded())) per cent" } ?? "")
        .accessibilityHint(
            files.transfersAvailable
                ? "Browse files, upload and transfers"
                : "Transfers are available after SSH authentication"
        )
        .accessibilityIdentifier("terminal.files.menu")
    }

    /// Fades the trailing edge only while more keys lie beyond it; at the end the last key is fully opaque.
    private var extraKeyFadeMask: some View {
        LinearGradient(
            stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: hasMoreToTheRight ? 0.9 : 1),
                .init(color: hasMoreToTheRight ? .black.opacity(0.2) : .black, location: 1),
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
            return "Sends \(key.accessibilityName) to the terminal"
        }
    }

    private func accessibilityValue(for key: ExtraKey) -> String {
        guard ExtraKeyLayout.isLockable(key) else { return "" }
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

    /// The key's bytes in the terminal's current cursor key mode: with application cursor keys on, arrows,
    /// Home and End are `ESC O` sequences.
    func sequence(applicationCursor: Bool) -> [UInt8] {
        switch self {
        case .up, .down, .left, .right, .home, .end:
            return applicationCursor ? [0x1B, 0x4F, escapeSequence[2]] : escapeSequence
        default:
            return escapeSequence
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
