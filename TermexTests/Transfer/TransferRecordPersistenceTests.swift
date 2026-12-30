import SwiftData
import XCTest
@testable import Termex

@MainActor
final class TransferRecordPersistenceTests: XCTestCase {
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

    private func makeContainer() throws -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: TransferRecord.self, configurations: config)
    }
}
