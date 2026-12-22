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
        switch state {
        case .queued, .running, .retrying, .paused, .resumable:
            return true
        case .completedVerified, .completedUnverified, .failed, .cancelled:
            return false
        }
    }
}
