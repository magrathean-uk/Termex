import Foundation
import Security
import XCTest
@testable import Termex

final class SecureStoreLegacyMigrationTests: XCTestCase {
    func testReadMigratesLegacySecretIntoKeychainBeforeRemovingFile() throws {
        let id = UUID().uuidString
        let payload = Data("legacy-secret".utf8)
        let legacyURL = try legacyFileURL(for: id)

        defer {
            LocalSecureStore.delete(id: id)
            try? FileManager.default.removeItem(at: legacyURL)
        }

        try FileManager.default.createDirectory(
            at: legacyURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try payload.write(to: legacyURL, options: .atomic)

        XCTAssertEqual(LocalSecureStore.read(id: id), payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
        XCTAssertEqual(LocalSecureStore.read(id: id), payload)
    }

    func testSavingOverASecretRemovesItsOldFile() throws {
        let id = UUID().uuidString
        let legacyURL = try legacyFileURL(for: id)
        defer { LocalSecureStore.delete(id: id) }
        try FileManager.default.createDirectory(
            at: legacyURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("old".utf8).write(to: legacyURL, options: .atomic)

        try LocalSecureStore.save(id: id, data: Data("new".utf8))

        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
        XCTAssertEqual(LocalSecureStore.read(id: id), Data("new".utf8))
    }

    func testMigrationMovesOnlyMissingSecretsAndKeepsWhatItCannotMove() throws {
        struct SaveFailure: Error {}
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        for id in ["missing", "present", "locked", "failing"] {
            try Data(id.utf8).write(to: directory.appendingPathComponent(id))
        }
        func migrate(canSave: Bool) -> [String: Data] {
            var saved: [String: Data] = [:]
            LocalSecureStore.migrateLegacyFiles(
                in: directory,
                presence: { id in
                    switch id {
                    case "present": .present
                    case "locked" where !canSave: .unavailable(errSecInteractionNotAllowed)
                    default: .missing
                    }
                },
                save: { id, data in
                    if id == "failing", !canSave { throw SaveFailure() }
                    saved[id] = data
                }
            )
            return saved
        }

        XCTAssertEqual(migrate(canSave: false), ["missing": Data("missing".utf8)])
        XCTAssertEqual(Set(try fileManager.contentsOfDirectory(atPath: directory.path)), ["locked", "failing"])

        XCTAssertEqual(Set(migrate(canSave: true).keys), ["locked", "failing"])
        XCTAssertFalse(fileManager.fileExists(atPath: directory.path))
    }

    private func legacyFileURL(for id: String) throws -> URL {
        let baseURL = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        )
        return baseURL
            .appendingPathComponent("SecureStore", isDirectory: true)
            .appendingPathComponent(id)
    }
}
