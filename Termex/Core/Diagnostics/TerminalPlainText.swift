import Foundation

/// Turns terminal output into the text the screen showed: no escape sequences, and typed
/// corrections applied. A colour code between a key and its value, or inside a token, would
/// otherwise hide a secret from `DiagnosticsRedactor`. A secret whose name such a correction may
/// change is masked here, because the redactor sees only the new name.
///
/// Works on UTF-16 code units, like the redactor.
struct TerminalPlainText {
    /// Stands for a cursor movement. A shell or tmux continues a long value on the next row with
    /// one, so it must not count as the end of a value. The input cannot contain it.
    static let softBreak: UInt16 = 0x1F

    /// The plain text, with `softBreak` where the cursor jumped.
    static func units(of text: String) -> [UInt16] {
        var screen = TerminalPlainText()
        screen.read(Array(text.utf16))
        return screen.units
    }

    /// Whether the text holds anything that this type would change.
    static func isNeeded(for text: String) -> Bool {
        text.utf16.contains { isControl($0) && $0 != lineFeed && $0 != tab }
    }

    private static let bell: UInt16 = 0x07
    private static let backspace: UInt16 = 0x08
    private static let tab: UInt16 = 0x09
    private static let lineFeed: UInt16 = 0x0A
    private static let verticalTab: UInt16 = 0x0B
    private static let carriageReturn: UInt16 = 0x0D
    private static let cancel: UInt16 = 0x18
    private static let substitute: UInt16 = 0x1A
    private static let escape: UInt16 = 0x1B
    private static let space: UInt16 = 0x20
    private static let stringTerminator: UInt16 = 0x9C
    /// How far back a correction may reach, so that each one stays cheap on an endless line.
    private static let editableUnits = 4_096
    /// How far left of a correction the name of a secret may start.
    private static let nameUnits = 256
    /// What all checks for secrets together may read. Output that keeps moving back could otherwise
    /// make a transcript of a few megabytes take many minutes.
    private static let maximumCheckedUnits = 8_000_000
    private static let mask = UInt16(UInt8(ascii: "*"))

    private var units: [UInt16] = []
    private var lineStart = 0
    private var cursor = 0
    /// Characters that the next output inserts instead of overwriting.
    private var pendingInserts = 0
    /// The cursor moved back and the text there has not been checked for secrets since.
    private var needsSecretCheck = false
    /// The last check left the rest of a secret right of the cursor, because its name is on the left.
    private var keptSecret = false
    private var checkedUnits = 0

    private static func isControl(_ c: UInt16) -> Bool { c < 0x20 || (0x7F...0x9F).contains(c) }

    private static func letters(_ text: String) -> Set<UInt16> { Set(text.utf16) }
    private static let wordUnits = letters("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
    /// Final bytes of control sequences that move the cursor to another place.
    private static let cursorMoves = letters("ABEFGHadefru`")
    /// Final bytes of short sequences that move the cursor to another row.
    private static let rowMoves = letters("DEM8c")
    /// Introducers of strings the terminal never shows: titles, links, clipboard, images.
    private static let hiddenStrings = letters("]PX^_k")

    // MARK: - Reading

    private mutating func read(_ s: [UInt16]) {
        units.reserveCapacity(s.count)
        var i = 0
        while i < s.count {
            let c = s[i]
            switch c {
            case Self.lineFeed:
                endLine()
                i += 1
            case Self.carriageReturn:
                var next = i + 1
                while next < s.count, s[next] == Self.carriageReturn { next += 1 }
                if next < s.count, s[next] == Self.lineFeed {
                    units.append(c)
                } else {
                    // At the right margin a shell prints a space and returns, to wrap the line.
                    if units.count > lineStart, units.last == Self.space { units.removeLast() }
                    jump()
                }
                i = next
            case Self.backspace:
                moveBack(1)
                i += 1
            case Self.verticalTab, 0x0C:
                jump()
                i += 1
            case Self.escape:
                i = readEscape(s, introducer: i + 1 < s.count ? s[i + 1] : 0, from: i + 2) ?? i + 1
            case 0x80...0x9F:
                // The one-character form of an escape and the letter 0x40 below it.
                i = readEscape(s, introducer: c - 0x40, from: i + 1) ?? i + 1
            default:
                if c == Self.tab || !Self.isControl(c) { put(c) }
                i += 1
            }
        }
    }

    /// Reads the rest of an escape sequence that starts at `start` and returns where it ends, or
    /// nil when it is not a sequence.
    private mutating func readEscape(_ s: [UInt16], introducer: UInt16, from start: Int) -> Int? {
        var i = start
        if introducer == UInt16(UInt8(ascii: "[")) {
            while i < s.count, (0x20...0x3F).contains(s[i]) { i += 1 }
            guard i < s.count, (0x40...0x7E).contains(s[i]) else { return i }
            apply(final: s[i], parameters: s[start..<i])
            return i + 1
        }
        if Self.hiddenStrings.contains(introducer) {
            while i < s.count {
                switch s[i] {
                case Self.bell, Self.stringTerminator, Self.cancel, Self.substitute:
                    return i + 1
                case Self.escape, Self.lineFeed:
                    // An escape ends the string; a line feed means that its end was lost.
                    return i
                default:
                    i += 1
                }
            }
            return i
        }
        if (0x20...0x2F).contains(introducer) {
            while i < s.count, (0x20...0x2F).contains(s[i]) { i += 1 }
            return i < s.count && !Self.isControl(s[i]) ? i + 1 : i
        }
        guard (0x30...0x7E).contains(introducer) else { return nil }
        if Self.rowMoves.contains(introducer) { jump() }
        return i
    }

    private mutating func apply(final: UInt16, parameters: ArraySlice<UInt16>) {
        // A sequence marked with one of `<=>?` sets a mode and moves nothing.
        if let first = parameters.first, first >= 0x3C { return }
        let digits = parameters.prefix { (0x30...0x39).contains($0) }
        let number = Int(String(decoding: digits, as: UTF16.self))
        let count = max(1, number ?? 1)
        switch UInt8(truncatingIfNeeded: final) {
        case UInt8(ascii: "D"):
            moveBack(count)
        case UInt8(ascii: "C"):
            if count <= units.count - cursor { moveForward(count) } else { jump() }
        case UInt8(ascii: "K"), UInt8(ascii: "J"):
            if parameters.isEmpty || (number == 0 && digits.count == parameters.count) {
                units.removeLast(units.count - cursor)
            }
        case UInt8(ascii: "P"):
            maskSecrets(keptFrom: cursor + min(count, units.count - cursor))
            units.removeSubrange(cursor..<cursor + min(count, units.count - cursor))
        case UInt8(ascii: "@"):
            pendingInserts = count
        default:
            if Self.cursorMoves.contains(final) { jump() }
        }
    }

    // MARK: - Writing

    private mutating func put(_ c: UInt16) {
        // A space or quote ends a value, so what follows it would no longer belong to the name.
        maskSecrets(keptFrom: pendingInserts > 0 ? cursor : cursor + 1, splitsValue: !Self.wordUnits.contains(c))
        if cursor == units.count {
            units.append(c)
        } else if pendingInserts > 0 {
            units.insert(c, at: cursor)
            pendingInserts -= 1
        } else {
            units[cursor] = c
        }
        cursor += 1
    }

    private mutating func moveBack(_ count: Int) {
        cursor = max(lineStart, units.count - Self.editableUnits, cursor - count)
        pendingInserts = 0
        needsSecretCheck = true
    }

    private mutating func moveForward(_ count: Int) {
        cursor += count
        pendingInserts = 0
    }

    private mutating func endLine() {
        units.append(Self.lineFeed)
        lineStart = units.count
        cursor = lineStart
        pendingInserts = 0
    }

    private mutating func jump() {
        if units.count > lineStart, units.last != Self.softBreak { units.append(Self.softBreak) }
        cursor = units.count
        pendingInserts = 0
    }

    // MARK: - Secrets

    /// Masks the secrets right of the cursor, before an edit there that keeps the old text from
    /// `rest` on. Masks to the end of the line, in place, so that later output can still replace it.
    private mutating func maskSecrets(keptFrom rest: Int, splitsValue: Bool = false) {
        guard needsSecretCheck || (keptSecret && splitsValue),
              units.dropFirst(rest).contains(where: { $0 > Self.space }) else { return }
        needsSecretCheck = false
        keptSecret = false
        let start = max(lineStart, cursor - Self.nameUnits)
        checkedUnits += units.count - start
        guard checkedUnits <= Self.maximumCheckedUnits else {
            // Not checked, so not shown.
            units.removeLast(units.count - cursor)
            return
        }
        let line = secrets(in: start..<units.count)
        guard line.count > 0 else { return }
        // A secret that starts left of the cursor keeps its name, so the redactor still finds it.
        if !splitsValue, line.first < cursor, max(1, secrets(in: start..<cursor).count) >= line.count {
            keptSecret = true
            return
        }
        // A split value goes as a whole: the start of a password in a link is only known by its end.
        for i in units.indices.dropFirst(splitsValue ? line.first : max(cursor, line.first)) where units[i] > Self.space {
            units[i] = Self.mask
        }
    }

    /// How many values the redactor hides in a part of the line, and where the first one starts.
    private func secrets(in range: Range<Int>) -> (count: Int, first: Int) {
        // The redactor reads a vertical tab as a soft break.
        let part = units[range].map { $0 == Self.softBreak ? Self.verticalTab : $0 }
        let pieces = DiagnosticsRedactor.redact(String(decoding: part, as: UTF16.self))
            .components(separatedBy: DiagnosticsRedactor.generic)
        return (pieces.count - 1, range.lowerBound + pieces[0].utf16.count)
    }
}
