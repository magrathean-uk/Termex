import Foundation

/// Stateful UTF-8 stream decoder that buffers incomplete multi-byte sequences across chunk boundaries.
///
/// SSH data arrives as raw byte chunks that can split multi-byte UTF-8 characters.
/// This decoder holds trailing incomplete bytes until the next chunk completes them,
/// preventing garbage rendering in the terminal emulator.
public final class UTF8StreamDecoder {
    private var pending: [UInt8] = []

    public init() {}

    /// Decodes raw bytes into validated UTF-8, replacing invalid sequences with U+FFFD.
    /// Only the true start of a character is buffered until the next call. A lead byte followed by something
    /// that cannot continue it is replaced at once, so the plain text after it is never held back.
    public func decode(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        guard !pending.isEmpty else { return validated(bytes) }
        let joined: [UInt8] = pending + bytes
        pending.removeAll(keepingCapacity: true)
        return validated(joined[...])
    }

    private func validated(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        bytes.withUnsafeBufferPointer { input in
            var output: [UInt8] = []
            // Only allocate a repair buffer if a byte needs replacing.
            var runStart = 0
            var i = 0
            while i < input.count {
                if input[i] < 0x80 {
                    i += 1
                    continue
                }
                switch Self.character(at: i, in: input) {
                case .complete(let length):
                    i += length
                case .incomplete:
                    output.append(contentsOf: input[runStart..<i])
                    pending.append(contentsOf: input[i...])
                    return output
                case .invalid:
                    if runStart == 0 { output.reserveCapacity(input.count) }
                    output.append(contentsOf: input[runStart..<i])
                    output.append(contentsOf: [0xEF, 0xBF, 0xBD])
                    i += 1
                    runStart = i
                }
            }
            // A full slice can share its array storage until either copy changes.
            if runStart == 0 { return Array(bytes) }
            output.append(contentsOf: input[runStart...])
            return output
        }
    }

    private enum MultiByteCharacter {
        case complete(length: Int)
        /// Every byte present fits, but the input ends before the last one.
        case incomplete
        case invalid
    }

    private static func character(at i: Int, in input: UnsafeBufferPointer<UInt8>) -> MultiByteCharacter {
        let lead = input[i]
        let length: Int
        switch lead {
        case 0xC2...0xDF: length = 2
        case 0xE0...0xEF: length = 3
        case 0xF0...0xF4: length = 4
        default: return .invalid
        }
        for offset in 1..<length {
            guard i + offset < input.count else { return .incomplete }
            let byte = input[i + offset]
            guard byte & 0xC0 == 0x80 else { return .invalid }
            guard offset == 1 else { continue }
            switch lead {
            case 0xE0 where byte < 0xA0: return .invalid // Overlong 3-byte encoding.
            case 0xED where byte > 0x9F: return .invalid // UTF-16 surrogate range.
            case 0xF0 where byte < 0x90: return .invalid // Overlong 4-byte encoding.
            case 0xF4 where byte > 0x8F: return .invalid // Above U+10FFFF.
            default: break
            }
        }
        return .complete(length: length)
    }

    /// Flush any buffered incomplete bytes as replacement characters.
    public func flush() -> [UInt8] {
        guard !pending.isEmpty else { return [] }
        pending.removeAll()
        return [0xEF, 0xBF, 0xBD]
    }
}

/// ISO 8859-1 on the wire for a terminal that works in UTF-8 throughout. Convert what a session receives
/// and what it sends; everything between the two stays UTF-8.
public enum TerminalLatin1 {
    /// Session output as UTF-8. Every byte is one character, so chunks need no joining.
    public static func utf8(from bytes: [UInt8]) -> [UInt8] {
        guard bytes.contains(where: { $0 >= 0x80 }) else { return bytes }
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count + bytes.count / 4)
        for byte in bytes {
            if byte < 0x80 {
                output.append(byte)
            } else {
                output.append(0xC0 | (byte >> 6))
                output.append(0x80 | (byte & 0x3F))
            }
        }
        return output
    }

    /// Session input (keys, pastes, snippets) as ISO 8859-1. A character the encoding does not have goes out
    /// as `?`. Bytes that are not UTF-8, such as an old-style mouse report, pass unchanged.
    public static func bytes(fromUTF8 input: ArraySlice<UInt8>) -> [UInt8] {
        guard input.contains(where: { $0 >= 0x80 }),
              let text = String(bytes: input, encoding: .utf8) else { return Array(input) }
        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        // Composed first: "e" and a combining accent are one Latin 1 character.
        for character in text.precomposedStringWithCanonicalMapping {
            if character.unicodeScalars.allSatisfy({ $0.value <= 0xFF }) {
                output.append(contentsOf: character.unicodeScalars.map { UInt8($0.value) })
            } else {
                output.append(UInt8(ascii: "?"))
            }
        }
        return output
    }
}

/// Shared ANSI/OSC stripping logic used by paste sanitisation.
///
/// Understands the ECMA-48 forms an ESC can introduce:
/// - CSI: `ESC [` parameters (0x30-0x3F), intermediates (0x20-0x2F), final (0x40-0x7E).
/// - OSC: `ESC ]` ... BEL or ST; DCS/SOS/PM/APC (`ESC P`, `X`, `^`, `_`) ... ST. An unterminated string
///   swallows the rest of the input.
/// - SS2/SS3: `ESC N` / `ESC O` plus exactly one printable character (application-mode keys such as
///   `ESC O A`); a control byte after them is kept as text.
/// - Everything else: `ESC` + intermediates (0x20-0x2F) + one final (0x30-0x7E), for example the
///   `ESC ( B` charset designator in xterm's `sgr0`, `ESC # 8`, `ESC 7`, `ESC c`.
/// An ESC with no intermediates followed by anything else (a control byte, another ESC, a non-ASCII byte)
/// is dropped on its own, so that byte is handled as if it stood alone. Intermediates and CSI
/// parameters are consumed with their sequence even when the final byte is invalid; nothing is emitted
/// from a half-parsed sequence, and no ESC byte ever reaches the output.
public enum ANSITextSanitizer {
    public static func stripEscapeSequences(from bytes: ArraySlice<UInt8>) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var i = bytes.startIndex
        let end = bytes.endIndex
        while i < end {
            guard bytes[i] == 0x1B else {
                output.append(bytes[i])
                i += 1
                continue
            }
            i += 1
            guard i < end else { break }
            switch bytes[i] {
            case 0x5B: // CSI
                i += 1
                while i < end && bytes[i] >= 0x30 && bytes[i] <= 0x3F { i += 1 }
                while i < end && bytes[i] >= 0x20 && bytes[i] <= 0x2F { i += 1 }
                if i < end && bytes[i] >= 0x40 && bytes[i] <= 0x7E { i += 1 }
            case 0x5D, 0x50, 0x58, 0x5E, 0x5F: // OSC, DCS, SOS, PM, APC
                let acceptsBEL = bytes[i] == 0x5D
                i += 1
                while i < end {
                    if acceptsBEL && bytes[i] == 0x07 {
                        i += 1
                        break
                    }
                    if bytes[i] == 0x1B && i + 1 < end && bytes[i + 1] == 0x5C {
                        i += 2
                        break
                    }
                    i += 1
                }
            case 0x4E, 0x4F: // SS2, SS3: exactly one following character
                i += 1
                if i < end && bytes[i] >= 0x20 && bytes[i] <= 0x7E { i += 1 }
            default:
                while i < end && bytes[i] >= 0x20 && bytes[i] <= 0x2F { i += 1 }
                if i < end && bytes[i] >= 0x30 && bytes[i] <= 0x7E { i += 1 }
            }
        }
        return output
    }
}

/// Strips ANSI escape sequences from pasted content to prevent terminal injection attacks.
///
/// Clipboard paste attacks can inject escape sequences that:
/// - Clear the screen to hide malicious commands
/// - Set the terminal title to spoof prompts
/// - Manipulate cursor position for visual spoofing
///
/// Other control characters go too, except tab and line ends: the remote terminal driver acts on a pasted
/// Ctrl+C or Ctrl+D even inside a bracketed paste, and the shell then reads the rest as typed input.
public enum PasteSanitizer {
    public static func sanitize(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        droppingControls(ANSITextSanitizer.stripEscapeSequences(from: bytes))
    }

    /// Pasted text as it goes to the session: sanitised, with each line end (CRLF, LF or CR) as the single
    /// CR the Return key sends.
    static func payload(for text: String) -> [UInt8] {
        var output: [UInt8] = []
        var previous: UInt8 = 0
        for byte in sanitize(Array(text.utf8)[...]) {
            if byte != 0x0A {
                output.append(byte)
            } else if previous != 0x0D {
                output.append(0x0D)
            }
            previous = byte
        }
        return output
    }

    /// Drops C0 except tab, LF and CR, then DEL and C1. C1 is matched as its UTF-8 pair (C2 80 to C2 9F),
    /// because the bytes 80 to 9F on their own are also parts of other characters.
    private static func droppingControls(_ bytes: [UInt8]) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var i = bytes.startIndex
        while i < bytes.endIndex {
            let byte = bytes[i]
            if byte == 0xC2, i + 1 < bytes.endIndex, (0x80 ... 0x9F).contains(bytes[i + 1]) {
                i += 2
                continue
            }
            if (byte >= 0x20 && byte != 0x7F) || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                output.append(byte)
            }
            i += 1
        }
        return output
    }
}

/// Encodes pasted text for the session using xterm bracketed paste delimiters.
///
/// Use `encodePaste` for clipboard text. `wrap` sanitises by default so a paste can never carry its own
/// `ESC[201~` and end the bracket early.
public enum BracketedPaste {
    public static let startSequence: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E] // ESC [ 200 ~
    public static let endSequence: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E]   // ESC [ 201 ~

    /// Encodes pasted text for the session. Escape sequences and control characters are always stripped,
    /// so the paste can neither end the bracket early (`ESC[201~`, Ctrl+C) nor inject control sequences,
    /// bracketed or not. Line ends go out as CR in both modes, as in xterm.
    /// Pass `bracketed` from the terminal's current bracketed-paste mode.
    public static func encodePaste(_ text: String, bracketed: Bool) -> [UInt8] {
        let payload = PasteSanitizer.payload(for: text)
        return bracketed ? wrap(payload[...], sanitize: false) : payload
    }

    public static func wrap(_ bytes: ArraySlice<UInt8>, sanitize: Bool = true) -> [UInt8] {
        let payload = sanitize ? PasteSanitizer.sanitize(bytes) : Array(bytes)
        var wrapped: [UInt8] = []
        wrapped.reserveCapacity(startSequence.count + payload.count + endSequence.count)
        wrapped.append(contentsOf: startSequence)
        wrapped.append(contentsOf: payload)
        wrapped.append(contentsOf: endSequence)
        return wrapped
    }
}

/// One clipboard paste, as the terminal view hands it to the session.
///
/// `bracketed` is the terminal's bracketed-paste mode (2004) at the moment of the paste.
public struct TerminalPaste: Equatable, Sendable {
    public let text: String
    public let bracketed: Bool
    /// The pasted text with controls stripped and each line ending as one CR.
    public let sanitizedBytes: [UInt8]

    public init(text: String, bracketed: Bool) {
        self.init(text: text, bracketed: bracketed, sanitizedBytes: PasteSanitizer.payload(for: text))
    }

    private init(text: String, bracketed: Bool, sanitizedBytes: [UInt8]) {
        self.text = text
        self.bracketed = bracketed
        self.sanitizedBytes = sanitizedBytes
    }

    /// A paste that waited for confirmation may encounter a different terminal mode on delivery.
    public func withBracketedMode(_ bracketed: Bool) -> Self {
        Self(text: text, bracketed: bracketed, sanitizedBytes: sanitizedBytes)
    }

    /// The bytes to send to the session right away: sanitised, and bracketed when `bracketed`.
    public var encoded: [UInt8] {
        bracketed ? BracketedPaste.wrap(sanitizedBytes[...], sanitize: false) : sanitizedBytes
    }
}

/// Forwards bytes from the terminal view to the session unchanged.
///
/// SwiftTerm routes everything through its delegate's `send`: typed text, arrow and function keys,
/// shortcuts, and terminal replies (DA/CPR). None of that is a paste, so nothing here wraps or strips.
/// Clipboard pastes come in through `paste(_:)` instead.
public struct TerminalInputForwarder {
    private let shouldForward: ((ArraySlice<UInt8>) -> Bool)?
    private let onInput: (ArraySlice<UInt8>) -> Void
    private let onPaste: ((TerminalPaste) -> Bool)?

    public init(
        shouldForward: ((ArraySlice<UInt8>) -> Bool)?,
        onPaste: ((TerminalPaste) -> Bool)? = nil,
        onInput: @escaping (ArraySlice<UInt8>) -> Void
    ) {
        self.shouldForward = shouldForward
        self.onPaste = onPaste
        self.onInput = onInput
    }

    public func send(_ data: ArraySlice<UInt8>) {
        guard shouldForward?(data) ?? true else { return }
        onInput(data)
    }

    /// Hands a paste to `onPaste` when one is set, so the session can treat it differently from typed
    /// input (the app holds it in Force Line Mode); otherwise sends its encoded bytes like any other
    /// input. `shouldForward` sees the encoded bytes either way. Returns true when the paste was sent
    /// to the session now, false when it was dropped or held for later.
    @discardableResult
    public func paste(_ paste: TerminalPaste) -> Bool {
        if let onPaste {
            if let shouldForward, !shouldForward(paste.encoded[...]) { return false }
            return onPaste(paste)
        }
        let encoded = paste.encoded
        guard shouldForward?(encoded[...]) ?? true else { return false }
        onInput(encoded[...])
        return true
    }
}
