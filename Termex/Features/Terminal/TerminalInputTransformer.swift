import Foundation
import TerminalKit

enum TerminalModifierMode: Equatable {
    case inactive
    case armed
    case locked

    var isActive: Bool {
        self != .inactive
    }
}

struct TerminalInputModifierState: Equatable {
    enum Modifier {
        case ctrl
        case alt
    }

    private(set) var ctrlMode: TerminalModifierMode = .inactive
    private(set) var altMode: TerminalModifierMode = .inactive
    private var pendingLine = PendingLine()

    mutating func activate(_ modifier: Modifier, lock: Bool = false) {
        switch modifier {
        case .ctrl:
            ctrlMode = nextMode(for: ctrlMode, lock: lock)
        case .alt:
            altMode = nextMode(for: altMode, lock: lock)
        }
    }

    private func nextMode(for current: TerminalModifierMode, lock: Bool) -> TerminalModifierMode {
        if lock {
            return current == .locked ? .inactive : .locked
        }
        return current.isActive ? .inactive : .armed
    }

    /// Force Line Mode: hold what the user types and pastes locally until Enter.
    ///
    /// Typed bytes:
    /// - CR or LF sends the pending line followed by that byte (`PendingLine.take`).
    /// - DEL or BS deletes the last pending byte; any other control byte (including a lone ESC, the
    ///   Esc key, and the ESC that starts Alt+printable) clears the pending line and is sent at once.
    /// - Escape sequences are parsed as one unit (`LineModeEscape`), including one with an extra
    ///   leading ESC from the armed toolbar Alt key. Cursor, editing and function keys are dropped and
    ///   the pending line is kept: a local line has no remote cursor to move. Every other complete
    ///   sequence (terminal replies such as CPR, DA, DSR, OSC and DCS answers) is sent unchanged at once
    ///   and the pending line is kept. `ESC [ 200 ~` ... `ESC [ 201 ~` in the bytes (a paste delivered
    ///   as input by a view without a paste handler) is treated like `appendLineModePaste`.
    /// - Anything else joins the pending line.
    mutating func appendLineMode(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var output: [UInt8] = []
        var i = bytes.startIndex
        let end = bytes.endIndex
        while i < end {
            let byte = bytes[i]
            if byte == 0x1B, let unit = LineModeEscape.parse(bytes, at: i) {
                switch unit.kind {
                case .key, .pasteEnd:
                    i = unit.end
                case .reply:
                    output.append(contentsOf: bytes[i..<unit.end])
                    i = unit.end
                case .pasteStart:
                    let close = LineModeEscape.firstIndex(of: BracketedPaste.endSequence, in: bytes, from: unit.end) ?? end
                    pendingLine.appendPasted(PasteSanitizer.sanitize(bytes[unit.end..<close]), bracketed: true)
                    i = min(close + BracketedPaste.endSequence.count, end)
                }
                continue
            }
            i += 1
            switch byte {
            case 0x0D, 0x0A:
                output.append(contentsOf: pendingLine.take())
                output.append(byte)
            case 0x7F, 0x08:
                pendingLine.deleteLast()
            case 0x00 ... 0x1F:
                pendingLine.clear()
                output.append(byte)
            default:
                pendingLine.appendTyped(byte)
            }
        }
        return output[output.startIndex...]
    }

    /// Force Line Mode: a clipboard paste joins the pending line as text, embedded CR and LF included,
    /// and nothing is sent until the user presses Enter. Escape sequences are stripped here, so the
    /// paste can neither inject control sequences nor forge the bracket's end marker.
    mutating func appendLineModePaste(_ paste: TerminalPaste) {
        pendingLine.appendPasted(paste.sanitizedBytes, bracketed: paste.bracketed)
    }
}

/// Force Line Mode's locally held line, as runs of typed and pasted bytes in order.
///
/// On Enter typed runs are sent as typed. A pasted run is sent inside one `ESC[200~` ... `ESC[201~`
/// pair when the terminal had bracketed paste on at the time of the paste, so the remote still sees a
/// paste; consecutive pastes share one pair, and text typed between pastes splits them into separate
/// pairs (as separate pastes would be outside line mode). Pasted bytes carry no ESC, so the end marker
/// cannot be forged.
struct PendingLine: Equatable {
    private struct Run: Equatable {
        var bytes: [UInt8]
        /// nil for typed text; for pasted text, whether it is sent bracketed.
        var pasteBracketed: Bool?
    }

    private var runs: [Run] = []

    var isEmpty: Bool { runs.isEmpty }

    mutating func appendTyped(_ byte: UInt8) {
        append([byte], pasteBracketed: nil)
    }

    mutating func appendPasted(_ bytes: [UInt8], bracketed: Bool) {
        append(bytes, pasteBracketed: bracketed)
    }

    private mutating func append(_ bytes: [UInt8], pasteBracketed: Bool?) {
        guard !bytes.isEmpty else { return }
        if let last = runs.indices.last, runs[last].pasteBracketed == pasteBracketed {
            runs[last].bytes.append(contentsOf: bytes)
        } else {
            runs.append(Run(bytes: bytes, pasteBracketed: pasteBracketed))
        }
    }

    /// Deletes the last byte, typed or pasted; a run left empty goes too, so it sends no empty bracket.
    mutating func deleteLast() {
        guard let last = runs.indices.last else { return }
        runs[last].bytes.removeLast()
        if runs[last].bytes.isEmpty {
            runs.removeLast()
        }
    }

    mutating func clear() {
        runs.removeAll()
    }

    /// The bytes to send for the line, and an empty pending line.
    mutating func take() -> [UInt8] {
        var output: [UInt8] = []
        for run in runs {
            if run.pasteBracketed == true {
                output.append(contentsOf: BracketedPaste.wrap(run.bytes[...]))
            } else {
                output.append(contentsOf: run.bytes)
            }
        }
        runs.removeAll()
        return output
    }
}

/// Splits Force Line Mode input into whole escape sequences (ECMA-48 CSI, SS3, OSC and DCS/SOS/PM/APC).
/// SS2 (`ESC N`) is not a key or a reply SwiftTerm sends, so it takes the lone-ESC rule.
enum LineModeEscape {
    enum Kind: Equatable {
        /// Cursor, editing or function key: dropped in line mode.
        case key
        /// Any other complete sequence, mostly terminal replies: forwarded unchanged.
        case reply
        case pasteStart
        case pasteEnd
    }

    /// `ESC [ ... final` keys, by final byte: arrows A-D, keypad begin E, End F, Home H, F1/F2/F4 with
    /// modifiers P Q S (SwiftTerm sends F3 as SS3 R, so `CSI ... R` is always a cursor-position
    /// report), Shift+Tab Z.
    private static let csiKeyFinals: Set<UInt8> = Set("ABCDEFHPQSZ".utf8)
    /// `ESC O final` keys: arrows, End, Home, F1-F4.
    private static let ss3KeyFinals: Set<UInt8> = Set("ABCDFHPQRS".utf8)
    /// `ESC [ n ~` and `ESC [ n ; m ~` keys: Home 1/7, Insert 2, Delete 3, End 4/8, PageUp 5,
    /// PageDown 6, F1-F12.
    private static let tildeKeyCodes: Set<Int> = [1, 2, 3, 4, 5, 6, 7, 8, 11, 12, 13, 14, 15, 17, 18, 19, 20, 21, 23, 24]

    /// The complete sequence starting at the ESC at `start`, or nil when there is none (a lone ESC,
    /// Alt+printable, Alt+`[` or a truncated or unterminated sequence). One extra leading ESC (Alt) is
    /// part of the unit and does not change its kind: Alt plus a key is still a key, Alt plus a paste
    /// marker still a paste marker, and any other Alt-prefixed sequence is forwarded whole.
    static func parse(_ bytes: ArraySlice<UInt8>, at start: Int) -> (end: Int, kind: Kind)? {
        if start + 1 < bytes.endIndex, bytes[start + 1] == 0x1B, let inner = sequence(in: bytes, at: start + 1) {
            return inner
        }
        return sequence(in: bytes, at: start)
    }

    private static func sequence(in bytes: ArraySlice<UInt8>, at start: Int) -> (end: Int, kind: Kind)? {
        let end = bytes.endIndex
        guard start + 2 < end else { return nil }
        switch bytes[start + 1] {
        case 0x5B:
            return controlSequence(in: bytes, at: start)
        case 0x4F:
            // Final byte 0x40-0x7E only (the paste sanitiser also strips a printable below 0x40), so
            // Alt+O followed by a control byte, such as `ESC O CR`, stays Alt+O plus Enter.
            let final = bytes[start + 2]
            guard final >= 0x40 && final <= 0x7E else { return nil }
            return (start + 3, ss3KeyFinals.contains(final) ? .key : .reply)
        case 0x5D, 0x50, 0x58, 0x5E, 0x5F:
            let acceptsBEL = bytes[start + 1] == 0x5D
            var i = start + 2
            while i < end {
                if acceptsBEL && bytes[i] == 0x07 {
                    return (i + 1, .reply)
                }
                if bytes[i] == 0x1B && i + 1 < end && bytes[i + 1] == 0x5C {
                    return (i + 2, .reply)
                }
                i += 1
            }
            return nil
        default:
            return nil
        }
    }

    private static func controlSequence(in bytes: ArraySlice<UInt8>, at start: Int) -> (end: Int, kind: Kind)? {
        let end = bytes.endIndex
        var i = start + 2
        while i < end && bytes[i] >= 0x30 && bytes[i] <= 0x3F { i += 1 }
        let parameters = bytes[(start + 2)..<i]
        let intermediatesStart = i
        while i < end && bytes[i] >= 0x20 && bytes[i] <= 0x2F { i += 1 }
        let hasIntermediates = i > intermediatesStart
        guard i < end, bytes[i] >= 0x40 && bytes[i] <= 0x7E else { return nil }
        let final = bytes[i]
        let next = i + 1
        if final == 0x4D, parameters.isEmpty, !hasIntermediates {
            // X10 mouse report: ESC [ M plus three raw bytes.
            return next + 3 <= end ? (next + 3, .reply) : nil
        }
        if final == 0x7E, !hasIntermediates {
            if parameters.elementsEqual("200".utf8) { return (next, .pasteStart) }
            if parameters.elementsEqual("201".utf8) { return (next, .pasteEnd) }
        }
        guard !hasIntermediates, isKey(parameters: parameters, final: final) else { return (next, .reply) }
        return (next, .key)
    }

    /// Keys carry only decimal parameters, `;`-separated (kitty adds `:` sub-parameters). Replies that
    /// use a private marker (`?`, `>`, `<`, `=`) or another final byte never match.
    private static func isKey(parameters: ArraySlice<UInt8>, final: UInt8) -> Bool {
        guard parameters.allSatisfy({ $0 >= 0x30 && $0 <= 0x3B }) else { return false }
        if final == 0x7E {
            let code = parameters.prefix { $0 != 0x3B && $0 != 0x3A }
            guard let number = Int(String(decoding: code, as: UTF8.self)) else { return false }
            return tildeKeyCodes.contains(number)
        }
        return csiKeyFinals.contains(final)
    }

    static func firstIndex(of needle: [UInt8], in bytes: ArraySlice<UInt8>, from start: Int) -> Int? {
        guard !needle.isEmpty, bytes.endIndex - start >= needle.count else { return nil }
        var i = start
        while i + needle.count <= bytes.endIndex {
            if bytes[i..<(i + needle.count)].elementsEqual(needle) {
                return i
            }
            i += 1
        }
        return nil
    }
}

enum TerminalInputTransformer {
    static func transform(
        _ input: ArraySlice<UInt8>,
        state: inout TerminalInputModifierState
    ) -> ArraySlice<UInt8> {
        guard !input.isEmpty else { return input }

        var transformed = input
        var didConsumeCtrl = false

        if state.ctrlMode.isActive {
            if let ctrlByte = ctrlModifiedByte(for: input) {
                transformed = [ctrlByte][0...]
                didConsumeCtrl = true
            }
            if didConsumeCtrl, state.ctrlMode == .armed {
                state.activate(.ctrl)
            }
        }

        if state.altMode.isActive {
            let payload = [UInt8(0x1B)] + Array(transformed)
            transformed = payload[payload.startIndex...]
            if state.altMode == .armed {
                state.activate(.alt)
            }
        }

        return transformed
    }

    private static func ctrlModifiedByte(for input: ArraySlice<UInt8>) -> UInt8? {
        guard input.count == 1, let byte = input.first else { return nil }

        switch byte {
        case 0x20:
            return 0x00
        case 0x09, 0x1B:
            return byte
        case 0x41 ... 0x5A:
            return byte - 0x40
        case 0x61 ... 0x7A:
            return byte - 0x60
        case 0x5B ... 0x5F:
            return byte - 0x40
        default:
            return nil
        }
    }
}

enum TerminalInputRouter {
    static func applyTypedInput(
        _ input: ArraySlice<UInt8>,
        state: inout TerminalInputModifierState
    ) -> ArraySlice<UInt8> {
        TerminalInputTransformer.transform(input, state: &state)
    }

    static func applyTypedInput(
        _ input: ArraySlice<UInt8>,
        state: inout TerminalInputModifierState,
        settings: TerminalRuntimeSettings
    ) -> ArraySlice<UInt8> {
        var bytes = Array(input)
        if settings.deleteSendsBackspace {
            bytes = bytes.map { $0 == 0x7F ? 0x08 : $0 }
        }
        let slice = bytes[bytes.startIndex...]
        let transformed = TerminalInputTransformer.transform(slice, state: &state)
        guard settings.forceLineMode else { return transformed }
        return state.appendLineMode(transformed)
    }

    /// A clipboard paste from the terminal view (see `TerminalPaste`).
    static func applyPaste(
        _ paste: TerminalPaste,
        state: inout TerminalInputModifierState,
        settings: TerminalRuntimeSettings
    ) -> ArraySlice<UInt8> {
        guard settings.forceLineMode else {
            // Unchanged from typed input: sent at once, through the same modifiers and Delete mapping.
            let encoded = paste.encoded
            return applyTypedInput(encoded[...], state: &state, settings: settings)
        }
        state.appendLineModePaste(paste)
        return []
    }

    static func applyExtraKey(
        _ key: ExtraKey,
        lock: Bool,
        state: inout TerminalInputModifierState
    ) -> ArraySlice<UInt8>? {
        switch key {
        case .ctrl:
            state.activate(.ctrl, lock: lock)
            return nil
        case .alt:
            state.activate(.alt, lock: lock)
            return nil
        default:
            return TerminalInputTransformer.transform(key.escapeSequence[key.escapeSequence.startIndex...], state: &state)
        }
    }
}
