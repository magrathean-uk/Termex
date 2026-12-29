import Foundation
import SwiftUI

/// The one list of terminal commands. Settings > Hardware Keyboard, the iPad menu bar and the
/// focused terminal all read it, so a listed shortcut is a bound shortcut.
enum TerminalCommand: String, CaseIterable, Identifiable {
    case sendEscape
    case reconnect
    case closeTerminal
    case search
    case forwards
    case exportDiagnostics
    case clearScreen
    case clearScrollback
    case resetTerminal
    case previousSession
    case nextSession

    var id: String { rawValue }

    /// Name in Settings and, for commands without a context-specific name, in the menu.
    var title: String {
        switch self {
        case .sendEscape: "Send Escape"
        case .reconnect: "Reconnect"
        case .closeTerminal: "Close Pane or Leave Terminal"
        case .search: "Search Transcript"
        case .forwards: "Forwards"
        case .exportDiagnostics: "Export Diagnostics"
        case .clearScreen: "Clear Screen"
        case .clearScrollback: "Clear Scrollback"
        case .resetTerminal: "Reset Terminal"
        case .previousSession: "Previous Session"
        case .nextSession: "Next Session"
        }
    }

    var key: KeyEquivalent? {
        switch self {
        case .sendEscape: .escape
        case .reconnect: "r"
        case .closeTerminal: "w"
        case .search: "f"
        case .forwards: "f"
        case .exportDiagnostics: "e"
        case .clearScreen: "k"
        case .clearScrollback: "k"
        case .resetTerminal: nil
        case .previousSession: "["
        case .nextSession: "]"
        }
    }

    var modifiers: EventModifiers {
        switch self {
        case .sendEscape: []
        case .reconnect, .closeTerminal, .search, .clearScreen: .command
        case .forwards, .exportDiagnostics, .previousSession, .nextSession: [.command, .shift]
        case .clearScrollback: [.command, .option]
        case .resetTerminal: []
        }
    }

    /// Escape is routed by the terminal screen (a modal first), not by the menu bar.
    var appearsInMenu: Bool { self != .sendEscape }

    /// The shortcut as the menu bar binds it. Nil when the command has none.
    var shortcut: KeyboardShortcut? {
        guard appearsInMenu, let key else { return nil }
        return KeyboardShortcut(key, modifiers: modifiers)
    }

    /// Text such as "Cmd-Shift-F" for Settings. Nil when there is no shortcut.
    var shortcutLabel: String? {
        guard let key else { return nil }
        if key == .escape { return "Esc" }
        var parts: [String] = []
        if modifiers.contains(.command) { parts.append("Cmd") }
        if modifiers.contains(.control) { parts.append("Ctrl") }
        if modifiers.contains(.option) { parts.append("Option") }
        if modifiers.contains(.shift) { parts.append("Shift") }
        parts.append(String(key.character).uppercased())
        return parts.joined(separator: "-")
    }

    /// Commands Settings lists: exactly those that have a binding.
    static var advertised: [TerminalCommand] {
        allCases.filter { $0.shortcutLabel != nil }
    }

    /// Commands in the menu bar, with or without a shortcut.
    static var menuItems: [TerminalCommand] {
        allCases.filter(\.appearsInMenu)
    }

    /// What this command does in the Settings list, which cannot know the current context.
    var settingsDetail: String {
        switch self {
        case .sendEscape: "Closes an open sheet first, otherwise sends Escape"
        case .closeTerminal: "Disconnect and Close Pane in a workspace, or Leave Terminal in full screen (the session keeps running)"
        case .search, .forwards, .exportDiagnostics, .previousSession, .nextSession: "\(title) (full-screen terminal)"
        case .clearScreen: "Clear Screen (history kept)"
        case .clearScrollback: "Clear Scrollback (screen kept)"
        default: title
        }
    }
}

/// The commands the focused terminal can run right now. A missing handler disables the menu item.
struct TerminalCommandActions {
    var closeTitle: String
    var handlers: [TerminalCommand: () -> Void]

    /// Nothing is offered behind a sheet or prompt, or while App Lock covers the window: the lock does not
    /// cover the menu bar, and its commands act on the terminal behind it.
    @MainActor
    static func offered(
        closeTitle: String,
        isBlocked: Bool,
        isLocked: Bool,
        handlers: @MainActor () -> [TerminalCommand: () -> Void]
    ) -> TerminalCommandActions {
        TerminalCommandActions(closeTitle: closeTitle, handlers: isBlocked || isLocked ? [:] : handlers())
    }

    func title(for command: TerminalCommand) -> String {
        command == .closeTerminal ? closeTitle : command.title
    }

    func isEnabled(_ command: TerminalCommand) -> Bool {
        handlers[command] != nil
    }

    func perform(_ command: TerminalCommand) {
        handlers[command]?()
    }
}

private struct TerminalCommandActionsKey: FocusedValueKey {
    typealias Value = TerminalCommandActions
}

extension FocusedValues {
    var terminalCommands: TerminalCommandActions? {
        get { self[TerminalCommandActionsKey.self] }
        set { self[TerminalCommandActionsKey.self] = newValue }
    }
}

/// The Terminal menu on iPad and for external keyboards. The shortcuts live here and nowhere else.
struct TerminalCommandMenu: Commands {
    @FocusedValue(\.terminalCommands) private var actions

    var body: some Commands {
        CommandMenu("Terminal") {
            ForEach(TerminalCommand.menuItems) { command in
                Button(actions?.title(for: command) ?? command.title) {
                    actions?.perform(command)
                }
                .keyboardShortcut(command.shortcut)
                .disabled(!(actions?.isEnabled(command) ?? false))
            }
        }
    }
}

/// The order in which the previous and next session commands go through the running sessions.
enum TerminalSessionOrder {
    /// The session `step` places from `id`, going round at the ends. Nil when there is no other one.
    static func neighbour(of id: UUID, in sessions: [UUID], step: Int) -> UUID? {
        guard sessions.count > 1, let index = sessions.firstIndex(of: id) else { return nil }
        return sessions[(index + step + sessions.count) % sessions.count]
    }
}

/// What Escape does. A modal that is up takes it; otherwise it reaches the terminal once.
enum TerminalEscapeRoute: Equatable {
    case dismissModal
    case passToTerminal

    static func route(modalActive: Bool) -> TerminalEscapeRoute {
        modalActive ? .dismissModal : .passToTerminal
    }
}
