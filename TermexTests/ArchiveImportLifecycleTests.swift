import Foundation
import SwiftData
import XCTest
@testable import Termex

@MainActor
final class ArchiveImportLifecycleTests: XCTestCase {
    func testImportRestoresCallersAutosaveSetting() throws {
        let sourceContainer = try makeContainer()
        let sourceContext = ModelContext(sourceContainer)
        sourceContext.insert(
            ServerProfile(name: "Imported", hostname: "archive.example", username: "deploy")
        )
        try sourceContext.save()

        let archiveURL = try TermexArchiveTransfer.exportArchive(
            from: sourceContext,
            password: "archive-password"
        )
        defer { try? FileManager.default.removeItem(at: archiveURL) }

        let targetContext = ModelContext(try makeContainer())
        targetContext.autosaveEnabled = true

        _ = try TermexArchiveTransfer.importArchive(
            from: archiveURL,
            password: "archive-password",
            into: targetContext
        )

        XCTAssertTrue(targetContext.autosaveEnabled)
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema(TermexModelSchemas.syncedModelTypes + TermexModelSchemas.localModelTypes)
        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: true,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [configuration])
    }
}
