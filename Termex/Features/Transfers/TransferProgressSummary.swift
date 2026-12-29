import Foundation

/// Aggregate progress of running transfers, shown on the Files control in the accessory row and on the dashboard.
enum TransferProgressSummary {
    /// How far the batches that still have work in them have got (0...1), or nil when nothing is running.
    /// `records` must hold the finished transfers as well: without them, progress would start again after each file.
    static func fraction(for records: [TransferRecord]) -> Double? {
        let unique = TransferClassification.unique(records)
        let batches = Set(unique.lazy.filter { TransferGroup($0.state) == .inProgress }.map(\.batchID))
        guard !batches.isEmpty else { return nil }
        let counted = unique.filter { batches.contains($0.batchID) }
        // Bytes say nothing about a waiting file of unknown size, so every file then counts the same.
        if counted.contains(where: { $0.bytesTotal <= 0 && !isSettled($0) }) {
            return counted.reduce(0) { $0 + fraction(of: $1) } / Double(counted.count)
        }
        let total = counted.reduce(0) { $0 + Double($1.bytesTotal) }
        let done = counted.reduce(0) { $0 + Double($1.bytesTotal) * fraction(of: $1) }
        guard total > 0 else { return 0 }
        return min(1, max(0, done / total))
    }

    /// Running transfers of the engine, falling back to the UI-test fixtures.
    @MainActor
    static func fraction(engine: TransferEngine) -> Double? {
        fraction(for: engine.active + engine.recent) ?? fraction(for: TransferUITestFixtures.active)
    }

    private static func fraction(of record: TransferRecord) -> Double {
        if isSettled(record) { return 1 }
        guard record.bytesTotal > 0 else { return 0 }
        return min(1, max(0, Double(record.bytesTransferred) / Double(record.bytesTotal)))
    }

    /// No work is left for the transfer, whatever its result.
    private static func isSettled(_ record: TransferRecord) -> Bool {
        !record.state.isUnfinished
    }
}
