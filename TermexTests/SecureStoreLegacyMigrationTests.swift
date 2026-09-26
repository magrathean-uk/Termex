import Foundation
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

    private func legacyFileURL(for id: String) throws -> URL {
        let baseURL = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        )
        return baseURL
            .appendingPathComponent("SecureStore", isDirectory: true)
            .appendingPathComponent(id)
    }
}
