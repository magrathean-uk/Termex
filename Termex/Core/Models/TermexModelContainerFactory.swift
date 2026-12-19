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
        let container = try makeContainer(syncMode: launchSyncMode)
        sharedCache = container
        return container
    }

    /// The sync mode this process opened the shared store with; a settings toggle
    /// only takes effect on relaunch. Read by the startup repair (#40).
    static let launchSyncMode = SyncMode.current

    static func makeContainer(syncMode: SyncMode) throws -> ModelContainer {
        let configuration = ModelConfiguration(
            "SyncedData",
            schema: TermexModelSchemas.synced,
            cloudKitDatabase: syncMode.cloudKitDatabase
        )
        let localConfiguration = ModelConfiguration(
            "LocalData",
            schema: TermexModelSchemas.local,
            cloudKitDatabase: .none
        )
        return try ModelContainer(
            for: TermexModelSchemas.all,
            migrationPlan: TermexMigrationPlan.self,
            configurations: [configuration, localConfiguration]
        )
    }

    private static let sharedLock = NSLock()
    nonisolated(unsafe) private static var sharedCache: ModelContainer?
    nonisolated(unsafe) private static var monitorStarted = false
}
