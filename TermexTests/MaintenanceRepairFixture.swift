import Foundation
import os
import SwiftData
import XCTest
@testable import Termex

/// Runs the startup repair with folders and preferences that belong to the test. Left at its
/// defaults, the repair cleans the drafts and staged uploads of the app that hosts the tests,
/// and the live policy rewrites its list of dangling references.
@MainActor
enum MaintenanceRepairFixture {
    /// Without a policy, sync is off and the ledger is empty.
    static func run(
        in context: ModelContext,
        transfers: TransferEngineRegistry? = nil,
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
        let policy = policy ?? DanglingReferencePolicy(
            syncEnabled: false, ledger: DanglingReferenceLedger(defaults: defaults)
        )
        let staging = root.appendingPathComponent("UploadStaging", isDirectory: true)
        let drafts = RemoteEditorDraftStore(rootURL: root.appendingPathComponent("RemoteDrafts", isDirectory: true))
        if let transfers {
            return try StartupMaintenance.run(
                in: context, transfers: transfers, secureStore: secureStore, policy: policy,
                uploadStagingRoot: staging, draftStore: drafts
            )
        }
        return try AppDataMaintenance.repairDanglingReferences(
            in: context, secureStore: secureStore, policy: policy,
            protectedUploadPaths: { [] }, liveTransferIDs: { liveTransferIDs },
            uploadStagingRoot: staging, draftStore: drafts
        )
    }
}

extension XCTestCase {
    /// Keeps the lines that the code under test logs out of the log of the app that hosts the tests.
    func keepLogLinesOutOfTheApp() {
        let previous = Log.sink.withLock { $0 }
        Log.sink.withLock { $0 = { _, _, _, _, _ in } }
        addTeardownBlock { Log.sink.withLock { $0 = previous } }
    }

    /// Preferences of their own, removed after the test.
    func makeOwnedDefaults() throws -> UserDefaults {
        let name = "TermexTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return defaults
    }

    /// Gives the engines that `registry` makes their own folders, demo server and transfer notes.
    /// Call it before the first engine and before the teardown that stops them.
    @MainActor
    func isolate(_ registry: TransferEngineRegistry) throws {
        let folder = try makeOwnedFolder()
        let sandbox = DemoSandbox(rootURL: folder.appendingPathComponent("Demo", isDirectory: true))
        registry.downloadRoots = [folder.appendingPathComponent("Downloads", isDirectory: true)]
        registry.downloadStagingRoot = folder.appendingPathComponent("DownloadStaging", isDirectory: true)
        registry.uploadStagingRoot = folder.appendingPathComponent("UploadStaging", isDirectory: true)
        registry.demoBackend = { _ in DemoTransferBackend(sandbox: sandbox) }
        registry.defaults = try makeOwnedDefaults()
    }
}

/// An event store that reads and writes nothing outside itself.
@MainActor
func makeIdleEventStore() -> SessionEventStore {
    var defaults = DefaultsAdapter.live
    defaults.data = { _ in nil }
    defaults.setData = { _, _ in }
    defaults.remove = { _ in }
    return SessionEventStore(defaults: defaults)
}
