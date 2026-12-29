import ConfigKit
import Foundation
import XCTest
@testable import Termex

/// Two tests that run at the same time must not see or change each other's SSH config, nor that of the
/// app that runs them.
@MainActor
final class ConfigStorageTests: XCTestCase {
    func testConfigsInTwoPlacesStayApartInEitherOrder() throws {
        let fixtures = [try makeSSHConfigFixture(), try makeSSHConfigFixture()]
        let hostNames = ["first.example", "second.example"]

        for order in [[0, 1], [1, 0]] {
            for index in order {
                try fixtures[index].importConfig("Host prod\n  HostName \(hostNames[index])\n")
            }
            for index in order {
                try assertConfig(of: fixtures[index], leadsTo: hostNames[index])
            }

            let (cleared, kept) = (order[0], order[1])
            ConfigStore.clearBookmark(storage: fixtures[cleared].storage)
            XCTAssertNil(ConfigStore.locationDescription(storage: fixtures[cleared].storage))
            XCTAssertThrowsError(try ConfigStore.resolveHosts(storage: fixtures[cleared].storage))
            try assertConfig(of: fixtures[kept], leadsTo: hostNames[kept])
        }
    }

    func testNoStepChangesTheConfigOfTheApp() throws {
        // Without it, a fresh install has nothing that a wrong step could remove.
        try plantSentinel()
        let before = AppConfig()
        XCTAssertTrue(before.files.contains(Self.sentinel))
        XCTAssertNotNil(before.description)
        let context = try ArchiveImportFixture.makeContext()
        let sshConfig = try makeSSHConfigFixture()

        // Each step is checked by itself: a later one could undo what an earlier one did.
        let steps: [(String, () throws -> Void)] = [
            ("import", { try sshConfig.importConfig("Host prod\n  HostName prod.internal\n") }),
            ("import with the saved servers", {
                let source = try sshConfig.writeSource("Host prod\n  HostName prod.internal\n")
                _ = try ConfigStore.importConfig(from: source, in: context, storage: sshConfig.storage)
            }),
            ("rejected import", { XCTAssertThrowsError(try sshConfig.importConfig("# No host\n")) }),
            ("read", {
                XCTAssertEqual(try ConfigStore.overview(storage: sshConfig.storage).hosts.map(\.hostName), ["prod.internal"])
            }),
            ("clear", { _ = try ConfigStore.clearConfig(in: context, storage: sshConfig.storage) })
        ]
        for (name, step) in steps {
            try step()
            XCTAssertEqual(AppConfig(), before, name)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: sshConfig.storage.directory.path))
    }

    func testTheAppKeepsItsConfigInApplicationSupport() throws {
        let applicationSupport = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        )
        XCTAssertEqual(ConfigStorage.standard.directory.path, applicationSupport.path + "/SSHConfig")
        XCTAssertTrue(ConfigStorage.standard.defaults === UserDefaults.standard)
    }

    private static let sentinel = "ConfigStorageTests.sentinel"

    /// Adds a file next to the app's config, and a description where the app has none. After the test only
    /// what was added is removed, so a config that the app already has stays as it is.
    private func plantSentinel() throws {
        let folder = ConfigStorage.standard.directory
        let key = "settings.sshConfigImportedDescription"
        let hadFolder = FileManager.default.fileExists(atPath: folder.path)
        let hadDescription = UserDefaults.standard.string(forKey: key) != nil
        addTeardownBlock {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(Self.sentinel))
            if !hadFolder, (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: folder)
            }
            if !hadDescription {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent(Self.sentinel))
        if !hadDescription {
            UserDefaults.standard.set(Self.sentinel, forKey: key)
        }
    }

    private func assertConfig(
        of fixture: SSHConfigFixture, leadsTo hostName: String, line: UInt = #line
    ) throws {
        let host = try ConfigStore.resolveHost("prod", storage: fixture.storage)
        XCTAssertEqual(host?.hostName, hostName, line: line)
        let source = try XCTUnwrap(ConfigStore.locationDescription(storage: fixture.storage), line: line)
        XCTAssertTrue(source.hasPrefix(fixture.folder.path), source, line: line)
    }

    /// What the app itself has imported, read without `ConfigStore`, which can store a copy as it reads.
    private struct AppConfig: Equatable {
        let files: [String]
        let contents: Data?
        let description: String?
        let bookmark: Data?

        init() {
            let folder = ConfigStorage.standard.directory
            files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
            contents = try? Data(contentsOf: folder.appendingPathComponent("config"))
            description = UserDefaults.standard.string(forKey: "settings.sshConfigImportedDescription")
            bookmark = UserDefaults.standard.data(forKey: "settings.sshConfigBookmark")
        }
    }
}
