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
            let isNewest = index == chunks.endIndex - 1
            if excess < chunk.count, isNewest || chunk.count > slack,
               let cut = Self.cut(in: chunks[chunks.startIndex...index], from: excess, slack: slack, isNewest: isNewest) {
                cutBytes = cut
                return
            }
            droppedChunks += 1
            excess -= chunk.count
        }
    }

    /// Where the last of `chunks` can start, at `offset` or later. A line start within the slack is best.
    /// Failing that, the newest chunk starts at the next whole character, and an older one goes altogether (nil).
    private static func cut(in chunks: ArraySlice<Data>, from offset: Int, slack: Int, isNewest: Bool) -> Int? {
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
                    if index > 0, bytes[index - 1] == 0x0A { return index }
                    if firstCharacter == nil, byte & 0xC0 != 0x80 { firstCharacter = index }
                    if index - offset >= slack, let firstCharacter { return isNewest ? firstCharacter : nil }
                }
                scanner.consume(byte)
            }
            return isNewest ? firstCharacter : nil
        }
    }
}

/// Follows escape sequences and control strings far enough to tell whether one is open.
private struct EscapeScanner {
    private enum Mode { case text, escape, csi, string, stringEscape }

    private var mode = Mode.text

    var isBetweenSequences: Bool { mode == .text }

    mutating func consume(_ byte: UInt8) {
        switch mode {
        case .text:
            if byte == 0x1B { mode = .escape }
        case .escape, .stringEscape:
            switch byte {
            case 0x5B: mode = .csi
            case 0x5D, 0x50, 0x58, 0x5E, 0x5F: mode = .string
            // Intermediate bytes, a repeated ESC and controls leave the sequence open.
            case 0x00...0x17, 0x19, 0x1B...0x2F: break
            default: mode = .text
            }
        case .csi:
            switch byte {
            case 0x1B: mode = .escape
            case 0x18, 0x1A, 0x40...0x7E: mode = .text
            default: break
            }
        case .string:
            switch byte {
            case 0x1B: mode = .stringEscape
            case 0x07, 0x18, 0x1A: mode = .text
            default: break
            }
        }
    }
}
