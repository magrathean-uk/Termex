import Foundation

/// Decides what a full transcript gives up at its front: whole chunks, and the start of one large chunk.
///
/// Small chunks go whole. A chunk larger than the slack is cut instead, or a single large output event would
/// take the newest text with it. A cut never lies inside an escape sequence, a control string or a character,
/// so a rebuilt view and the search can start reading there.
struct TranscriptTrim: Equatable {
    /// Whole chunks to drop, oldest first.
    var droppedChunks = 0
    /// Bytes to cut off the start of the chunk after them.
    var cutBytes = 0

    init(chunks: ArraySlice<Data>, byteCount: Int, retaining retainedCount: Int, slack: Int) {
        var excess = byteCount - retainedCount
        for index in chunks.indices where excess > 0 {
            let chunk = chunks[index]
            if excess < chunk.count, chunk.count > slack || index == chunks.endIndex - 1,
               let cut = Self.cut(in: chunks[chunks.startIndex...index], from: excess, slack: slack) {
                cutBytes = cut
                return
            }
            droppedChunks += 1
            excess -= chunk.count
        }
    }

    /// Where the last of `chunks` can start, at `offset` or later. A line start within the slack is best,
    /// or else the next whole character. Nil when the chunk ends inside a sequence that covers all of the rest.
    private static func cut(in chunks: ArraySlice<Data>, from offset: Int, slack: Int) -> Int? {
        guard let last = chunks.last else { return nil }
        var scanner = EscapeScanner()
        // Read from the oldest chunk, because a sequence can start in one chunk and end in the next.
        for chunk in chunks.dropLast() {
            chunk.withUnsafeBytes { bytes in
                for byte in bytes { scanner.consume(byte) }
            }
        }
        return last.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var firstCharacter: Int?
            for index in bytes.indices {
                let byte = bytes[index]
                if index >= offset, scanner.isBetweenSequences {
                    if index > 0, startsLine(byte, after: bytes[index - 1]) { return index }
                    if firstCharacter == nil, byte & 0xC0 != 0x80 { firstCharacter = index }
                    if index - offset >= slack, let firstCharacter { return firstCharacter }
                }
                scanner.consume(byte)
            }
            return firstCharacter
        }
    }

    /// A line ends with LF, CR LF or a lone CR, as in the search.
    private static func startsLine(_ byte: UInt8, after previous: UInt8) -> Bool {
        previous == 0x0A || (previous == 0x0D && byte != 0x0A)
    }
}

/// Follows escape sequences and control strings far enough to tell whether one is open, by the rules of the
/// emulator's parser.
private struct EscapeScanner {
    private enum Mode { case text, escape, csi, string, stringOrBell }

    private var mode = Mode.text

    var isBetweenSequences: Bool { mode == .text }

    mutating func consume(_ byte: UInt8) {
        switch mode {
        case .text:
            if byte == 0x1B { mode = .escape }
        case .escape:
            switch byte {
            case 0x5B: mode = .csi
            // BEL ends OSC and APC. In DCS, SOS and PM it is content.
            case 0x5D, 0x5F: mode = .stringOrBell
            case 0x50, 0x58, 0x5E: mode = .string
            // Intermediate bytes, a repeated ESC and controls leave the sequence open.
            case 0x00...0x17, 0x19, 0x1B...0x2F, 0x7F: break
            default: mode = .text
            }
        case .csi:
            switch byte {
            case 0x1B: mode = .escape
            case 0x18, 0x1A, 0x40...0x7E: mode = .text
            default: break
            }
        case .string, .stringOrBell:
            switch byte {
            // The start of the terminator, or of another sequence.
            case 0x1B: mode = .escape
            case 0x07 where mode == .stringOrBell: mode = .text
            case 0x18, 0x1A: mode = .text
            default: break
            }
        }
    }
}
