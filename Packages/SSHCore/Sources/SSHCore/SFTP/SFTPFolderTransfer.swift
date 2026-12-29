import Foundation

/// What a folder transfer copied and what it left out. A link, an entry of
/// unknown type or a single unreadable file does not end the transfer, so the
/// caller has to tell the user when `isComplete` is false.
public struct SFTPFolderTransferResult: Equatable, Sendable {
    public enum SkipReason: Equatable, Sendable {
        /// Links are not followed: one can lead out of the chosen folder.
        case symbolicLink
        /// Neither a file nor a folder, or the server does not say which.
        case unknownType
        /// A name that cannot be a file name, such as one with a slash in it.
        case unsafeName
    }

    public struct SkippedItem: Equatable, Sendable {
        /// On the server for a download, inside the chosen folder for an upload.
        public let path: String
        public let reason: SkipReason

        public init(path: String, reason: SkipReason) {
            self.path = path
            self.reason = reason
        }
    }

    public struct FailedItem: Equatable, Sendable {
        /// On the server for a download, inside the chosen folder for an upload.
        /// For a folder, nothing in it was copied.
        public let path: String
        public let message: String

        public init(path: String, message: String) {
            self.path = path
            self.message = message
        }
    }

    /// SHA-256 over the list of copied files, in listing order.
    public let manifestHash: String
    public let filesTransferred: Int
    public let bytesTransferred: UInt64
    public let skipped: [SkippedItem]
    public let failed: [FailedItem]

    public init(
        manifestHash: String,
        filesTransferred: Int,
        bytesTransferred: UInt64,
        skipped: [SkippedItem] = [],
        failed: [FailedItem] = []
    ) {
        self.manifestHash = manifestHash
        self.filesTransferred = filesTransferred
        self.bytesTransferred = bytesTransferred
        self.skipped = skipped
        self.failed = failed
    }

    public var isComplete: Bool { skipped.isEmpty && failed.isEmpty }

    /// What the user has to know about an incomplete copy, or nil. It holds
    /// names from the server, which can contain control characters.
    public var leftOutSummary: String? {
        var sentences: [String] = []
        if let first = failed.first {
            sentences.append("Could not copy \(Self.count(failed.count, "item")): \(Self.names(failed.lazy.map(\.path))).")
            sentences.append(first.message.hasSuffix(".") ? first.message : first.message + ".")
        }
        let links = skipped.filter { $0.reason == .symbolicLink }
        if !links.isEmpty {
            sentences.append("Skipped \(Self.count(links.count, "link")): \(Self.names(links.lazy.map(\.path))).")
        }
        let unknown = skipped.filter { $0.reason == .unknownType }
        if !unknown.isEmpty {
            sentences.append("Skipped \(Self.count(unknown.count, "item")) of unknown type: \(Self.names(unknown.lazy.map(\.path))).")
        }
        let unsafeCount = skipped.count { $0.reason == .unsafeName }
        if unsafeCount > 0 {
            sentences.append("Skipped \(Self.count(unsafeCount, "item")) with an unusable name.")
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    private static func count(_ number: Int, _ noun: String) -> String {
        number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
    }

    private static func names(_ paths: some RandomAccessCollection<String>) -> String {
        let shown = paths.prefix(5).map { $0.split(separator: "/").last.map(String.init) ?? $0 }
        let rest = paths.count - shown.count
        return shown.joined(separator: ", ") + (rest > 0 ? " and \(rest) more" : "")
    }
}

/// Limits the READ and WRITE requests that the files of one folder transfer
/// have outstanding together, so that several files at once do not ask the
/// server for more than a single large one does.
actor SFTPRequestLimiter {
    private var available: Int
    private var nextWaiterID: UInt64 = 0
    private var waiters: [(id: UInt64, continuation: CheckedContinuation<Void, Error>)] = []

    init(limit: Int) {
        available = max(limit, 1)
    }

    func withPermit<T: Sendable>(_ request: @Sendable () async throws -> T) async throws -> T {
        try await acquire()
        defer { release() }
        return try await request()
    }

    private func acquire() async throws {
        try Task.checkCancellation()
        if available > 0 {
            available -= 1
            return
        }
        let id = nextWaiterID
        nextWaiterID += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append((id, continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func release() {
        if waiters.isEmpty {
            available += 1
        } else {
            // The permit goes straight to the one that has waited longest.
            waiters.removeFirst().continuation.resume()
        }
    }

    private func cancelWaiter(_ id: UInt64) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}

/// Adds up the bytes of the files that are on their way at the same time.
final class SFTPFolderByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var finishedBytes: UInt64 = 0
    private var bytesByPath: [String: UInt64] = [:]

    var bytes: UInt64 { lock.withLock { bytesByPath.values.reduce(finishedBytes, +) } }

    func update(_ path: String, bytes: UInt64) {
        lock.withLock { bytesByPath[path] = bytes }
    }

    /// `bytes` is 0 for a file that could not be copied.
    func finish(_ path: String, bytes: UInt64) {
        lock.withLock {
            bytesByPath[path] = nil
            finishedBytes += bytes
        }
    }
}

/// Runs the items of a folder transfer, a few at a time. `finished` gets each
/// outcome and returns the items that it adds, such as the contents of a
/// listed folder. `report` is called after each outcome and in between, always
/// from here, so that callers get their progress one update at a time.
func runSFTPFolderItems<Item: Sendable, Outcome: Sendable>(
    _ items: [Item],
    atOnce limit: Int,
    run: @escaping @Sendable (Item) async throws -> Outcome,
    finished: (Outcome) -> [Item],
    report: () -> Void
) async throws {
    // nil is the clock for `report`.
    try await withThrowingTaskGroup(of: Outcome?.self) { group in
        func startClock() {
            group.addTask {
                try await Task.sleep(nanoseconds: 100_000_000)
                return nil
            }
        }

        var waiting = Array(items.reversed())
        var running = 0
        startClock()
        while true {
            while running < limit, let item = waiting.popLast() {
                group.addTask { try await run(item) }
                running += 1
            }
            guard running > 0, let event = try await group.next() else { break }
            if let outcome = event {
                running -= 1
                waiting.append(contentsOf: finished(outcome).reversed())
            } else {
                startClock()
            }
            report()
        }
        group.cancelAll()
    }
}
