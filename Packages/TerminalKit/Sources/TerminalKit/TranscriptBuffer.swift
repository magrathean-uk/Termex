import Foundation

struct TranscriptBuffer {
    private var chunks: [Data] = []
    private var startIndex = 0
    private(set) var byteCount = 0
    /// Bytes trimmed off the front so far; keeps offsets stable as old output is dropped.
    private(set) var droppedBytes = 0
    private let maxBytes: Int
    private let trimSlackBytes: Int

    init(maxBytes: Int, trimSlackBytes: Int) {
        self.maxBytes = maxBytes
        self.trimSlackBytes = trimSlackBytes
    }

    var isEmpty: Bool {
        byteCount == 0
    }

    var storedChunks: ArraySlice<Data> {
        chunks[startIndex...]
    }

    mutating func append(_ data: Data) {
        guard !data.isEmpty else { return }
        chunks.append(data)
        byteCount += data.count
        trimIfNeeded()
    }

    /// Absolute offset just past the newest byte.
    var endOffset: Int { droppedBytes + byteCount }

    /// Shares the retained chunks with the search actor. A trim can change the first line, so
    /// that pass needs all the retained bytes, including ones the previous pass saw.
    func searchSnapshot(indexedThrough offset: Int, indexedHistoryStart: Int?) -> TranscriptSnapshot {
        let resumeAt = indexedHistoryStart == droppedBytes ? offset : droppedBytes
        var first = chunks.endIndex
        var firstOffset = endOffset
        while first > startIndex, firstOffset > resumeAt {
            first -= 1
            firstOffset -= chunks[first].count
        }
        return TranscriptSnapshot(chunks: Array(chunks[first...]), startOffset: firstOffset, historyStart: droppedBytes)
    }

    mutating func removeAll(keepingCapacity: Bool) {
        droppedBytes += byteCount
        chunks.removeAll(keepingCapacity: keepingCapacity)
        startIndex = 0
        byteCount = 0
    }

    func flattenedData() -> Data {
        var transcript = Data(capacity: byteCount)
        for chunk in storedChunks {
            transcript.append(chunk)
        }
        return transcript
    }

    private mutating func trimIfNeeded() {
        guard byteCount > maxBytes else { return }
        let trim = TranscriptTrim(
            chunks: storedChunks, byteCount: byteCount, retaining: maxBytes - trimSlackBytes, slack: trimSlackBytes
        )
        for _ in 0..<trim.droppedChunks {
            byteCount -= chunks[startIndex].count
            droppedBytes += chunks[startIndex].count
            // Drop the payload now, even when compacting the array can wait.
            chunks[startIndex] = Data()
            startIndex += 1
        }
        if trim.cutBytes > 0 {
            // Copy the suffix so the original oversized allocation can be released.
            chunks[startIndex] = Data(chunks[startIndex].dropFirst(trim.cutBytes))
            byteCount -= trim.cutBytes
            droppedBytes += trim.cutBytes
        }
        if startIndex > 128, startIndex * 2 > chunks.count {
            chunks.removeFirst(startIndex)
            startIndex = 0
        }
    }
}
