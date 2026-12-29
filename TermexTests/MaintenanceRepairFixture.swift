import Foundation
import SwiftData
@testable import Termex

/// Runs the startup repair with folders and preferences that belong to the test. Left at its
/// defaults, the repair cleans the drafts and staged uploads of the app that hosts the tests,
/// and the live policy rewrites its list of dangling references.
@MainActor
enum MaintenanceRepairFixture {
    /// Without a policy, sync is off and the ledger is empty.
    static func run(
        in context: ModelContext,
        secureStore: SecureStoreAdapter = ArchiveImportMemoryStore().adapter,
        policy: DanglingReferencePolicy? = nil,
        liveTransferIDs: Set<UUID> = []
    ) throws -> AppDataMaintenanceResult {
        let name = "MaintenanceRepairFixture.\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        guard let defaults = UserDefaults(suiteName: name) else { throw CocoaError(.featureUnsupported) }
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        return try AppDataMaintenance.repairDanglingReferences(
            in: context,
            secureStore: secureStore,
            policy: policy ?? DanglingReferencePolicy(
                syncEnabled: false, ledger: DanglingReferenceLedger(defaults: defaults)
            ),
            protectedUploadPaths: { [] },
            liveTransferIDs: { liveTransferIDs },
            uploadStagingRoot: root.appendingPathComponent("UploadStaging", isDirectory: true),
            draftStore: RemoteEditorDraftStore(rootURL: root.appendingPathComponent("RemoteDrafts", isDirectory: true))
        )
    }
}
