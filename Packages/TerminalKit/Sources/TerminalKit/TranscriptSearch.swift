import Foundation

/// A line of the retained transcript that contains the query.
public struct TranscriptSearchMatch: Identifiable, Hashable, Sendable {
    /// Index of the line within the retained transcript at the time it was indexed. It shifts when
    /// old output is trimmed, so use `id` to track a match over time.
    public let lineIndex: Int
    public let preview: String
    /// Absolute byte offset of the start of the line in everything ever recorded. It does not change
    /// when older output is trimmed or new output arrives, so it identifies the match across refreshes.
    public let offset: Int

    public var id: Int { offset }

    public init(lineIndex: Int, preview: String, offset: Int? = nil) {
        self.lineIndex = lineIndex
        self.preview = preview
        self.offset = offset ?? lineIndex
    }
}

/// What the search UI should present. `noMatches` is only reported once a search for the current
/// query has completed.
public enum TranscriptSearchState: Equatable, Sendable {
    case idle
    case searching
    case results
    case noMatches
}

/// Where the selected match was shown.
public enum TranscriptRevealState: Equatable, Sendable {
    case none
    /// Found in the terminal's own scrollback and scrolled to (buffer row).
    case liveBuffer(row: Int)
    /// No matching row is left in the terminal buffer: only the retained excerpt is shown.
    case earlierHistory(TranscriptSearchMatch)
}

/// A bounded copy of the retained transcript, safe to hand to a background task.
public struct TranscriptSnapshot: Sendable {
    public let chunks: [Data]
    /// Absolute offset of the first retained byte.
    public let startOffset: Int

    public init(chunks: [Data], startOffset: Int) {
        self.chunks = chunks
        self.startOffset = startOffset
    }

    public var byteCount: Int { chunks.reduce(0) { $0 + $1.count } }
    public var endOffset: Int { startOffset + byteCount }
}

public enum TranscriptSearchIndexer {
    static let maxPreviewCharacters = 400

    /// Folds text the way search compares it.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Splits raw terminal output into readable lines (escape sequences and control characters
    /// removed). Each line carries the absolute offset of its first byte. Throws `CancellationError`
    /// when the surrounding task is cancelled.
    public static func readableLines(
        in snapshot: TranscriptSnapshot,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> [(offset: Int, text: String)] {
        var data = Data(capacity: snapshot.byteCount)
        for chunk in snapshot.chunks { data.append(chunk) }
        return try readableLines(in: data, startOffset: snapshot.startOffset, isCancelled: isCancelled)
    }

    public static func readableLines(
        in data: Data,
        startOffset: Int,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> [(offset: Int, text: String)] {
        enum Mode { case text, esc, csi, string, stringEsc, intermediates }
        var lines: [(offset: Int, text: String)] = []
        var line: [UInt8] = []
        var lineStart = startOffset
        var mode = Mode.text

        func flush(nextStart: Int) {
            lines.append((lineStart, String(decoding: line, as: UTF8.self)))
            line.removeAll(keepingCapacity: true)
            lineStart = nextStart
        }

        var position = startOffset
        var skipLF = false
        for byte in data {
            defer { position += 1 }
            if position & 0xFFFF == 0, isCancelled() { throw CancellationError() }

            switch mode {
            case .esc:
                switch byte {
                case 0x5B: mode = .csi
                case 0x5D, 0x50, 0x58, 0x5E, 0x5F: mode = .string
                case 0x20...0x2F: mode = .intermediates
                default: mode = .text
                }
                continue
            case .csi:
                if (0x40...0x7E).contains(byte) { mode = .text }
                continue
            case .intermediates:
                if !(0x20...0x2F).contains(byte) { mode = .text }
                continue
            case .string:
                if byte == 0x07 { mode = .text } else if byte == 0x1B { mode = .stringEsc }
                continue
            case .stringEsc:
                mode = byte == 0x5C ? .text : (byte == 0x1B ? .stringEsc : .string)
                continue
            case .text:
                break
            }

            if skipLF {
                skipLF = false
                if byte == 0x0A {
                    lineStart = position + 1
                    continue
                }
            }
            switch byte {
            case 0x1B: mode = .esc
            case 0x0A: flush(nextStart: position + 1)
            case 0x0D:
                // Treated as a line break (a lone CR would otherwise hide text a progress bar overwrote).
                flush(nextStart: position + 1)
                skipLF = true
            case 0x09: line.append(byte)
            case 0x00...0x1F, 0x7F: break
            default: line.append(byte)
            }
        }
        if !line.isEmpty { flush(nextStart: position) }
        return lines
    }

    /// Finds every line containing `query` (case- and diacritic-insensitive). Runs on whatever task
    /// calls it; call it off the main actor. Throws `CancellationError` if cancelled.
    public static func search(snapshot: TranscriptSnapshot, query: String) throws -> [TranscriptSearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let needle = fold(trimmed)
        let lines = try readableLines(in: snapshot)
        var results: [TranscriptSearchMatch] = []
        for (index, line) in lines.enumerated() {
            if index & 0xFF == 0 { try Task.checkCancellation() }
            guard !line.text.isEmpty, fold(line.text).contains(needle) else { continue }
            results.append(TranscriptSearchMatch(
                lineIndex: index,
                preview: String(line.text.prefix(maxPreviewCharacters)),
                offset: line.offset
            ))
        }
        return results
    }
}

public enum TranscriptRevealResolver {
    /// Picks the terminal buffer row that genuinely shows the selected match, or nil when the text
    /// is no longer in the buffer.
    ///
    /// - Parameters:
    ///   - rows: buffer rows, top (oldest) first.
    ///   - laterIdenticalMatches: matches after the selected one whose line text is identical, so that
    ///     repeated lines resolve to the right occurrence counting from the newest.
    public static func row(
        in rows: [String],
        query: String,
        preview: String,
        laterIdenticalMatches: Int
    ) -> Int? {
        let needle = TranscriptSearchIndexer.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return nil }
        let foldedPreview = TranscriptSearchIndexer.fold(preview)
        var candidates: [Int] = []
        for (index, row) in rows.enumerated() {
            let text = TranscriptSearchIndexer.fold(row.trimmingCharacters(in: .whitespacesAndNewlines))
            // A row is a whole line, or one wrapped fragment of the matched line.
            guard !text.isEmpty, text.contains(needle), foldedPreview.contains(text) else { continue }
            candidates.append(index)
        }
        let pick = candidates.count - 1 - laterIdenticalMatches
        return candidates.indices.contains(pick) ? candidates[pick] : nil
    }
}
