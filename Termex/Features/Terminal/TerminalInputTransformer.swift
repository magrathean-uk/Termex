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
    private var encodedEnterSubmitted = false
    private var droppedKeyWhileHolding = false
    private var keptUnsentLine = false

    /// True when the latest line-mode input dropped a Tab, arrow, editing or function key because text is
    /// pending. Cleared by the next input, and never set while the line is empty (keys then pass through).
    var droppedKeyWhileHoldingLine: Bool { droppedKeyWhileHolding && isHoldingLine }

    /// True when the latest Return found no connection, so the line was kept. Cleared by the next input.
    var keptLineWhileDisconnected: Bool { keptUnsentLine && isHoldingLine }

    /// True while Force Line Mode is holding typed or pasted text locally until Return.
    var isHoldingLine: Bool { !pendingLine.isEmpty }

    /// The held text as bytes, for a preview only: it does not say what was pasted.
    var heldBytes: [UInt8] { pendingLine.bytes }

    /// Tells the held line from the next one (`PendingLine.id`).
    var heldLineID: UUID? { pendingLine.id }

    /// Takes the held text without a Return, for text that is left after Force Line Mode was switched off.
    mutating func takeHeldLine(bracketedPaste: Bool) -> [UInt8] {
        droppedKeyWhileHolding = false
        keptUnsentLine = false
        return pendingLine.take(bracketed: bracketedPaste)
    }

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

    /// True once after Force Line Mode sent the pending line on an Enter key sent as a sequence
    /// (`SS3 M`, kitty `CSI 13 u` / `CSI 57414 u` press). SwiftTerm's OSC 133 submission scanner sees
    /// the key's bytes before they reach the router but does not recognise every encoding (kitty keypad
    /// Enter), so the session reports the submission itself (`TerminalController.noteLineSubmitted`).
    mutating func takeEncodedEnterSubmission() -> Bool {
        defer { encodedEnterSubmitted = false }
        return encodedEnterSubmitted
    }

    /// Force Line Mode: hold what the user types and pastes locally until Enter.
    ///
    /// Typed bytes:
    /// - CR or LF sends the pending line followed by that byte (`PendingLine.take`). So does an Enter key
    ///   sent as a sequence (keypad Enter `SS3 M`, kitty `CSI 13 u` with any modifiers, kitty keypad
    ///   Enter): the pending line goes first, then the key's own bytes, so the remote still sees the key
    ///   it asked for. Only a press counts: a kitty Enter release (event 3) is forwarded unchanged
    ///   without touching the line, and a repeat (event 2) is dropped. While `canSubmit` is false (no
    ///   connection) every form of Enter keeps the pending line and sends nothing.
    /// - An Alt key (decision D43): an ESC followed, in the same chunk, by one printable character (ASCII
    ///   0x20-0x7E or one whole UTF-8 character) that does not start a complete escape sequence is one
    ///   key and joins the pending line, from a hardware keyboard or the toolbar Alt alike. Backspace
    ///   deletes it whole. An ESC followed by CR or LF (Alt+Enter, or Enter with the toolbar Alt locked)
    ///   sends the pending line, then the key's own bytes.
    /// - Every other ESC with bytes after it in the chunk is an Alt-modified key too (decision D46):
    ///   repeated ESC prefixes collapse to one (ESC ESC - is Alt+Hyphen); ESC DEL and ESC BS act as
    ///   Backspace; ESC plus another control byte (Alt+Tab, Alt+Ctrl+C, Alt+Esc) joins the line as one
    ///   key while text is pending and is sent at once on an empty line. None sends anything before
    ///   Enter or clears the line while text is pending.
    /// - DEL or BS deletes the last pending character; on an empty line it is sent at once, like the
    ///   arrow keys, so a command recalled from history can be corrected. Tab is dropped with the same
    ///   hint as the arrow keys while text is pending, because the remote cannot complete text that it has
    ///   not seen, and is sent at once on an empty line. Any other control byte
    ///   (including a lone ESC with nothing after it in the chunk, the Esc key) clears the pending line
    ///   and is sent at once.
    /// - Escape sequences are parsed as one unit (`LineModeEscape`), including one with an extra
    ///   leading ESC from the armed toolbar Alt key, in 7-bit or 8-bit (C1) form. A byte 0x80-0x9F that
    ///   continues a UTF-8 character in the same chunk is text, never C1. Cursor, editing and function keys are dropped and
    ///   the pending line is kept while text is pending: a local line has no remote cursor to move (the
    ///   session shows a hint, `droppedKeyWhileHoldingLine`). On an empty line they are sent at once, so
    ///   arrow keys and history still reach the remote. Every other complete
    ///   sequence (terminal replies such as CPR, DA, DSR, OSC and DCS answers) is sent unchanged at once
    ///   and the pending line is kept. `ESC [ 200 ~` ... `ESC [ 201 ~` in the bytes (a paste delivered
    ///   as input by a view without a paste handler) is treated like `appendLineModePaste`.
    /// - Anything else joins the pending line.
    ///
    /// `bracketedPaste` is the terminal's bracketed-paste mode now. It decides how pasted text in the line
    /// goes out, because the mode can change between the paste and Enter.
    mutating func appendLineMode(
        _ bytes: ArraySlice<UInt8>,
        canSubmit: Bool = true,
        bracketedPaste: Bool = false
    ) -> ArraySlice<UInt8> {
        var output: [UInt8] = []
        var i = bytes.startIndex
        let end = bytes.endIndex
        droppedKeyWhileHolding = false
        keptUnsentLine = false
        while i < end {
            let byte = bytes[i]
            if LineModeEscape.isIntroducer(byte), let unit = LineModeEscape.parse(bytes, at: i) {
                switch unit.kind {
                case .key:
                    if pendingLine.isEmpty {
                        output.append(contentsOf: bytes[i..<unit.end])
                    } else {
                        droppedKeyWhileHolding = true
                    }
                    i = unit.end
                case .pasteEnd:
                    i = unit.end
                case .enter:
                    if canSubmit || pendingLine.isEmpty {
                        output.append(contentsOf: pendingLine.take(bracketed: bracketedPaste))
                        output.append(contentsOf: bytes[i..<unit.end])
                        encodedEnterSubmitted = true
                    } else {
                        keepUnsentLine(at: bytes[i..<unit.end], moreFollows: unit.end < end)
                    }
                    i = unit.end
                case .reply:
                    output.append(contentsOf: bytes[i..<unit.end])
                    i = unit.end
                case .pasteStart:
                    let close = LineModeEscape.firstIndex(of: BracketedPaste.endSequence, in: bytes, from: unit.end) ?? end
                    pendingLine.appendPasted(PasteSanitizer.sanitize(bytes[unit.end..<close]))
                    i = min(close + BracketedPaste.endSequence.count, end)
                }
                continue
            }
            // Decision D46: an ESC with more bytes after it in the chunk is an Alt-modified key, never
            // a lone Esc, so it neither sends anything before Enter nor clears the pending line.
            if byte == 0x1B, i + 2 < end, bytes[i + 1] == 0x1B {
                // Repeated Alt prefixes (toolbar Alt on a hardware Meta key: ESC ESC -) collapse to one;
                // the rest is parsed again, so a prefixed key sequence is still recognised.
                i += 1
                continue
            }
            if byte == 0x1B, let keyEnd = Self.altKeyEnd(in: bytes, at: i) {
                pendingLine.appendTyped(bytes[i..<keyEnd])
                i = keyEnd
                continue
            }
            if byte == 0x1B, i + 1 < end, bytes[i + 1] == 0x0D || bytes[i + 1] == 0x0A {
                if canSubmit || pendingLine.isEmpty {
                    output.append(contentsOf: pendingLine.take(bracketed: bracketedPaste))
                    output.append(contentsOf: bytes[i...(i + 1)])
                } else {
                    keepUnsentLine(at: bytes[i...(i + 1)], moreFollows: i + 2 < end)
                }
                i += 2
                continue
            }
            if byte == 0x1B, i + 1 < end {
                let next = bytes[i + 1]
                switch next {
                case 0x7F, 0x08:
                    // Alt+Backspace (ESC DEL, ESC BS) is Backspace on the pending line.
                    if pendingLine.isEmpty {
                        output.append(contentsOf: bytes[i...(i + 1)])
                    } else {
                        pendingLine.deleteLast()
                    }
                    i += 2
                case 0x00 ... 0x1F:
                    // Alt plus a control key (Alt+Tab, Alt+Ctrl+C, Alt+Esc): sent at once on an empty
                    // line as before; with text pending it joins the line as one key.
                    if pendingLine.isEmpty {
                        output.append(contentsOf: bytes[i...(i + 1)])
                    } else {
                        pendingLine.appendTyped(bytes[i...(i + 1)])
                    }
                    i += 2
                default:
                    // ESC plus a byte 0x80-0xFF that is neither a whole UTF-8 character nor a complete
                    // C1 sequence: held as one key with any continuation bytes after it.
                    var keyEnd = i + 2
                    while keyEnd < end, keyEnd - i < 5, bytes[keyEnd] & 0xC0 == 0x80 {
                        keyEnd += 1
                    }
                    pendingLine.appendTyped(bytes[i..<keyEnd])
                    i = keyEnd
                }
                continue
            }
            i += 1
            switch byte {
            case 0x0D, 0x0A:
                if canSubmit || pendingLine.isEmpty {
                    output.append(contentsOf: pendingLine.take(bracketed: bracketedPaste))
                    output.append(byte)
                } else {
                    keepUnsentLine(at: [byte], moreFollows: i < end)
                }
            case 0x7F, 0x08:
                if pendingLine.isEmpty {
                    output.append(byte)
                } else {
                    pendingLine.deleteLast()
                }
            case 0x09 where !pendingLine.isEmpty:
                droppedKeyWhileHolding = true
            case 0x00 ... 0x1F:
                pendingLine.clear()
                output.append(byte)
            default:
                pendingLine.appendTyped(byte)
                // A UTF-8 lead byte takes its continuation bytes with it, so one in 0x80-0x9F (the
                // second byte of U+015B is 0x9B) is never read as a C1 control.
                var continuations = byte >= 0xF0 ? 3 : byte >= 0xE0 ? 2 : byte >= 0xC0 ? 1 : 0
                while continuations > 0, i < end, bytes[i] & 0xC0 == 0x80 {
                    pendingLine.appendTyped(bytes[i])
                    i += 1
                    continuations -= 1
                }
            }
        }
        return output[output.startIndex...]
    }

    /// Enter without a connection: the line stays. When more input follows in the same chunk, the Enter
    /// joins the line, so that two lines never become one command.
    private mutating func keepUnsentLine(at enter: ArraySlice<UInt8>, moreFollows: Bool) {
        keptUnsentLine = true
        if moreFollows {
            pendingLine.appendTyped(enter)
        }
    }

    /// The end of the Alt key starting at the ESC at `start` (ESC plus one printable ASCII byte or one
    /// whole UTF-8 character), or nil when the ESC is not followed by one.
    private static func altKeyEnd(in bytes: ArraySlice<UInt8>, at start: Int) -> Int? {
        let first = start + 1
        guard first < bytes.endIndex else { return nil }
        let lead = bytes[first]
        if lead >= 0x20 && lead <= 0x7E {
            return first + 1
        }
        let continuations = lead >= 0xF0 && lead <= 0xF4 ? 3 : lead >= 0xE0 && lead < 0xF0 ? 2 : lead >= 0xC2 && lead < 0xE0 ? 1 : 0
        guard continuations > 0, first + continuations < bytes.endIndex else { return nil }
        for index in (first + 1)...(first + continuations) where bytes[index] & 0xC0 != 0x80 {
            return nil
        }
        return first + continuations + 1
    }

    /// Force Line Mode: a clipboard paste joins the pending line as text, embedded CR and LF included,
    /// and nothing is sent until the user presses Enter. Escape sequences are stripped here, so the
    /// paste can neither inject control sequences nor forge the bracket's end marker.
    mutating func appendLineModePaste(_ paste: TerminalPaste) {
        droppedKeyWhileHolding = false
        keptUnsentLine = false
        pendingLine.appendPasted(paste.sanitizedBytes)
    }

    /// Force Line Mode: text that joins the pending line as if it had been typed, such as a snippet of one
    /// line. The caller has already removed control characters.
    mutating func appendLineModeText(_ text: String) {
        droppedKeyWhileHolding = false
        keptUnsentLine = false
        pendingLine.appendTyped(Array(text.utf8)[...])
    }
}

/// Force Line Mode's locally held line, as runs of typed and pasted bytes in order.
///
/// On Enter typed runs are sent as typed. A pasted run is sent inside one `ESC[200~` ... `ESC[201~`
/// pair when the terminal has bracketed paste on at that moment, so the remote still sees a paste;
/// consecutive pastes share one pair, and text typed between pastes splits them into separate pairs (as
/// separate pastes would be outside line mode). Pasted bytes carry no ESC, so the end marker cannot be
/// forged.
struct PendingLine: Equatable {
    private struct Run: Equatable {
        var bytes: [UInt8]
        var isPasted: Bool
    }

    private var runs: [Run] = [] {
        didSet {
            if runs.isEmpty {
                id = nil
            } else if id == nil {
                id = UUID()
            }
        }
    }

    /// One value from the first character until the line is empty again, and nil while it is empty. The next
    /// line gets another one, also when it starts in the same input as the Return before it.
    private(set) var id: UUID?

    var isEmpty: Bool { runs.isEmpty }

    /// Typed and pasted text together, without any bracket.
    var bytes: [UInt8] { runs.flatMap(\.bytes) }

    mutating func appendTyped(_ byte: UInt8) {
        append([byte], isPasted: false)
    }

    /// One whole typed key of several bytes, such as an Alt key (ESC plus a character).
    mutating func appendTyped(_ bytes: ArraySlice<UInt8>) {
        append(Array(bytes), isPasted: false)
    }

    mutating func appendPasted(_ bytes: [UInt8]) {
        append(bytes, isPasted: true)
    }

    private mutating func append(_ bytes: [UInt8], isPasted: Bool) {
        guard !bytes.isEmpty else { return }
        if let last = runs.indices.last, runs[last].isPasted == isPasted {
            runs[last].bytes.append(contentsOf: bytes)
        } else {
            runs.append(Run(bytes: bytes, isPasted: isPasted))
        }
    }

    /// Deletes the last character, typed or pasted, as the user sees it: a flag, or a letter with its
    /// accents, goes as a whole, because the terminal sends one Backspace for it, also when one part was
    /// typed and the other pasted. The ESC of an Alt key goes with its character (only Alt keys put an ESC
    /// in the line; pasted runs carry none). Every other byte stays in its own run, and a run left empty
    /// goes too, so it sends no empty bracket.
    mutating func deleteLast() {
        var remaining = lastCharacterLength
        while remaining > 0, let last = runs.indices.last {
            let count = min(remaining, runs[last].bytes.count)
            runs[last].bytes.removeLast(count)
            remaining -= count
            // Alt+Esc before the character is a pair, ESC ESC, and stays. An odd ESC is the character's own.
            if remaining == 0, runs[last].bytes.reversed().prefix(while: { $0 == 0x1B }).count % 2 == 1 {
                runs[last].bytes.removeLast()
            }
            if runs[last].bytes.isEmpty {
                runs.removeLast()
            }
        }
    }

    /// The number of bytes in the last visible character, which can start in an earlier run than it ends.
    /// Runs that are not valid UTF-8, and everything before them, are left out of the search. When the last
    /// run itself is not valid, its last UTF-8 sequence counts instead.
    private var lastCharacterLength: Int {
        let invalid = runs.lastIndex { String(validating: $0.bytes, as: UTF8.self) == nil }
        let text = runs[(invalid.map { $0 + 1 } ?? 0)...].flatMap(\.bytes)
        if let character = String(decoding: text, as: UTF8.self).last {
            return character.utf8.count
        }
        guard let bytes = runs.last?.bytes else { return 0 }
        let continuations = bytes.suffix(3).reversed().prefix { $0 & 0xC0 == 0x80 }.count
        guard let lead = bytes.dropLast(continuations).last, continuations == 0 || lead >= 0xC0 else {
            return continuations
        }
        return continuations + 1
    }

    mutating func clear() {
        runs.removeAll()
    }

    /// The bytes to send for the line, and an empty pending line. `bracketed` is the terminal's
    /// bracketed-paste mode now.
    mutating func take(bracketed: Bool) -> [UInt8] {
        var output: [UInt8] = []
        for run in runs {
            if run.isPasted && bracketed {
                output.append(contentsOf: BracketedPaste.wrap(run.bytes[...]))
            } else {
                output.append(contentsOf: run.bytes)
            }
        }
        runs.removeAll()
        return output
    }
}

/// Splits terminal input into whole escape sequences: ECMA-48 CSI, SS3, OSC and DCS/SOS/PM/APC, in their
/// 7-bit (`ESC [`, `ESC O`, `ESC ]`, `ESC P` ...) and 8-bit C1 forms (0x9B, 0x8F, 0x9D, 0x90 ...;
/// SwiftTerm sends replies that way after S8C1T, as single raw bytes, not UTF-8 encoded). Force Line
/// Mode uses it to drop keys and forward replies; `TerminalInputTransformer` uses it so armed toolbar
/// modifiers skip replies. SS2 (`ESC N`) is not a key or a reply SwiftTerm sends, so it takes the
/// lone-ESC rule.
enum LineModeEscape {
    enum Kind: Equatable {
        /// Cursor, editing or function key, or a kitty Enter repeat: dropped in line mode.
        case key
        /// An Enter key press sent as a sequence (keypad Enter `SS3 M`, kitty `CSI 13 u` /
        /// `CSI 57414 u` with no event type or event type 1): in line mode it sends the pending line,
        /// then its own bytes.
        case enter
        /// Any other complete sequence, mostly terminal replies (also a kitty Enter release): forwarded
        /// unchanged.
        case reply
        case pasteStart
        case pasteEnd
    }

    /// `ESC [ ... final` keys, by final byte: arrows A-D, keypad begin E, End F, Home H, F1/F2/F4 with
    /// modifiers P Q S, Shift+Tab Z. `CSI ... R` is always a cursor-position report (decision D17:
    /// it wins over the identical Shift+F3/F15 encoding).
    private static let csiKeyFinals: Set<UInt8> = Set("ABCDEFHPQSZ".utf8)
    /// `ESC O final` keys: arrows, End, Home, F1-F4. Keypad Enter (`M`) is `.enter`.
    private static let ss3KeyFinals: Set<UInt8> = Set("ABCDFHPQRS".utf8)
    /// `ESC [ n ~` and `ESC [ n ; m ~` keys: Home 1/7, Insert 2, Delete 3, End 4/8, PageUp 5,
    /// PageDown 6, F1-F12.
    private static let tildeKeyCodes: Set<Int> = [1, 2, 3, 4, 5, 6, 7, 8, 11, 12, 13, 14, 15, 17, 18, 19, 20, 21, 23, 24]
    /// Kitty keyboard protocol key codes for Enter and keypad Enter (`CSI code [; modifiers] u`).
    private static let kittyEnterCodes: Set<Int> = [13, 57414]

    /// True when `byte` can start a sequence: ESC, or a C1 control (0x80-0x9F). Callers must not pass a
    /// UTF-8 continuation byte, which shares that range; this is tracked within one input chunk only,
    /// which holds because SwiftTerm sends whole characters.
    static func isIntroducer(_ byte: UInt8) -> Bool {
        byte == 0x1B || (byte >= 0x80 && byte <= 0x9F)
    }

    /// The complete sequence starting at `start` (an ESC or C1 byte), or nil when there is none (a lone
    /// ESC, Alt+printable, Alt+`[` or a truncated or unterminated sequence). One extra leading ESC (Alt)
    /// is part of the unit and does not change its kind: Alt plus a key is still a key, Alt plus a paste
    /// marker still a paste marker, and any other Alt-prefixed sequence is forwarded whole.
    static func parse(_ bytes: ArraySlice<UInt8>, at start: Int) -> (end: Int, kind: Kind)? {
        if bytes[start] == 0x1B, start + 1 < bytes.endIndex, let inner = sequence(in: bytes, at: start + 1) {
            return inner
        }
        return sequence(in: bytes, at: start)
    }

    /// True when `bytes` is nothing but complete `.reply` units (not keys, Enter keys or paste markers;
    /// an Alt-prefixed reply counts), which is how the terminal's own answers (CPR, DA, DSR, OSC and DCS
    /// replies) reach the input path.
    static func isReplyOnly(_ bytes: ArraySlice<UInt8>) -> Bool {
        var i = bytes.startIndex
        guard i < bytes.endIndex else { return false }
        while i < bytes.endIndex {
            guard isIntroducer(bytes[i]), let unit = parse(bytes, at: i), unit.kind == .reply else { return false }
            i = unit.end
        }
        return true
    }

    /// True when `bytes` is exactly one cursor, editing or function key.
    static func isSingleKey(_ bytes: ArraySlice<UInt8>) -> Bool {
        guard let first = bytes.first, isIntroducer(first),
              let unit = parse(bytes, at: bytes.startIndex) else { return false }
        return unit.kind == .key && unit.end == bytes.endIndex
    }

    private static func sequence(in bytes: ArraySlice<UInt8>, at start: Int) -> (end: Int, kind: Kind)? {
        let end = bytes.endIndex
        let introducer: UInt8
        let body: Int
        let isC1: Bool
        switch bytes[start] {
        case 0x1B:
            guard start + 1 < end else { return nil }
            introducer = bytes[start + 1]
            body = start + 2
            isC1 = false
        case 0x80 ... 0x9F:
            introducer = bytes[start] - 0x40 // C1 0x9B is ESC [, 0x8F is ESC O, and so on
            body = start + 1
            isC1 = true
        default:
            return nil
        }
        guard body < end else { return nil }
        switch introducer {
        case 0x5B:
            return controlSequence(in: bytes, from: body)
        case 0x4F:
            // Final byte 0x40-0x7E only (the paste sanitiser also strips a printable below 0x40), so
            // Alt+O followed by a control byte, such as `ESC O CR`, stays Alt+O plus Enter.
            let final = bytes[body]
            guard final >= 0x40 && final <= 0x7E else { return nil }
            if final == 0x4D {
                return (body + 1, .enter)
            }
            return (body + 1, ss3KeyFinals.contains(final) ? .key : .reply)
        case 0x5D, 0x50, 0x58, 0x5E, 0x5F:
            // OSC also ends at BEL. A C1-introduced string also ends at C1 ST (0x9C) outside a UTF-8
            // character; a 7-bit one only at ESC \.
            let acceptsBEL = introducer == 0x5D
            var i = body
            while i < end {
                if bytes[i] >= 0xC0 {
                    // A UTF-8 character in the payload: its continuation bytes (0x9C among them) are text.
                    let length = bytes[i] >= 0xF0 ? 4 : bytes[i] >= 0xE0 ? 3 : 2
                    i += 1
                    var remaining = length - 1
                    while remaining > 0, i < end, bytes[i] & 0xC0 == 0x80 {
                        i += 1
                        remaining -= 1
                    }
                    continue
                }
                if acceptsBEL && bytes[i] == 0x07 {
                    return (i + 1, .reply)
                }
                if isC1 && bytes[i] == 0x9C {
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

    private static func controlSequence(in bytes: ArraySlice<UInt8>, from body: Int) -> (end: Int, kind: Kind)? {
        let end = bytes.endIndex
        var i = body
        while i < end && bytes[i] >= 0x30 && bytes[i] <= 0x3F { i += 1 }
        let parameters = bytes[body..<i]
        let intermediatesStart = i
        while i < end && bytes[i] >= 0x20 && bytes[i] <= 0x2F { i += 1 }
        let hasIntermediates = i > intermediatesStart
        guard i < end, bytes[i] >= 0x40 && bytes[i] <= 0x7E else { return nil }
        let final = bytes[i]
        let next = i + 1
        if final == 0x4D, parameters.isEmpty, !hasIntermediates {
            // X10 mouse report: CSI M plus three raw bytes.
            return next + 3 <= end ? (next + 3, .reply) : nil
        }
        guard !hasIntermediates, parameters.allSatisfy({ $0 >= 0x30 && $0 <= 0x3B }) else {
            // A private marker (`?`, `>`, `<`, `=`) or intermediates: never a key.
            return (next, .reply)
        }
        let code = leadingNumber(parameters)
        switch final {
        case 0x7E:
            if parameters.elementsEqual("200".utf8) { return (next, .pasteStart) }
            if parameters.elementsEqual("201".utf8) { return (next, .pasteEnd) }
            return (next, code.map(tildeKeyCodes.contains) == true ? .key : .reply)
        case 0x75:
            // Kitty key report. An Enter press acts as Enter; other keys (printable reports in
            // report-all mode) are forwarded as they are (issue #48).
            guard code.map(kittyEnterCodes.contains) == true else { return (next, .reply) }
            switch kittyEventType(parameters) {
            case 3:
                // Release: the remote turned event reporting on and pairs it with the press, so it is
                // forwarded, but it is not a new Enter and must not send text typed since the press.
                return (next, .reply)
            case 2:
                // Repeat: an auto-repeated Enter press. Sending it would make the remote see Enter
                // while the held line stays local, and it must not send the line either, so it is dropped.
                return (next, .key)
            default:
                return (next, .enter)
            }
        default:
            return (next, csiKeyFinals.contains(final) ? .key : .reply)
        }
    }

    /// Kitty event type: the second sub-parameter of the modifiers field (`CSI code ; mods : event u`);
    /// nil when absent, which means a press.
    private static func kittyEventType(_ parameters: ArraySlice<UInt8>) -> Int? {
        let fields = parameters.split(separator: 0x3B, omittingEmptySubsequences: false)
        guard fields.count > 1 else { return nil }
        let modifiers = fields[1].split(separator: 0x3A, omittingEmptySubsequences: false)
        guard modifiers.count > 1 else { return nil }
        return Int(String(decoding: modifiers[1], as: UTF8.self))
    }

    /// The first parameter, before any `;` or `:`; nil when it is empty.
    private static func leadingNumber(_ parameters: ArraySlice<UInt8>) -> Int? {
        let digits = parameters.prefix { $0 != 0x3B && $0 != 0x3A }
        return Int(String(decoding: digits, as: UTF8.self))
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
        // The terminal's own replies (CPR, DA, DSR, OSC and DCS answers) arrive on the input path but are
        // not keys: an armed toolbar modifier neither changes them nor is used up by them.
        guard !LineModeEscape.isReplyOnly(input) else { return input }

        let ctrl = state.ctrlMode.isActive
        let alt = state.altMode.isActive
        guard ctrl || alt else { return input }
        // An armed modifier is for the next key only, also when that key has no Ctrl form.
        if state.ctrlMode == .armed { state.activate(.ctrl) }
        if state.altMode == .armed { state.activate(.alt) }

        if let key = modifiedKey(input, ctrl: ctrl, alt: alt) {
            return key[...]
        }
        var transformed = Array(input)
        if ctrl, let ctrlByte = ctrlModifiedByte(for: input) {
            transformed = [ctrlByte]
        }
        if alt {
            transformed.insert(0x1B, at: 0)
        }
        return transformed[...]
    }

    /// A cursor, editing or function key with Ctrl and Alt in the xterm modifier parameter
    /// (`CSI 1 ; m A`, `CSI n ; m ~`), as a hardware keyboard sends it; nil for any other input.
    /// Shift+Tab (`CSI Z`) and kitty reports (`CSI ... u`) have no such form.
    private static func modifiedKey(_ input: ArraySlice<UInt8>, ctrl: Bool, alt: Bool) -> [UInt8]? {
        guard LineModeEscape.isSingleKey(input), input.first == 0x1B, input.count >= 3,
              let final = input.last, final != 0x5A, final != 0x75 else { return nil }
        let introducer = input[input.startIndex + 1]
        guard introducer == 0x5B || introducer == 0x4F else { return nil }
        let fields = input.dropFirst(2).dropLast()
            .split(separator: 0x3B, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        guard fields.count <= 2,
              let held = fields.count == 2 ? Int(fields[1]) : 1, (1...256).contains(held) else { return nil }
        let code = fields[0].isEmpty ? "1" : fields[0]
        let modifier = ((held - 1) | (alt ? 2 : 0) | (ctrl ? 4 : 0)) + 1
        return Array("\u{1B}[\(code);\(modifier)".utf8) + [final]
    }

    private static func ctrlModifiedByte(for input: ArraySlice<UInt8>) -> UInt8? {
        guard input.count == 1, let byte = input.first else { return nil }

        switch byte {
        case 0x20:
            return 0x00
        case 0x09, 0x1B:
            return byte
        case 0x2F: // Ctrl+/ is Ctrl+_
            return 0x1F
        case 0x32: // Ctrl+2 to Ctrl+8, as terminals have always sent them
            return 0x00
        case 0x33 ... 0x37:
            return byte - 0x18
        case 0x38, 0x3F: // Ctrl+8 and Ctrl+?
            return 0x7F
        case 0x40 ... 0x5A:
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

    /// `canSubmit` is false while there is no connection; Force Line Mode then keeps its line on Enter.
    /// `bracketedPaste` is the terminal's bracketed-paste mode now, for pasted text that Enter sends.
    static func applyTypedInput(
        _ input: ArraySlice<UInt8>,
        state: inout TerminalInputModifierState,
        settings: TerminalRuntimeSettings,
        canSubmit: Bool = true,
        bracketedPaste: Bool = false
    ) -> ArraySlice<UInt8> {
        let slice: ArraySlice<UInt8>
        if settings.deleteSendsBackspace {
            var bytes = Array(input)
            for index in bytes.indices where bytes[index] == 0x7F {
                bytes[index] = 0x08
            }
            slice = bytes[...]
        } else {
            // Keep the zero-based result even when the caller supplied a subrange.
            slice = input.startIndex == 0 ? input : Array(input)[...]
        }
        let transformed = TerminalInputTransformer.transform(slice, state: &state)
        guard settings.forceLineMode else { return transformed }
        // Ctrl or Alt turns F3 into CSI 1;m R, which the line rules take for a cursor report (decision
        // D17), so here the plain key decides: dropped while text is pending, sent on an empty line.
        if LineModeEscape.isSingleKey(slice), LineModeEscape.isReplyOnly(transformed) {
            return state.appendLineMode(slice).isEmpty ? [] : transformed
        }
        return state.appendLineMode(transformed, canSubmit: canSubmit, bracketedPaste: bracketedPaste)
    }

    /// A clipboard paste from the terminal view (see `TerminalPaste`).
    static func applyPaste(
        _ paste: TerminalPaste,
        state: inout TerminalInputModifierState,
        settings: TerminalRuntimeSettings
    ) -> ArraySlice<UInt8> {
        guard settings.forceLineMode else {
            // Sent at once. A paste is not a key, so Ctrl and Alt stay as they are for the next one: an Alt
            // prefix would break the start marker of the bracket.
            return paste.encoded[...]
        }
        state.appendLineModePaste(paste)
        return []
    }

    /// A toolbar extra key. Its bytes take the same route as typed input (`applyTypedInput`), so in
    /// Force Line Mode printable keys join the pending line, Tab, cursor and function keys are dropped with
    /// the line kept, and Esc acts as its hardware key does. Ctrl and Alt only arm or lock.
    /// `applicationCursor` is the terminal's cursor key mode at the moment of the key press.
    static func applyExtraKey(
        _ key: ExtraKey,
        lock: Bool,
        state: inout TerminalInputModifierState,
        settings: TerminalRuntimeSettings = TerminalRuntimeSettings(),
        applicationCursor: Bool = false
    ) -> ArraySlice<UInt8>? {
        switch key {
        case .ctrl:
            state.activate(.ctrl, lock: lock)
            return nil
        case .alt:
            state.activate(.alt, lock: lock)
            return nil
        default:
            let bytes = key.sequence(applicationCursor: applicationCursor)
            return applyTypedInput(bytes[bytes.startIndex...], state: &state, settings: settings)
        }
    }
}
