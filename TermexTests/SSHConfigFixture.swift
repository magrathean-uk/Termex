import Foundation
import XCTest
@testable import Termex

/// A place of its own for the SSH config that a test imports. Pass `storage` to every step that stores,
/// reads or clears the config: a step without it works on the config of the app that runs the tests.
struct SSHConfigFixture {
    /// For the files that the test imports.
    let folder: URL
    let storage: ConfigStorage

    func importConfig(_ text: String) throws {
        try ConfigStore.saveBookmark(for: writeSource(text), storage: storage)
    }

    func writeSource(_ text: String) throws -> URL {
        let url = folder.appendingPathComponent(UUID().uuidString)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

extension XCTestCase {
    /// Everything in it is removed after the test, also when the test or its setup stops early.
    func makeSSHConfigFixture() throws -> SSHConfigFixture {
        let name = "SSHConfigFixture.\(UUID().uuidString)"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return SSHConfigFixture(folder: folder, storage: ConfigStorage(
            directory: folder.appendingPathComponent("SSHConfig", isDirectory: true),
            defaults: try XCTUnwrap(UserDefaults(suiteName: name))
        ))
    }
}
