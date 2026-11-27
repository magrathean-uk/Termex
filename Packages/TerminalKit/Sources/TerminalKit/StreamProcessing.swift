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
public enum ANSITextSanitizer {
    public static func stripEscapeSequences(from bytes: ArraySlice<UInt8>) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var i = bytes.startIndex
        while i < bytes.endIndex {
            if bytes[i] == 0x1B {
                i += 1
                guard i < bytes.endIndex else { break }
                switch bytes[i] {
                case 0x5B: // CSI sequence: ESC [
                    i += 1
                    while i < bytes.endIndex && bytes[i] >= 0x30 && bytes[i] <= 0x3F { i += 1 }
                    while i < bytes.endIndex && bytes[i] >= 0x20 && bytes[i] <= 0x2F { i += 1 }
                    if i < bytes.endIndex { i += 1 }
                case 0x5D: // OSC sequence: ESC ] ... BEL or ST
                    i += 1
                    while i < bytes.endIndex && bytes[i] != 0x07 && !(bytes[i] == 0x1B && i + 1 < bytes.endIndex && bytes[i + 1] == 0x5C) {
                        i += 1
                    }
                    if i < bytes.endIndex && bytes[i] == 0x07 {
                        i += 1
                    } else if i + 1 < bytes.endIndex {
                        i += 2
                    }
                default:
                    i += 1
                }
            } else {
                output.append(bytes[i])
                i += 1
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
public enum PasteSanitizer {
    public static func sanitize(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        ANSITextSanitizer.stripEscapeSequences(from: bytes)
    }
}

/// Encodes pasted text for the session using xterm bracketed paste delimiters.
///
/// Use `encodePaste` for clipboard text. `wrap` sanitises by default so a paste can never carry its own
/// `ESC[201~` and end the bracket early.
public enum BracketedPaste {
    public static let startSequence: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E] // ESC [ 200 ~
    public static let endSequence: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E]   // ESC [ 201 ~

    /// Encodes pasted text for the session. Escape sequences are always stripped, so the paste can
    /// neither end the bracket early (`ESC[201~`) nor inject control sequences, bracketed or not.
    /// Pass `bracketed` from the terminal's current bracketed-paste mode.
    public static func encodePaste(_ text: String, bracketed: Bool) -> [UInt8] {
        let bytes = Array(text.utf8)
        return bracketed ? wrap(bytes[...]) : PasteSanitizer.sanitize(bytes[...])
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

/// Forwards bytes from the terminal view to the session unchanged.
///
/// SwiftTerm routes everything through its delegate's `send`: typed text, arrow and function keys,
/// shortcuts, and terminal replies (DA/CPR). None of that is a paste, so nothing here wraps or strips.
/// Pastes are encoded separately by `BracketedPaste.encodePaste` before they reach this point.
public struct TerminalInputForwarder {
    private let shouldForward: ((ArraySlice<UInt8>) -> Bool)?
    private let onInput: (ArraySlice<UInt8>) -> Void

    public init(
        shouldForward: ((ArraySlice<UInt8>) -> Bool)?,
        onInput: @escaping (ArraySlice<UInt8>) -> Void
    ) {
        self.shouldForward = shouldForward
        self.onInput = onInput
    }

    public func send(_ data: ArraySlice<UInt8>) {
        guard shouldForward?(data) ?? true else { return }
        onInput(data)
    }
}
