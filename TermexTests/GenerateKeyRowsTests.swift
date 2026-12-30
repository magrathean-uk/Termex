import Foundation
import SwiftData
import XCTest
@testable import Termex

@MainActor
final class GenerateKeyRowsTests: XCTestCase {
    private func makeKey(_ name: String) -> KeyRecord {
        KeyRecord(name: name, keyType: "ssh-ed25519", keychainID: "generate-key-rows-\(UUID().uuidString)")
    }

    private let secureStore = SecureStoreAdapter(
        // What was saved is read back once.
        read: { _ in Data() },
        presenceStatus: { _ in .present },
        save: { _, _ in },
        delete: { _ in }
    )

    func testTheSavedKeyIsHandedOverOnceAmongOthers() throws {
        let context = try ArchiveImportFixture.makeContext()
        let other = makeKey("Another window")
        let generated = makeKey("Generated")
        context.insert(other)
        try KeyImportService.insert(generated, privateKey: Data(), secureStore: secureStore, modelContext: context)

        var handover = GeneratedKeyHandover()
        handover.keep(generated)
        XCTAssertEqual(handover.take()?.keychainID, generated.keychainID)
        XCTAssertNil(handover.take())
    }

    func testADeletedKeyIsNotSelected() throws {
        let context = try ArchiveImportFixture.makeContext()
        var handover = GeneratedKeyHandover()
        let deleted = makeKey("Deleted")
        try KeyImportService.insert(deleted, privateKey: Data(), secureStore: secureStore, modelContext: context)
        handover.keep(deleted)
        context.delete(deleted)
        try context.save()
        XCTAssertNil(handover.take())
    }
}
