import Foundation

/// A line of the retained transcript that contains the query.
public struct TranscriptSearchMatch: Identifiable, Hashable, Sendable {
    /// The line, or the part around its first hit when it is long. "…" marks each end that was cut off.
    public let preview: String
    /// Absolute byte offset of the start of the line in everything ever recorded. It does not change
    /// when older output is trimmed or new output arrives, so it identifies the match across refreshes.
    public let offset: Int

    public var id: Int { offset }

    public init(preview: String, offset: Int) {
        self.preview = preview
        self.offset = offset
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

/// A bounded copy of the retained transcript, or of its newest part, safe to hand to a background task.
struct TranscriptSnapshot: Sendable {
    let chunks: [Data]
    /// Absolute offset of the first byte in `chunks`.
    let startOffset: Int
    /// Absolute offset of the oldest byte still retained; everything before it has been trimmed.
    let historyStart: Int

    init(chunks: [Data], startOffset: Int, historyStart: Int? = nil) {
        self.chunks = chunks
        self.startOffset = startOffset
        self.historyStart = historyStart ?? startOffset
    }

    var endOffset: Int { startOffset + chunks.reduce(0) { $0 + $1.count } }
}

/// Splits raw terminal output into readable lines (escape sequences and control characters removed), each
/// with the absolute offset of its first byte. It keeps its place between calls, so a line, an escape
/// sequence or a CR LF pair may be split anywhere.
struct TranscriptLineParser: Sendable {
    /// A full-screen program can draw for megabytes without one line end. Such output is cut into lines of
    /// this many raw bytes, so that the unfinished line stays small.
    static let maxLineBytes = 64 * 1024

    private enum Mode { case text, esc, csi, string, stringEsc, intermediates }

    /// Absolute offset of the next byte to read.
    private(set) var position: Int
    private var lineStart: Int
    private var line: [UInt8] = []
    private var mode = Mode.text
    private var skipLF = false

    init(startOffset: Int) {
        position = startOffset
        lineStart = startOffset
    }

    /// The text after the last line end, nil when there is none.
    var unfinishedLine: (offset: Int, text: String)? {
        line.isEmpty ? nil : (lineStart, String(decoding: line, as: UTF8.self))
    }

    /// Drops the unfinished line if its start has been trimmed from the history.
    mutating func forget(before offset: Int) {
        guard lineStart < offset else { return }
        line.removeAll()
        lineStart = position
    }

    /// Reads `data`, which follows on from everything read before. Throws `CancellationError` when
    /// `isCancelled` says so; the parser cannot be used any further then.
    mutating func consume(_ data: Data, isCancelled: () -> Bool, onLine: (Int, String) -> Void) throws {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for byte in bytes {
                if position & 0xFFFF == 0, isCancelled() { throw CancellationError() }
                consume(byte, onLine: onLine)
                position += 1
            }
        }
    }

    private mutating func consume(_ byte: UInt8, onLine: (Int, String) -> Void) {
        switch mode {
        case .esc:
            switch byte {
            case 0x5B: mode = .csi
            case 0x5D, 0x50, 0x58, 0x5E, 0x5F: mode = .string
            case 0x20...0x2F: mode = .intermediates
            default: mode = .text
            }
            return
        case .csi:
            if (0x40...0x7E).contains(byte) { mode = .text }
            return
        case .intermediates:
            if !(0x20...0x2F).contains(byte) { mode = .text }
            return
        case .string:
            if byte == 0x07 { mode = .text } else if byte == 0x1B { mode = .stringEsc }
            return
        case .stringEsc:
            mode = byte == 0x5C ? .text : (byte == 0x1B ? .stringEsc : .string)
            return
        case .text:
            break
        }

        if skipLF {
            skipLF = false
            if byte == 0x0A {
                lineStart = position + 1
                return
            }
        }
        switch byte {
        case 0x1B: mode = .esc
        case 0x0A: endLine(nextStart: position + 1, onLine: onLine)
        case 0x0D:
            // Treated as a line break (a lone CR would otherwise hide text a progress bar overwrote).
            endLine(nextStart: position + 1, onLine: onLine)
            skipLF = true
        case 0x00...0x08, 0x0B, 0x0C, 0x0E...0x1A, 0x1C...0x1F, 0x7F: break
        default:
            // Never between the bytes of one character.
            if position - lineStart >= Self.maxLineBytes, byte & 0xC0 != 0x80 {
                endLine(nextStart: position, onLine: onLine)
            }
            line.append(byte)
        }
    }

    private mutating func endLine(nextStart: Int, onLine: (Int, String) -> Void) {
        if !line.isEmpty {
            onLine(lineStart, String(decoding: line, as: UTF8.self))
            line.removeAll(keepingCapacity: true)
        }
        lineStart = nextStart
    }
}

/// The newest matches of a query, with a count of the ones left out.
struct TranscriptSearchResults: Sendable, Equatable {
    /// Oldest first.
    var matches: [TranscriptSearchMatch] = []
    var olderMatchCount = 0
}

/// The matches of one query in the transcript. After the first pass only output that is new since then is
/// read, and matches whose line was trimmed are dropped.
struct TranscriptSearchIndex: Sendable {
    static let maxPreviewCharacters = 400
    /// A list this long is already past reading; more would only slow the view down.
    static let maxPublishedMatches = 1000

    private let needle: String
    private var parser: TranscriptLineParser?
    /// Matches in finished lines, oldest first.
    private var matches: [TranscriptSearchMatch] = []

    init(query: String) {
        needle = Self.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Folds text the way search compares it.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Finds every line containing the query (case- and diacritic-insensitive). `snapshot` must reach back to
    /// the end of the previous one, or to the start of the history. Throws `CancellationError` if cancelled;
    /// the index cannot be used any further then.
    mutating func update(
        with snapshot: TranscriptSnapshot,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> TranscriptSearchResults {
        if isCancelled() { throw CancellationError() }
        guard !needle.isEmpty else { return TranscriptSearchResults() }

        var reader = parser ?? TranscriptLineParser(startOffset: snapshot.startOffset)
        if reader.position < snapshot.startOffset {
            // Output came and was trimmed again between two passes: go on with what is left.
            reader = TranscriptLineParser(startOffset: snapshot.startOffset)
        }
        reader.forget(before: snapshot.historyStart)
        let trimmedMatches = matches.prefix(while: { $0.offset < snapshot.historyStart }).count
        matches.removeFirst(trimmedMatches)

        var chunkStart = snapshot.startOffset
        for chunk in snapshot.chunks {
            let unread = chunk.dropFirst(max(0, reader.position - chunkStart))
            chunkStart += chunk.count
            guard !unread.isEmpty else { continue }
            try reader.consume(unread, isCancelled: isCancelled) { offset, text in
                if let found = match(in: text, offset: offset) { matches.append(found) }
            }
        }
        parser = reader

        // The last line can still grow, so its match is worked out afresh each time.
        var newest = Array(matches.suffix(Self.maxPublishedMatches))
        var total = matches.count
        if let line = reader.unfinishedLine, let last = match(in: line.text, offset: line.offset) {
            total += 1
            newest.append(last)
            if newest.count > Self.maxPublishedMatches { newest.removeFirst() }
        }
        return TranscriptSearchResults(matches: newest, olderMatchCount: total - newest.count)
    }

    private func match(in text: String, offset: Int) -> TranscriptSearchMatch? {
        let folded = Self.fold(text)
        guard let hit = folded.range(of: needle) else { return nil }
        return TranscriptSearchMatch(preview: excerpt(of: text, folded: folded, hit: hit), offset: offset)
    }

    /// At most `maxPreviewCharacters` of the line, with the same amount of text on both sides of the hit where
    /// there is enough. A hit that is longer than that is shown from its start.
    private func excerpt(of text: String, folded: String, hit: Range<String.Index>) -> String {
        let limit = Self.maxPreviewCharacters
        guard text.utf8.count > limit, case let count = text.count, count > limit else { return text }
        let hitLength = folded.distance(from: hit.lowerBound, to: hit.upperBound)
        let hitStart = Self.position(in: text, count: count, folded: folded, index: hit.lowerBound)
        let start = min(max(0, hitStart - max(0, limit - hitLength) / 2), count - limit)
        let part = text.dropFirst(start).prefix(limit)
        return (start > 0 ? "…" : "") + part + (start + limit < count ? "…" : "")
    }

    /// The character of `text` that `index` in its folded copy came from. Folding can change the number of
    /// characters: it makes two out of some ligatures, for example.
    private static func position(in text: String, count: Int, folded: String, index: String.Index) -> Int {
        let target = folded.distance(from: folded.startIndex, to: index)
        guard folded.count != count else { return target }
        // The longest start of the text that folds to no more than what is before the hit.
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high + 1) / 2
            if fold(String(text.prefix(middle))).count <= target { low = middle } else { high = middle - 1 }
        }
        return low
    }
}

/// Keeps the index of one query and works on it away from the main actor.
actor TranscriptSearcher {
    private var index: TranscriptSearchIndex

    init(query: String) {
        index = TranscriptSearchIndex(query: query)
    }

    /// Stops early when the calling task is cancelled.
    func update(with snapshot: TranscriptSnapshot) throws -> TranscriptSearchResults {
        try index.update(with: snapshot)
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
        let needle = TranscriptSearchIndex.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return nil }
        let foldedPreview = TranscriptSearchIndex.fold(preview)
        let excerpt = Excerpt(preview: preview, needle: needle)
        // One row of each line: the one with the first hit. The others count only when no row holds that hit
        // whole, for example because it is wrapped itself.
        var firstHits: [Int] = []
        var candidates: [Int] = []
        for (index, row) in rows.enumerated() {
            let text = TranscriptSearchIndex.fold(row.trimmingCharacters(in: .whitespacesAndNewlines))
            // A row is a whole line, or one wrapped fragment of the matched line.
            guard !text.isEmpty, let hit = text.range(of: needle) else { continue }
            if excerpt?.showsFirstHit(of: text, at: hit.lowerBound) == true { firstHits.append(index) }
            if foldedPreview.contains(text) { candidates.append(index) }
        }
        if !firstHits.isEmpty { candidates = firstHits }
        let pick = candidates.count - 1 - laterIdenticalMatches
        return candidates.indices.contains(pick) ? candidates[pick] : nil
    }

    /// A folded preview without the marks at its cut ends, and the place of its first hit.
    private struct Excerpt {
        var characters: [Character]
        var firstHit: Int
        var isCutAtStart = false
        var isCutAtEnd = false

        init?(preview: String, needle: String) {
            var text = Substring(preview)
            if text.count > TranscriptSearchIndex.maxPreviewCharacters {
                isCutAtStart = text.first == "…"
                isCutAtEnd = text.last == "…"
                text = text.dropFirst(isCutAtStart ? 1 : 0).dropLast(isCutAtEnd ? 1 : 0)
            }
            let folded = TranscriptSearchIndex.fold(String(text))
            guard let hit = folded.range(of: needle) else { return nil }
            characters = Array(folded)
            firstHit = folded.distance(from: folded.startIndex, to: hit.lowerBound)
        }

        /// Whether the row, laid over the excerpt so that its first hit is on the first hit there, says the same.
        /// It may only reach past an end that was cut off.
        func showsFirstHit(of row: String, at hit: String.Index) -> Bool {
            let start = firstHit - row.distance(from: row.startIndex, to: hit)
            guard start >= 0 || isCutAtStart, start + row.count <= characters.count || isCutAtEnd else { return false }
            return zip(start..., row).allSatisfy { place, character in
                !characters.indices.contains(place) || characters[place] == character
            }
        }
    }
}
