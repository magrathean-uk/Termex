import SwiftData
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
        XCTAssertEqual(TransferClassification.inProgress(records + records).count, 3)
        XCTAssertEqual(TransferClassification.needsAttention(records).count, 2)
        XCTAssertTrue(TransferClassification.recent(records).isEmpty)
    }

    func testSheetSectionsKeepOrderTiesAndTheFirstOfADuplicate() {
        let id = UUID()
        func dated(_ state: TransferRecord.State, _ created: Double, finished: Double? = nil, id: UUID = UUID()) -> TransferRecord {
            let result = record(state, id: id)
            result.createdAt = Date(timeIntervalSince1970: created)
            result.finishedAt = finished.map(Date.init(timeIntervalSince1970:))
            return result
        }
        let records = [
            dated(.running, 2), dated(.queued, 1, id: id), dated(.retrying, 1), dated(.failed, 9, id: id),
            dated(.paused, 1), dated(.failed, 1, finished: 5), dated(.cancelled, 3), dated(.completedVerified, 1, finished: 4),
        ]
        let detached = [dated(.queued, 1), dated(.failed, 2)]
        func ids(_ indices: [Int], of records: [TransferRecord]) -> [UUID] { indices.map { records[$0].id } }

        let sections = TransferSheetSections(records: records, detached: detached)
        XCTAssertEqual(sections.inProgress.map(\.id), ids([1, 2, 0], of: records))
        XCTAssertEqual(sections.attention.map(\.id), ids([5, 4], of: records))
        XCTAssertEqual(sections.recent.map(\.id), ids([7, 6], of: records))
        XCTAssertEqual(sections.detached.map(\.id), ids([1, 0], of: detached))
        XCTAssertTrue(sections.canCancelAny)
        XCTAssertFalse(sections.isEmpty)

        XCTAssertFalse(TransferSheetSections(records: [records[6]], detached: []).canCancelAny)
        XCTAssertFalse(TransferSheetSections(records: [], detached: detached).isEmpty)
        XCTAssertTrue(TransferSheetSections(records: [], detached: []).isEmpty)
    }

    func testDuplicateIDsAreShownOnce() {
        let id = UUID()
        let records = [record(.retrying, id: id), record(.retrying, id: id)]
        XCTAssertEqual(TransferClassification.inProgress(records).count, 1)
    }

    func testDetachedRemovalPublishesOnlyAfterSavingAndKeepsOtherWindowEdits() throws {
        struct SaveFailure: Error {}
        let name = "DetachedRemoval.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let container = try ModelContainer(
            for: TransferRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let editing = container.mainContext
        editing.autosaveEnabled = false
        let detached = record(.failed)
        let other = record(.completedVerified)
        editing.insert(detached)
        editing.insert(other)
        try editing.save()
        other.remotePath = "/local unsaved edit"

        let registry = TransferEngineRegistry()
        func savedRecords() throws -> [TransferRecord] {
            try ModelContext(container).fetch(FetchDescriptor<TransferRecord>())
        }
        func countFromAnotherWindow() throws -> Int {
            registry.transfersWithoutEngine(in: try savedRecords(), defaults: defaults).count
        }
        XCTAssertEqual(try countFromAnotherWindow(), 1)
        let revision = registry.detachedRemovalRevision

        XCTAssertThrowsError(try registry.removeDetachedTransfer(id: detached.id, in: container, defaults: defaults) { _ in
            throw SaveFailure()
        }) { XCTAssertTrue($0 is SaveFailure) }
        XCTAssertEqual(registry.detachedRemovalRevision, revision)
        XCTAssertEqual(try countFromAnotherWindow(), 1)
        XCTAssertEqual(try editing.fetch(FetchDescriptor<TransferRecord>()).count, 2)
        XCTAssertEqual(other.remotePath, "/local unsaved edit")
        XCTAssertEqual(try savedRecords().first { $0.id == other.id }?.remotePath, "~/a")

        XCTAssertTrue(try registry.removeDetachedTransfer(id: detached.id, in: container, defaults: defaults))
        XCTAssertEqual(registry.detachedRemovalRevision, revision + 1)
        XCTAssertEqual(try countFromAnotherWindow(), 0)
        XCTAssertEqual(try savedRecords().map(\.id), [other.id])
        XCTAssertEqual(other.remotePath, "/local unsaved edit")
        XCTAssertEqual(try savedRecords().first?.remotePath, "~/a")
    }
}
