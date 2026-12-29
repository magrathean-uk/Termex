import Foundation
import SwiftData

/// Versioned baseline for the Termex stores. CloudKit only supports additive
/// (lightweight) migration, so future stages must keep synced models additive;
/// custom migration stages are only safe for local-store models.
enum TermexSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)

    static var models: [any PersistentModel.Type] {
        TermexModelSchemas.syncedModelTypes + TermexModelSchemas.localModelTypes
    }
}

enum TermexMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [TermexSchemaV1.self]
    }

    static var stages: [MigrationStage] {
        []
    }
}

enum TermexModelContainerFactory {
    /// One container per process. The app scene and App Intents entity queries
    /// must share this instance so intents read the same named SyncedData /
    /// LocalData stores the app writes — a default-configuration container
    /// would open an empty parallel default.store, and a rebuilt synced
    /// configuration would spin up a second CloudKit-syncing container.
    static func sharedContainer() throws -> ModelContainer {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        if let cached = sharedCache { return cached }
        // Only a success is cached, so Retry on the startup failure screen
        // genuinely reopens the store instead of replaying the first error.
        if !monitorStarted {
            // Observe before the store opens so the first CloudKit import is seen (#40).
            CloudKitImportMonitor.start()
            monitorStarted = true
        }
        let container = try openStores(syncMode: launchSyncMode)
        sharedCache = container
        return container
    }

    /// The sync mode this process opened the shared store with; a settings toggle
    /// only takes effect on relaunch. Read by the startup repair (#40).
    static let launchSyncMode = SyncMode.current

    /// Files that versions before 3.1.0 left next to the present stores.
    static var earlierStore: EarlierStoreTakeover {
        EarlierStoreTakeover(directory: storeDirectory)
    }

    /// Opens the stores and takes over what an earlier version saved elsewhere.
    static func openStores(syncMode: SyncMode, directory: URL? = nil) throws -> ModelContainer {
        let earlier = directory.map { EarlierStoreTakeover(directory: $0) } ?? earlierStore
        // Demo Mode opens the store without iCloud whatever the user chose. Records that iCloud
        // delivers later must not be copied by then, so they wait for the question in the app.
        let opensForDemo = directory == nil && AppModeManager.isDemoModeEnabled()
        // Always called, because it sets the trusted hosts of 3.0.0 aside. When that fails the stores stay closed
        // and unchanged, and the startup failure screen offers another try.
        let isFirstOpen = try earlier.prepareToOpen() && !opensForDemo
        let container = try makeContainer(syncMode: syncMode, directory: directory)
        earlier.takeOverAtLaunch(into: container, isFirstOpen: isFirstOpen, syncMode: syncMode)
        return container
    }

    /// Without a `directory` the stores are in their usual place.
    static func makeContainer(syncMode: SyncMode, directory: URL? = nil) throws -> ModelContainer {
        let configuration: ModelConfiguration
        let localConfiguration: ModelConfiguration
        if let directory {
            configuration = ModelConfiguration(
                "SyncedData",
                schema: TermexModelSchemas.synced,
                url: directory.appendingPathComponent("SyncedData.store"),
                cloudKitDatabase: syncMode.cloudKitDatabase
            )
            localConfiguration = ModelConfiguration(
                "LocalData",
                schema: TermexModelSchemas.local,
                url: directory.appendingPathComponent("LocalData.store"),
                cloudKitDatabase: .none
            )
        } else {
            configuration = ModelConfiguration(
                "SyncedData",
                schema: TermexModelSchemas.synced,
                cloudKitDatabase: syncMode.cloudKitDatabase
            )
            localConfiguration = ModelConfiguration(
                "LocalData",
                schema: TermexModelSchemas.local,
                cloudKitDatabase: .none
            )
        }
        return try ModelContainer(
            for: TermexModelSchemas.all,
            migrationPlan: TermexMigrationPlan.self,
            configurations: [configuration, localConfiguration]
        )
    }

    /// Where SwiftData puts a store that is configured by name.
    private static var storeDirectory: URL {
        ModelConfiguration("LocalData", schema: TermexModelSchemas.local, cloudKitDatabase: .none)
            .url.deletingLastPathComponent()
    }

    private static let sharedLock = NSLock()
    nonisolated(unsafe) private static var sharedCache: ModelContainer?
    nonisolated(unsafe) private static var monitorStarted = false
}
