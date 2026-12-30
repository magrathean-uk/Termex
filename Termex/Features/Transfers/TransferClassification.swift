import Foundation

/// One definition of transfer groups, shared by the queue sheet, the toolbar
/// badge, the terminal summary and the dashboard count.
enum TransferGroup: Equatable {
    /// Queued, running or retrying: work the engine is doing or about to do.
    case inProgress
    /// Failed, paused, resumable or unverified: the user may need to act.
    case needsAttention
    /// Verified completions and cancellations.
    case recent

    init(_ state: TransferRecord.State) {
        switch state {
        case .queued, .running, .retrying:
            self = .inProgress
        case .failed, .paused, .resumable, .completedUnverified:
            self = .needsAttention
        case .completedVerified, .cancelled:
            self = .recent
        }
    }
}

enum TransferClassification {
    /// Merges sources, dropping repeated ids (first occurrence wins) so a record
    /// that appears in both lists, or twice in one, is shown once.
    static func unique(_ records: [TransferRecord]) -> [TransferRecord] {
        var seen = Set<UUID>()
        return records.filter { seen.insert($0.id).inserted }
    }

    static func records(_ records: [TransferRecord], in group: TransferGroup) -> [TransferRecord] {
        unique(records).filter { TransferGroup($0.state) == group }
    }

    static func inProgress(_ records: [TransferRecord]) -> [TransferRecord] {
        self.records(records, in: .inProgress)
    }

    static func needsAttention(_ records: [TransferRecord]) -> [TransferRecord] {
        self.records(records, in: .needsAttention)
    }

    static func recent(_ records: [TransferRecord]) -> [TransferRecord] {
        self.records(records, in: .recent)
    }

    /// Waiting, running or paused: the engine still holds the transfer, so it can be cancelled.
    static func canCancel(_ state: TransferRecord.State) -> Bool {
        state.isUnfinished
    }
}

/// One reading of the queue for the Transfers sheet, so that a long queue is sorted once for each update and
/// that emptiness, rows and animations agree.
struct TransferSheetSections {
    static let recentLimit = 50

    let inProgress: [TransferRecord]
    let attention: [TransferRecord]
    let detached: [TransferRecord]
    let recent: [TransferRecord]
    let canCancelAny: Bool

    init(records: [TransferRecord], detached: [TransferRecord]) {
        let groups = Dictionary(grouping: TransferClassification.unique(records)) { TransferGroup($0.state) }
        inProgress = Self.sorted(groups[.inProgress] ?? []) { $0.createdAt } by: { $0 < $1 }
        attention = Self.sorted(groups[.needsAttention] ?? []) { $0.finishedAt ?? $0.createdAt } by: { $0 > $1 }
        recent = Self.sorted(groups[.recent] ?? []) { $0.finishedAt ?? $0.createdAt } by: { $0 > $1 }
        self.detached = Self.sorted(detached) { $0.createdAt } by: { $0 > $1 }
        canCancelAny = groups.values.joined().contains { TransferClassification.canCancel($0.state) }
    }

    var isEmpty: Bool {
        inProgress.isEmpty && attention.isEmpty && recent.isEmpty && detached.isEmpty
    }

    /// Reads each date once, because a stored property costs far more to read than a value. Keeps ties in order.
    private static func sorted(
        _ records: [TransferRecord], date: (TransferRecord) -> Date, by areInOrder: (Date, Date) -> Bool
    ) -> [TransferRecord] {
        records.map { (date: date($0), record: $0) }.sorted { areInOrder($0.date, $1.date) }.map(\.record)
    }
}
