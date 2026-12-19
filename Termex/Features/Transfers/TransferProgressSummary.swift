import Foundation

/// Aggregate progress of running transfers, shown on the Files control in the accessory row.
enum TransferProgressSummary {
    /// Fraction complete (0...1) across the running transfers, or nil when none is running.
    static func fraction(for records: [TransferRecord]) -> Double? {
        let running = TransferClassification.inProgress(records)
        guard !running.isEmpty else { return nil }
        let total = running.reduce(0) { $0 + Double($1.bytesTotal) }
        let done = running.reduce(0) { $0 + Double($1.bytesTransferred) }
        guard total > 0 else { return 0 }
        return min(1, max(0, done / total))
    }

    /// Running transfers of the engine, falling back to the UI-test fixtures.
    @MainActor
    static func fraction(engine: TransferEngine) -> Double? {
        fraction(for: engine.active + engine.recent) ?? fraction(for: TransferUITestFixtures.active)
    }
}
