import SwiftData
import XCTest
@testable import Termex

@MainActor
final class TransferRecordPersistenceTests: XCTestCase {
    func testRecordRoundTrip() throws {
        let container = try makeContainer()
        let context = container.mainContext

        let record = TransferRecord(
            serverID: "server-1",
            kind: .upload,
            localPath: "/local/a",
            remotePath: "/remote/a",
            bytesTotal: 10
        )
        context.insert(record)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<TransferRecord>())
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched.first?.serverID, "server-1")
        XCTAssertEqual(fetched.first?.state, .queued)
    }

    func testStaleRunningMigratesToFailed() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let record = TransferRecord(
            serverID: "server-1",
            kind: .download,
            localPath: "/local/a",
            remotePath: "/remote/a",
            bytesTotal: 10
        )
        record.state = .running
        context.insert(record)
        try context.save()

        let count = try migrateStaleRunningTransfers(in: context)

        let fetched = try context.fetch(FetchDescriptor<TransferRecord>())
        XCTAssertEqual(count, 1)
        XCTAssertEqual(fetched.first?.state, .failed)
        XCTAssertEqual(fetched.first?.failureReason, "appTerminated")
        XCTAssertNotNil(fetched.first?.finishedAt)
    }

    func testDeletingServerTransferRecordsRemovesMatchingHistoryOnly() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let deletedID = UUID()
        let keptID = UUID()
        context.insert(TransferRecord(serverID: deletedID.uuidString, kind: .upload, localPath: "/local/deleted", remotePath: "/remote/deleted", bytesTotal: 1))
        context.insert(TransferRecord(serverID: keptID.uuidString, kind: .download, localPath: "/local/kept", remotePath: "/remote/kept", bytesTotal: 1))
        try context.save()

        let count = try AppDataMaintenance.deleteTransferRecords(for: deletedID, in: context)

        let fetched = try context.fetch(FetchDescriptor<TransferRecord>())
        XCTAssertEqual(count, 1)
        XCTAssertEqual(fetched.map(\.serverID), [keptID.uuidString])
    }

    private func makeContainer() throws -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: TransferRecord.self, configurations: config)
    }
}
