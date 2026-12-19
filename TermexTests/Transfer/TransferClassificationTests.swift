import XCTest
@testable import Termex

@MainActor
final class TransferClassificationTests: XCTestCase {
    private func record(_ state: TransferRecord.State, id: UUID = UUID()) -> TransferRecord {
        let record = TransferRecord(
            id: id, serverID: "s", kind: .download, localPath: "/tmp/a", remotePath: "~/a", bytesTotal: 10
        )
        record.state = state
        return record
    }

    func testEveryStateHasExpectedGroup() {
        let expected: [TransferRecord.State: TransferGroup] = [
            .queued: .inProgress, .running: .inProgress, .retrying: .inProgress,
            .failed: .needsAttention, .paused: .needsAttention,
            .resumable: .needsAttention, .completedUnverified: .needsAttention,
            .completedVerified: .recent, .cancelled: .recent,
        ]
        for (state, group) in expected {
            XCTAssertEqual(TransferGroup(state), group, "\(state)")
        }
    }

    func testRetryingCountsAsInProgressAndResumableNeedsAttention() {
        let records = [record(.running), record(.retrying), record(.queued), record(.resumable), record(.failed)]
        XCTAssertEqual(TransferClassification.inProgress(records).count, 3)
        XCTAssertEqual(TransferClassification.needsAttention(records).count, 2)
        XCTAssertTrue(TransferClassification.recent(records).isEmpty)
    }

    func testDuplicateIDsAreShownOnce() {
        let id = UUID()
        let records = [record(.retrying, id: id), record(.retrying, id: id)]
        XCTAssertEqual(TransferClassification.inProgress(records).count, 1)
    }
}
