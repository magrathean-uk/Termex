import Foundation
import Observation
import TerminalKit

/// Everything the user types, pastes or taps for one terminal, on its way to the server.
///
/// The session's view model owns one, so the terminal and a key tray outside it share the armed modifiers
/// and the held line, and leaving the terminal keeps both. They stay in memory only, because the line can
/// hold a password. Views call the `handle` functions and show `state`, `lineModeStatus` and the two
/// questions (`View.terminalInputQuestions(_:)`); nothing else sends user input.
@MainActor @Observable
final class TerminalInputSession {
    /// A paste that waits for the user's consent, because its line breaks would act as Return.
    struct PasteQuestion: Equatable {
        let paste: TerminalPaste
        let lineCount: Int
        /// The first part of the text, with visible line breaks.
        let preview: String

        var title: String {
            lineCount > 1 ? "Paste \(lineCount) Lines?" : "Paste This Line?"
        }

        var message: String {
            "Each line break acts as Return, so the server can run every line at once.\n\n\(preview)"
        }
    }

    /// Key of the setting that switches the question before a paste off.
    nonisolated static let asksBeforePasteDefaultsKey = "terminal.asksBeforeMultiLinePaste"

    /// Toolbar Ctrl and Alt, and the text Force Line Mode holds.
    private(set) var state = TerminalInputModifierState()
    private(set) var pasteQuestion: PasteQuestion?

    @ObservationIgnored private let controller: TerminalController
    @ObservationIgnored private let settings: () -> TerminalRuntimeSettings
    @ObservationIgnored private let isConnected: () -> Bool
    @ObservationIgnored private let asksBeforePaste: () -> Bool
    @ObservationIgnored private let send: (ArraySlice<UInt8>) -> Void

    /// `settings`, `isConnected` and `asksBeforePaste` are read at every key, so a change applies at once.
    /// `send` gets the bytes for the server, never an empty chunk.
    init(
        controller: TerminalController,
        settings: @escaping () -> TerminalRuntimeSettings,
        isConnected: @escaping () -> Bool,
        asksBeforePaste: @escaping () -> Bool = {
            UserDefaults.standard.object(forKey: TerminalInputSession.asksBeforePasteDefaultsKey) as? Bool ?? true
        },
        send: @escaping (ArraySlice<UInt8>) -> Void
    ) {
        self.controller = controller
        self.settings = settings
        self.isConnected = isConnected
        self.asksBeforePaste = asksBeforePaste
        self.send = send
    }

    // MARK: Input

    /// Bytes from the terminal view: typed text, keys and the terminal's own replies.
    func handleInput(_ data: ArraySlice<UInt8>) {
        let (bytes, submittedByEncodedEnter) = update { state in
            let bytes = TerminalInputRouter.applyTypedInput(
                data,
                state: &state,
                settings: settings(),
                canSubmit: isConnected(),
                bracketedPaste: controller.isBracketedPasteModeActive
            )
            return (bytes, state.takeEncodedEnterSubmission())
        }
        deliver(bytes)
        if submittedByEncodedEnter {
            controller.noteLineSubmitted()
        }
    }

    /// Returns true when the paste went to the session now; false when Force Line Mode holds it or the user
    /// is asked first.
    func handlePaste(_ paste: TerminalPaste) -> Bool {
        if !paste.bracketed, !settings().forceLineMode, isConnected(), asksBeforePaste() {
            let bytes = paste.sanitizedBytes
            if bytes.contains(0x0D) {
                pasteQuestion = PasteQuestion(
                    paste: paste,
                    lineCount: TerminalInputPreview.lineCount(of: bytes),
                    preview: TerminalInputPreview.text(for: bytes)
                )
                return false
            }
        }
        return route(paste)
    }

    /// A key of the extra keys tray.
    func handleKey(_ key: ExtraKey, lock: Bool) {
        let bytes = update { state in
            TerminalInputRouter.applyExtraKey(
                key,
                lock: lock,
                state: &state,
                settings: settings(),
                applicationCursor: controller.usesApplicationCursorKeys
            )
        }
        deliver(bytes ?? [])
    }

    /// A snippet's payload (see `snippetPayload`). It takes the route of typed input, so that it cannot
    /// overtake a held line.
    func handleSnippet(_ payload: String) {
        deliver(update { state in
            TerminalInputRouter.applySnippet(
                payload,
                bracketedPaste: controller.isBracketedPasteModeActive,
                state: &state,
                settings: settings()
            )
        })
    }

    // MARK: Questions

    /// Pastes the text the user has just seen. The modes are read again, because they can have changed
    /// while the question was open.
    func confirmPaste(_ question: PasteQuestion) {
        pasteQuestion = nil
        let bracketed = controller.isBracketedPasteModeActive
        if route(question.paste.withBracketedMode(bracketed)), !bracketed {
            // The terminal view registers a paste itself only when it goes out at once.
            controller.noteLineSubmitted()
        }
    }

    func cancelPaste() {
        if pasteQuestion != nil { pasteQuestion = nil }
    }

    /// True when Force Line Mode was switched off while it held text. No Return would send that text now, and
    /// it would come back with the next Return after the mode is switched on again.
    var hasLeftoverLine: Bool {
        state.isHoldingLine && !settings().forceLineMode && isConnected()
    }

    /// The question about the leftover text. It does not print the text, which can be a password.
    var leftoverLineMessage: String {
        let lines = TerminalInputPreview.lineCount(of: state.heldBytes)
        return "Line mode is off now, but \(lines == 1 ? "1 line" : "\(lines) lines") typed or pasted before "
            + "\(lines == 1 ? "has" : "have") not been sent. The text can be a password, so it is not shown."
    }

    /// The same question with the text, for when the user asks to see it.
    var leftoverLineTextMessage: String {
        "Line mode is off now, but this text was typed or pasted before and has not been sent:\n\n"
            + TerminalInputPreview.text(for: state.heldBytes)
    }

    /// The leftover line, for `HeldTextReveal`.
    var leftoverLineStatus: ExtraKeyLineModeStatus {
        ExtraKeyLineModeStatus(
            heldText: TerminalInputPreview.text(for: state.heldBytes),
            heldLineID: state.heldLineID
        )
    }

    /// Sends the leftover text as it is, without a Return.
    func sendLeftoverLine() {
        guard hasLeftoverLine else { return }
        let bracketed = controller.isBracketedPasteModeActive
        let bytes = update { $0.takeHeldLine(bracketedPaste: bracketed) }
        deliver(bytes[...])
        if !bracketed, bytes.contains(0x0D) {
            controller.noteLineSubmitted()
        }
    }

    func discardLeftoverLine() {
        guard hasLeftoverLine else { return }
        _ = update { $0.takeHeldLine(bracketedPaste: false) }
    }

    // MARK: Display

    /// What the extra keys tray shows about Force Line Mode.
    var lineModeStatus: ExtraKeyLineModeStatus {
        guard settings().forceLineMode else { return ExtraKeyLineModeStatus() }
        let held = state.heldBytes
        return ExtraKeyLineModeStatus(
            isEnabled: true,
            isHolding: state.isHoldingLine,
            droppedKeyHint: state.droppedKeyWhileHoldingLine,
            notSentHint: state.keptLineWhileDisconnected,
            heldLines: TerminalInputPreview.lineCount(of: held),
            heldText: held.isEmpty ? nil : TerminalInputPreview.text(for: held),
            heldLineID: state.heldLineID
        )
    }

    /// Forgets the modifiers, the held line and an open question, when the user ends the session.
    func reset() {
        _ = update { $0 = TerminalInputModifierState() }
        cancelPaste()
    }

    private func route(_ paste: TerminalPaste) -> Bool {
        let bytes = update { TerminalInputRouter.applyPaste(paste, state: &$0, settings: settings()) }
        deliver(bytes)
        return !bytes.isEmpty
    }

    private func deliver(_ bytes: ArraySlice<UInt8>) {
        guard !bytes.isEmpty else { return }
        send(bytes)
    }

    /// Changes the state in one step, and only when something differs: the terminal's replies come through
    /// here while it draws, and an unchanged write would make every view of the state draw again.
    private func update<Result>(_ change: (inout TerminalInputModifierState) -> Result) -> Result {
        var changed = state
        let result = change(&changed)
        if changed != state { state = changed }
        return result
    }
}

/// Bytes that wait to be sent, as text for the user to check.
enum TerminalInputPreview {
    static let lineLimit = 8
    static let characterLimit = 400

    /// Lines in the text; a break at the end does not start another one.
    static func lineCount(of bytes: [UInt8]) -> Int {
        guard let last = bytes.last else { return 0 }
        var breaks = 0
        var previous: UInt8 = 0
        for byte in bytes {
            if byte == 0x0D || (byte == 0x0A && previous != 0x0D) { breaks += 1 }
            previous = byte
        }
        return last == 0x0D || last == 0x0A ? breaks : breaks + 1
    }

    /// The first part of the text, ending in an ellipsis when there is more. Line breaks, Alt keys and
    /// control characters are made visible, and a character that reorders text cannot disguise the rest.
    static func text(for bytes: [UInt8]) -> String {
        let byteLimit = characterLimit * 4
        var output = String.UnicodeScalarView()
        var lines = 1
        var count = 0
        var previous: Unicode.Scalar?
        for scalar in String(decoding: bytes.prefix(byteLimit), as: UTF8.self).unicodeScalars {
            defer { previous = scalar }
            if scalar == "\n", previous == "\r" { continue }
            guard lines <= lineLimit, count < characterLimit else {
                output.append("\u{2026}")
                return String(output)
            }
            count += 1
            switch scalar {
            case "\r", "\n":
                output.append(contentsOf: "\u{21B5}\n".unicodeScalars)
                lines += 1
            case "\t":
                output.append(scalar)
            case "\u{1B}":
                output.append("\u{2325}")
            default:
                let isHidden = scalar.value < 0x20 || scalar.value == 0x7F || scalar.properties.isBidiControl
                output.append(isHidden ? "\u{FFFD}" : scalar)
            }
        }
        if bytes.count > byteLimit { output.append("\u{2026}") }
        return String(output)
    }
}
