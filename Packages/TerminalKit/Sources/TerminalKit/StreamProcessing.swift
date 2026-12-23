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
    /// Incomplete trailing multi-byte sequences are buffered until the next call.
    public func decode(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        let input = Array(pending) + Array(bytes)
        pending.removeAll()
        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        var i = 0
        while i < input.count {
            let byte = input[i]
            let seqLen: Int
            if byte & 0x80 == 0 {
                seqLen = 1
            } else if byte >= 0xC2 && byte <= 0xDF {
                seqLen = 2
            } else if byte >= 0xE0 && byte <= 0xEF {
                seqLen = 3
            } else if byte >= 0xF0 && byte <= 0xF4 {
                seqLen = 4
            } else {
                output.append(contentsOf: [0xEF, 0xBF, 0xBD])
                i += 1
                continue
            }
            if i + seqLen > input.count {
                pending = Array(input[i...])
                break
            }
            var valid = true
            for j in 1..<seqLen {
                if input[i + j] & 0xC0 != 0x80 {
                    valid = false
                    break
                }
            }
            if valid, seqLen > 1 {
                let firstContinuation = input[i + 1]
                switch byte {
                case 0xE0 where firstContinuation < 0xA0:
                    valid = false // Overlong 3-byte encoding.
                case 0xED where firstContinuation > 0x9F:
                    valid = false // UTF-16 surrogate range.
                case 0xF0 where firstContinuation < 0x90:
                    valid = false // Overlong 4-byte encoding.
                case 0xF4 where firstContinuation > 0x8F:
                    valid = false // Above U+10FFFF.
                default:
                    break
                }
            }
            if valid {
                output.append(contentsOf: input[i..<(i + seqLen)])
                i += seqLen
            } else {
                output.append(contentsOf: [0xEF, 0xBF, 0xBD])
                i += 1
            }
        }
        return output
    }

    /// Flush any buffered incomplete bytes as replacement characters.
    public func flush() -> [UInt8] {
        guard !pending.isEmpty else { return [] }
        pending.removeAll()
        return [0xEF, 0xBF, 0xBD]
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

    public init(text: String, bracketed: Bool) {
        self.text = text
        self.bracketed = bracketed
    }

    /// The pasted text with escape sequences and control characters stripped (no ESC byte survives) and
    /// each line end as one CR.
    public var sanitizedBytes: [UInt8] {
        PasteSanitizer.payload(for: text)
    }

    /// The bytes to send to the session right away: sanitised, and bracketed when `bracketed`.
    public var encoded: [UInt8] {
        BracketedPaste.encodePaste(text, bracketed: bracketed)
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
        let encoded = paste.encoded
        guard shouldForward?(encoded[...]) ?? true else { return false }
        guard let onPaste else {
            onInput(encoded[...])
            return true
        }
        return onPaste(paste)
    }
}
