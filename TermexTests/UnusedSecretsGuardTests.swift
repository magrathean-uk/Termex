import Foundation
import SwiftData
import XCTest
@testable import Termex

/// Secrets of an earlier version have no record until its data is brought back. They may be the
/// only copy of a private key.
@MainActor
final class UnusedSecretsGuardTests: XCTestCase {
    func testNothingIsOfferedForDeletionWhileEarlierRecordsWait() throws {
        let suiteName = "UnusedSecretsGuardTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(suiteName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let context = try ArchiveImportFixture.makeContext()
        let policy = DanglingReferencePolicy(
            syncEnabled: false, ledger: DanglingReferenceLedger(defaults: defaults), importState: .unknown
        )
        let items = [LocalSecureStore.StoredItem(id: UUID().uuidString)]
        let store = ArchiveImportMemoryStore()
        let earlier = EarlierStoreTakeover(directory: directory)
        XCTAssertFalse(earlier.hasPendingDefaultStore)

        try Data().write(to: directory.appendingPathComponent("default.store"))
        XCTAssertTrue(earlier.hasPendingDefaultStore)
        XCTAssertNil(try UnusedSecrets.find(
            in: context, policy: policy, earlierRecordsPending: earlier.hasPendingDefaultStore, storedItems: { items }
        ))
        XCTAssertThrowsError(try UnusedSecrets.delete(
            Set(items.map(\.id)), in: context, secureStore: store.adapter, policy: policy,
            earlierRecordsPending: earlier.hasPendingDefaultStore, storedItems: { items }
        ))
        XCTAssertTrue(store.deletedIDs.isEmpty)

        earlier.leaveOut()
        XCTAssertFalse(earlier.hasPendingDefaultStore)
        XCTAssertEqual(try UnusedSecrets.find(
            in: context, policy: policy, earlierRecordsPending: earlier.hasPendingDefaultStore, storedItems: { items }
        )?.count, 1)
    }
}
