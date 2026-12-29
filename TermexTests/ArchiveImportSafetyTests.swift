import ConfigKit
import Foundation
import SwiftData
import XCTest
@testable import Termex

/// Review rounds 2 to 5 of the archive import plan: a password never follows a server
/// to a new destination or route, trusted host keys match whatever the hostname spelling,
/// keys sharing an id never overwrite each other and duplicate ids do not trap at launch.
@MainActor
final class ArchiveImportSafetyTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        KnownHostsPromptCoordinator.shared.resetForTesting()
    }

    // MARK: A changed login target never keeps the old password

    func testRenameWithUnrelatedSSHConfigKeepsPasswordOnTheSavedRoute() throws {
        let serverID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(
            id: serverID, name: "Local", hostname: "host.example", username: "deploy",
            passwordKeychainID: "local-password"
        ))
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("local-password", "hunter2")
        let configURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try "Host other\n  HostName other.example\nHost *\n  Port 22\n".write(
            to: configURL, atomically: true, encoding: .utf8
        )
        defer { try? FileManager.default.removeItem(at: configURL) }
        let resolver = try SSHConfigLoader().load(from: configURL)
        var options = TermexArchiveImportOptions()
        options.configLookup = { resolver.resolve(host: $0) }
        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: serverID, name: "Renamed")]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter,
            options: options
        )
        let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
        XCTAssertEqual(server.passwordKeychainID, "local-password")
        XCTAssertEqual(store.value("local-password"), "hunter2")
        XCTAssertEqual(summary.unboundServerPasswords, 0)
    }

    func testImportChangingLoginTargetWithoutPasswordUnbindsDevicePassword() throws {
        let jumpA = UUID()
        let variants: [(label: String, localJump: UUID?, server: (UUID) -> [String: Any])] = [
            ("hostname", nil, { ArchiveImportFixture.server(id: $0, name: "Local", hostname: "other.example") }),
            ("port", nil, { ArchiveImportFixture.server(id: $0, name: "Local", port: 2222) }),
            ("username", nil, { ArchiveImportFixture.server(id: $0, name: "Local", username: "root") }),
            ("jump host added", nil, { ArchiveImportFixture.server(id: $0, name: "Local", jumpHostID: jumpA) }),
            ("jump host removed", jumpA, { ArchiveImportFixture.server(id: $0, name: "Local") }),
            ("jump host changed", jumpA, { ArchiveImportFixture.server(id: $0, name: "Local", jumpHostID: UUID()) })
        ]
        for variant in variants {
            let serverID = UUID()
            let context = try ArchiveImportFixture.makeContext()
            context.insert(ServerProfile(
                id: serverID, name: "Local", hostname: "host.example", username: "deploy",
                passwordKeychainID: "local-password", jumpHostID: variant.localJump
            ))
            try context.save()
            let store = ArchiveImportMemoryStore()
            store.seed("local-password", "hunter2")

            let url = try ArchiveImportFixture.writeArchive(servers: [variant.server(serverID)])
            defer { try? FileManager.default.removeItem(at: url) }
            let summary = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter,
                options: Self.noSSHConfig
            )

            let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
            XCTAssertNil(server.passwordKeychainID, variant.label)
            XCTAssertNil(loadPassword(from: ServerSnapshot(server: server), secureStore: store.adapter), variant.label)
            XCTAssertEqual(store.value("local-password"), "hunter2", "unbinding never deletes (\(variant.label))")
            XCTAssertEqual(store.deletedIDs, [], variant.label)
            XCTAssertTrue(summary.summaryText.contains("Cleared the saved password binding for 1 server"), summary.summaryText)
            XCTAssertEqual(summary.plan.entries.first?.secrets, [.init(kind: .password, action: .unbind)], variant.label)
            XCTAssertEqual(summary.unboundServerPasswords, 1, variant.label)
        }
    }

    func testRenameWithoutSSHConfigKeepsPasswordBound() throws {
        let serverID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(
            id: serverID, name: "Local", hostname: "host.example", username: "deploy",
            passwordKeychainID: "local-password"
        ))
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("local-password", "hunter2")

        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: serverID, name: "Renamed elsewhere")]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter,
            options: Self.noSSHConfig
        )

        let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
        XCTAssertEqual(server.name, "Renamed elsewhere")
        XCTAssertEqual(server.passwordKeychainID, "local-password")
        XCTAssertEqual(store.value("local-password"), "hunter2")
        XCTAssertEqual(store.deletedIDs, [])
        XCTAssertEqual(summary.plan.entries.first?.secrets, [.init(kind: .password, action: .keepExisting)])
        XCTAssertEqual(summary.unboundServerPasswords, 0)
    }

    func testRenameToAnotherSSHConfigAliasUnbindsPassword() throws {
        let serverID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(
            id: serverID, name: "Local", hostname: "host.example", username: "deploy",
            passwordKeychainID: "local-password"
        ))
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("local-password", "hunter2")
        // ConfigKit resolves every name once an ssh_config is set up; "Elsewhere" has a HostName.
        var options = TermexArchiveImportOptions()
        options.configLookup = { host in
            ResolvedHostConfig(hostAlias: host, hostName: host == "Elsewhere" ? "other.example" : host)
        }

        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: serverID, name: "Elsewhere")]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter,
            options: options
        )

        let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
        XCTAssertNil(server.passwordKeychainID)
        XCTAssertEqual(store.deletedIDs, [], "unbinding never deletes")
        XCTAssertEqual(store.value("local-password"), "hunter2")
        XCTAssertEqual(summary.plan.entries.first?.secrets, [.init(kind: .password, action: .unbind)])
    }

    func testFailedModelSaveLeavesThePasswordBound() throws {
        let serverID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(
            id: serverID, name: "Local", hostname: "host.example", username: "deploy",
            passwordKeychainID: "local-password"
        ))
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("local-password", "hunter2")
        struct SaveFailure: Error {}
        var staged: [(hostname: String, passwordKeychainID: String?)] = []
        var options = Self.noSSHConfig
        options.saveModel = { context in
            staged = try context.fetch(FetchDescriptor<ServerProfile>()).map { ($0.hostname, $0.passwordKeychainID) }
            throw SaveFailure()
        }

        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: serverID, name: "Local", hostname: "other.example")]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter,
            options: options
        )) { XCTAssertTrue($0 is SaveFailure, "\($0)") }

        // The import got as far as the save, with the new address and without the password.
        XCTAssertEqual(staged.map(\.hostname), ["other.example"])
        XCTAssertEqual(staged.map(\.passwordKeychainID), [nil])
        XCTAssertEqual(store.value("local-password"), "hunter2")
        XCTAssertEqual(store.deletedIDs, [])
        XCTAssertFalse(context.hasChanges)
        for context in [context, ModelContext(context.container)] {
            let servers = try context.fetch(FetchDescriptor<ServerProfile>())
            XCTAssertEqual(servers.map(\.id), [serverID])
            XCTAssertEqual(servers.map(\.passwordKeychainID), ["local-password"])
            XCTAssertEqual(servers.map(\.hostname), ["host.example"])
        }
    }

    func testUnbindingOneServerLeavesASiblingSharingThePasswordBound() throws {
        let serverID = UUID()
        let siblingID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(
            id: serverID, name: "Local", hostname: "host.example", username: "deploy",
            passwordKeychainID: "shared-password"
        ))
        context.insert(ServerProfile(
            id: siblingID, name: "Sibling", hostname: "sibling.example", username: "deploy",
            passwordKeychainID: "shared-password"
        ))
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("shared-password", "hunter2")

        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: serverID, name: "Local", hostname: "other.example")]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter,
            options: Self.noSSHConfig
        )

        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        XCTAssertEqual(servers.count, 2)
        let changed = try XCTUnwrap(servers.first { $0.id == serverID })
        let sibling = try XCTUnwrap(servers.first { $0.id == siblingID })
        XCTAssertEqual(changed.hostname, "other.example")
        XCTAssertNil(changed.passwordKeychainID)
        XCTAssertEqual(sibling.hostname, "sibling.example")
        XCTAssertEqual(sibling.passwordKeychainID, "shared-password")
        XCTAssertEqual(store.value("shared-password"), "hunter2")
        XCTAssertEqual(store.deletedIDs, [])
    }

    // MARK: Trusted host keys match case-insensitively on connect

    /// A device profile spelled `host.example`, an imported profile spelled `Host.Example`.
    private func importCaseVariantProfile(archiveFingerprint: String) async throws -> ModelContainer {
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(name: "Device", hostname: "host.example", username: "deploy"))
        context.insert(KnownHostRecord(
            hostname: "host.example", port: 22, keyFingerprint: "SHA256:trusted", keyType: "ssh-ed25519"
        ))
        try context.save()

        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: UUID(), name: "Imported", hostname: "Host.Example")],
            knownHosts: [ArchiveImportFixture.knownHost(id: UUID(), hostname: "Host.Example", fingerprint: archiveFingerprint)]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context,
            secureStore: ArchiveImportMemoryStore().adapter
        )
        XCTAssertEqual(summary.plan.conflicts.count, archiveFingerprint == "SHA256:trusted" ? 0 : 1)
        let hosts = try context.fetch(FetchDescriptor<KnownHostRecord>())
        XCTAssertEqual(hosts.map(\.keyFingerprint), ["SHA256:trusted"], "one pin, the device's key")
        return context.container
    }

    func testBothSpellingsFindTheSamePinAfterImportOfMatchingKey() async throws {
        let container = try await importCaseVariantProfile(archiveFingerprint: "SHA256:trusted")
        for hostname in ["host.example", "Host.Example"] {
            let trusted = await trustOutcome(hostname, fingerprint: "SHA256:trusted", container: container)
            XCTAssertEqual(trusted, .trusted, hostname)
            let changed = await trustOutcome(hostname, fingerprint: "SHA256:changed", container: container)
            XCTAssertEqual(changed, .mismatch, "a different key is a mismatch, not first use (\(hostname))")
        }
    }

    func testConflictingArchiveKeyLeavesBothSpellingsPinnedToTheDeviceKey() async throws {
        let container = try await importCaseVariantProfile(archiveFingerprint: "SHA256:archive")
        for hostname in ["host.example", "Host.Example"] {
            let trusted = await trustOutcome(hostname, fingerprint: "SHA256:trusted", container: container)
            XCTAssertEqual(trusted, .trusted, hostname)
            let archived = await trustOutcome(hostname, fingerprint: "SHA256:archive", container: container)
            XCTAssertEqual(archived, .mismatch, hostname)
        }
    }

    // MARK: Duplicate server ids plus a jump host do not trap at launch

    func testImportedJumpHostOnDuplicateServerIDsDoesNotTrapStartupRepair() throws {
        let serverID = UUID()
        let jumpID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(id: serverID, name: "Copy A", hostname: "a.example", username: "deploy"))
        context.insert(ServerProfile(id: serverID, name: "Copy B", hostname: "a.example", username: "deploy"))
        context.insert(ServerProfile(id: jumpID, name: "Jump", hostname: "jump.example", username: "deploy"))
        try context.save()

        let url = try ArchiveImportFixture.writeArchive(servers: [
            ArchiveImportFixture.server(id: serverID, name: "Copy A", hostname: "a.example", jumpHostID: jumpID)
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context,
            secureStore: ArchiveImportMemoryStore().adapter
        )

        _ = try AppDataMaintenance.repairDanglingReferences(
            in: context, secureStore: ArchiveImportMemoryStore().adapter
        )
        let copies = try context.fetch(FetchDescriptor<ServerProfile>()).filter { $0.id == serverID }
        XCTAssertEqual(copies.map(\.jumpHostID), [jumpID, jumpID])
    }

    func testCycleCheckFollowsEveryCopyOfADuplicatedServerID() {
        let serverID = UUID()
        let jumpID = UUID()
        let servers = [
            ServerProfile(id: serverID, name: "S", hostname: "s.example", username: "u"),
            ServerProfile(id: jumpID, name: "J copy 1", hostname: "j.example", username: "u"),
            ServerProfile(id: jumpID, name: "J copy 2", hostname: "j.example", username: "u", jumpHostID: serverID)
        ]
        XCTAssertTrue(ServerGraphValidator.createsCycle(serverID: serverID, selectedJumpHostID: jumpID, in: servers))
        XCTAssertFalse(ServerGraphValidator.createsCycle(serverID: UUID(), selectedJumpHostID: serverID, in: servers))
    }

    func testArchivedPasswordForANewDestinationGetsANewIdentifier() throws {
        for (hostname, isSameTarget) in [("host.example", true), ("moved.example", false)] {
            let serverID = UUID()
            let context = try ArchiveImportFixture.makeContext()
            context.insert(ServerProfile(
                id: serverID, name: "Local", hostname: "host.example", username: "deploy",
                passwordKeychainID: "local-password"
            ))
            try context.save()
            let store = ArchiveImportMemoryStore()
            store.seed("local-password", "old")
            let url = try ArchiveImportFixture.writeArchive(servers: [ArchiveImportFixture.server(
                id: serverID, name: "Local", hostname: hostname, passwordData: Data("new".utf8)
            )])
            defer { try? FileManager.default.removeItem(at: url) }
            _ = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
            )

            let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
            let passwordID = try XCTUnwrap(server.passwordKeychainID)
            XCTAssertEqual(store.value(passwordID), "new", hostname)
            // Another synced device still has the old server's password under the old identifier.
            XCTAssertEqual(passwordID == "local-password", isSameTarget, hostname)
            XCTAssertEqual(store.value("local-password"), isSameTarget ? "new" : "old", hostname)
        }
    }

    // MARK: The duplicate copy that carries the secret wins

    func testDuplicateArchiveKeyPrefersTheCopyWithTheSecret() throws {
        let keyID = UUID()
        let serverID = UUID()
        let context = try ArchiveImportFixture.makeContext()

        let url = try ArchiveImportFixture.writeArchive(
            servers: [
                ArchiveImportFixture.server(id: serverID, name: "No password", preferredKeyRecordIDs: [keyID]),
                ArchiveImportFixture.server(
                    id: serverID, name: "With password", passwordData: Data("pw".utf8), preferredKeyRecordIDs: [keyID]
                )
            ],
            keys: [
                ArchiveImportFixture.key(id: keyID, name: "No secret"),
                ArchiveImportFixture.key(id: keyID, name: "With secret", privateKeyData: Data("PRIVATE".utf8))
            ]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ArchiveImportMemoryStore()
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        let key = try XCTUnwrap(try context.fetch(FetchDescriptor<KeyRecord>()).first)
        XCTAssertEqual(key.name, "With secret")
        XCTAssertEqual(store.value(key.keychainID), "PRIVATE")
        let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
        XCTAssertEqual(server.name, "With password")
        XCTAssertEqual(server.preferredKeyIDs, [key.keychainID])
        XCTAssertEqual(store.value(try XCTUnwrap(server.passwordKeychainID)), "pw")
        XCTAssertEqual(summary.plan.duplicates, [
            .init(kind: .key, id: keyID, source: .incoming, count: 2),
            .init(kind: .server, id: serverID, source: .incoming, count: 2)
        ])
    }

    func testExportOfSameKeyCopiesRestoresTheCopyWithTheSecret() throws {
        let keyID = UUID()
        let source = try ArchiveImportFixture.makeContext()
        source.insert(KeyRecord(id: keyID, name: "Copy A", keyType: "ssh-ed25519", keychainID: "key-a"))
        source.insert(KeyRecord(id: keyID, name: "Copy B", keyType: "ssh-ed25519", keychainID: "key-b"))
        try source.save()
        let sourceStore = ArchiveImportMemoryStore()
        sourceStore.seed("key-b", "PRIVATE")

        let url = try TermexArchiveTransfer.exportArchive(
            from: source, password: "archive-password", secureStore: sourceStore.adapter
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let target = try ArchiveImportFixture.makeContext()
        let targetStore = ArchiveImportMemoryStore()
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: "archive-password", into: target, secureStore: targetStore.adapter
        )

        XCTAssertEqual(summary.plan.duplicates, [.init(kind: .key, id: keyID, source: .incoming, count: 2)])
        let keys = try target.fetch(FetchDescriptor<KeyRecord>())
        XCTAssertEqual(keys.map(\.name), ["Copy B"])
        XCTAssertEqual(targetStore.value(try XCTUnwrap(keys.first?.keychainID)), "PRIVATE")
    }

    // MARK: Keys sharing one id with different material: one is kept, the others are skipped

    func testDeviceOnlyPrivateKeySurvivesRestoreOfItsIDTwin() throws {
        let keyID = UUID()
        let serverID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        let copyA = KeyRecord(id: keyID, name: "A", keyType: "ssh-ed25519", keychainID: "key-a")
        copyA.fingerprint = "SHA256:a"
        let copyB = KeyRecord(id: keyID, name: "B", keyType: "ssh-ed25519", keychainID: "key-b")
        copyB.fingerprint = "SHA256:b"
        context.insert(copyA)
        context.insert(copyB)
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("key-a", "PRIVATE A")
        store.seed("key-b", "PRIVATE B")

        // Exported by a device that holds A's private key but only B's metadata.
        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: serverID, name: "Uses key", preferredKeyRecordIDs: [keyID])],
            keys: [
                ArchiveImportFixture.key(id: keyID, name: "A", fingerprint: "SHA256:a", privateKeyData: Data("PRIVATE A".utf8)),
                ArchiveImportFixture.key(id: keyID, name: "B", fingerprint: "SHA256:b")
            ]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        XCTAssertEqual(store.value("key-b"), "PRIVATE B", "B's device-only private key is never overwritten")
        XCTAssertEqual(store.value("key-a"), "PRIVATE A")
        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        XCTAssertEqual(keys.count, 2, "no key record is added")
        XCTAssertEqual(keys.first { $0.keychainID == "key-b" }?.fingerprint, "SHA256:b")
        XCTAssertEqual(keys.first { $0.keychainID == "key-a" }?.fingerprint, "SHA256:a")
        let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
        XCTAssertEqual(server.preferredKeyIDs, ["key-a"], "the server points at the kept copy")
        XCTAssertTrue(
            summary.summaryText.contains("Skipped 1 key that shares its id with another key copy: B (SHA256:b)"),
            summary.summaryText
        )
        XCTAssertEqual(summary.plan.duplicates.filter { $0.source == .differentKey }, [
            .init(kind: .key, id: keyID, source: .differentKey, count: 2, skipped: [.init(label: "B", fingerprint: "SHA256:b")])
        ])
        XCTAssertEqual(summary.plan.entries.filter { $0.kind == .key }.map(\.action), [.update])
    }

    func testIncomingCopiesThatDoNotMatchTheDeviceKeyCannotShareItsSlot() throws {
        let keyID = UUID()
        let serverID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        let local = KeyRecord(id: keyID, name: "Device key", keyType: "ssh-ed25519", keychainID: "local-key")
        local.fingerprint = "SHA256:device"
        context.insert(local)
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("local-key", "DEVICE")

        // Two different keys under the device key's id, neither of them the device's key.
        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: serverID, name: "Uses key", preferredKeyRecordIDs: [keyID])],
            keys: [
                ArchiveImportFixture.key(id: keyID, name: "Other 1", fingerprint: "SHA256:one", privateKeyData: Data("ONE".utf8)),
                ArchiveImportFixture.key(id: keyID, name: "Other 2", fingerprint: "SHA256:two", privateKeyData: Data("TWO".utf8))
            ]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        XCTAssertEqual(store.value("local-key"), "DEVICE")
        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        XCTAssertEqual(keys.map(\.fingerprint), ["SHA256:device"])
        XCTAssertEqual(keys.map(\.name), ["Device key"])
        let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
        XCTAssertEqual(server.preferredKeyIDs, ["local-key"])
        XCTAssertTrue(
            summary.summaryText.contains("Skipped 2 keys that share their id with another key copy: Other 1 (SHA256:one), Other 2 (SHA256:two)"),
            summary.summaryText
        )
        XCTAssertTrue(summary.plan.entries.filter { $0.kind == .key }.isEmpty, "no copy is written")
    }

    func testEmptyStoreRestoresThePreferredCopyAndReportsTheOther() throws {
        let keyID = UUID()
        let serverID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: serverID, name: "Uses key", preferredKeyRecordIDs: [keyID])],
            keys: [
                ArchiveImportFixture.key(id: keyID, name: "Public only", fingerprint: "SHA256:a"),
                ArchiveImportFixture.key(id: keyID, name: "Other key", fingerprint: "SHA256:b", privateKeyData: Data("B".utf8))
            ]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ArchiveImportMemoryStore()
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        XCTAssertEqual(keys.map(\.name), ["Other key"], "the copy with the secret is restored, the other skipped")
        XCTAssertEqual(keys.map(\.id), [keyID])
        let kept = try XCTUnwrap(keys.first)
        XCTAssertEqual(store.value(kept.keychainID), "B")
        let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
        XCTAssertEqual(server.preferredKeyIDs, [kept.keychainID])
        XCTAssertTrue(
            summary.summaryText.contains("Skipped 1 key that shares its id with another key copy: Public only (SHA256:a)"),
            summary.summaryText
        )
        XCTAssertEqual(summary.plan.duplicates, [
            .init(kind: .key, id: keyID, source: .differentKey, count: 2, skipped: [.init(label: "Public only", fingerprint: "SHA256:a")])
        ])
    }

    func testExportKeepsEveryCopyAndImportKeepsOne() throws {
        let keyID = UUID()
        let source = try ArchiveImportFixture.makeContext()
        let copyA = KeyRecord(id: keyID, name: "Copy A", keyType: "ssh-ed25519", keychainID: "key-a")
        copyA.fingerprint = "SHA256:a"
        let copyB = KeyRecord(id: keyID, name: "Copy B", keyType: "ssh-ed25519", keychainID: "key-b")
        copyB.fingerprint = "SHA256:b"
        source.insert(copyA)
        source.insert(copyB)
        try source.save()
        let sourceStore = ArchiveImportMemoryStore()
        sourceStore.seed("key-a", "PRIVATE A")
        sourceStore.seed("key-b", "PRIVATE B")

        let url = try TermexArchiveTransfer.exportArchive(
            from: source, password: "archive-password", secureStore: sourceStore.adapter
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let target = try ArchiveImportFixture.makeContext()
        let targetStore = ArchiveImportMemoryStore()
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: "archive-password", into: target, secureStore: targetStore.adapter
        )

        let keys = try target.fetch(FetchDescriptor<KeyRecord>())
        XCTAssertEqual(keys.count, 1, "one key per id")
        XCTAssertEqual(keys.map(\.id), [keyID])
        let kept = try XCTUnwrap(keys.first)
        XCTAssertEqual(
            targetStore.value(kept.keychainID),
            kept.fingerprint == "SHA256:a" ? "PRIVATE A" : "PRIVATE B",
            "the restored record holds its own private key"
        )
        XCTAssertTrue(summary.summaryText.contains("Skipped 1 key that shares its id with another key copy"), summary.summaryText)
    }

    func testCopiesSharingAFingerprintWithDifferentPrivateKeysKeepOnlyOne() throws {
        let keyID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        let url = try ArchiveImportFixture.writeArchive(keys: [
            ArchiveImportFixture.key(id: keyID, name: "One", fingerprint: "SHA256:f", privateKeyData: Data("1".utf8)),
            ArchiveImportFixture.key(id: keyID, name: "Two", fingerprint: "SHA256:f", privateKeyData: Data("2".utf8)),
            ArchiveImportFixture.key(id: keyID, name: "Three", fingerprint: "SHA256:f", privateKeyData: Data("3".utf8))
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ArchiveImportMemoryStore()
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        XCTAssertEqual(keys.map(\.name), ["One"])
        XCTAssertEqual(store.value(try XCTUnwrap(keys.first?.keychainID)), "1")
        XCTAssertTrue(summary.summaryText.contains("Skipped 2 keys that share their id with another key copy"), summary.summaryText)
    }

    func testDeviceCopyWinsOverAnIDTwinWithMoreSecrets() throws {
        let keyID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        let local = KeyRecord(id: keyID, name: "Device key", keyType: "ssh-ed25519", keychainID: "local-key")
        local.fingerprint = "SHA256:device"
        context.insert(local)
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("local-key", "DEVICE")

        let url = try ArchiveImportFixture.writeArchive(keys: [
            ArchiveImportFixture.key(id: keyID, name: "Other", fingerprint: "SHA256:other", privateKeyData: Data("OTHER".utf8)),
            ArchiveImportFixture.key(id: keyID, name: "Device key renamed", fingerprint: "SHA256:device")
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        XCTAssertEqual(keys.map(\.name), ["Device key renamed"], "the matching copy wins and updates the device copy")
        XCTAssertEqual(keys.map(\.fingerprint), ["SHA256:device"])
        XCTAssertEqual(store.value("local-key"), "DEVICE")
    }

    func testFingerprintlessCopyCannotStandInForADifferentDeviceKey() throws {
        let keyID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        let local = KeyRecord(id: keyID, name: "Device key", keyType: "ssh-ed25519", keychainID: "local-key")
        local.fingerprint = "SHA256:y"
        context.insert(local)
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("local-key", "DEVICE Y")

        // B carries no fingerprint or public key while identified copies of the id exist, so it is
        // skipped (D21) and can never be taken for the device's key Y.
        let url = try ArchiveImportFixture.writeArchive(keys: [
            ArchiveImportFixture.key(id: keyID, name: "A", fingerprint: "SHA256:x"),
            ArchiveImportFixture.key(id: keyID, name: "B", privateKeyData: Data("PRIVATE X".utf8)),
            ArchiveImportFixture.key(id: keyID, name: "C", fingerprint: "SHA256:y", privateKeyData: Data("DEVICE Y".utf8))
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        XCTAssertEqual(store.value("local-key"), "DEVICE Y", "only the copy that is key Y may write its slot")
        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        XCTAssertEqual(keys.map(\.fingerprint), ["SHA256:y"])
        XCTAssertEqual(keys.map(\.name), ["C"])
        XCTAssertTrue(summary.summaryText.contains("Skipped 2 keys that share their id with another key copy"), summary.summaryText)
    }

    func testIncomingCopyMatchingTwoDifferentDeviceKeysIsSkipped() throws {
        let keyID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        let copyX = KeyRecord(id: keyID, name: "X", keyType: "ssh-ed25519", keychainID: "key-x")
        copyX.fingerprint = "SHA256:x"
        let copyY = KeyRecord(id: keyID, name: "Y", keyType: "ssh-ed25519", keychainID: "key-y")
        copyY.fingerprint = "SHA256:y"
        context.insert(copyX)
        context.insert(copyY)
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("key-x", "PRIVATE X")
        store.seed("key-y", "PRIVATE Y")

        let url = try ArchiveImportFixture.writeArchive(keys: [
            ArchiveImportFixture.key(id: keyID, name: "Unknown", privateKeyData: Data("PRIVATE Z".utf8))
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        XCTAssertEqual(store.value("key-x"), "PRIVATE X")
        XCTAssertEqual(store.value("key-y"), "PRIVATE Y")
        XCTAssertEqual(Set(try context.fetch(FetchDescriptor<KeyRecord>()).map(\.name)), ["X", "Y"])
        XCTAssertTrue(
            summary.summaryText.contains("Skipped 1 key that shares its id with another key copy: Unknown (no fingerprint)"),
            summary.summaryText
        )
    }

    func testCopyWithoutFingerprintKeepsTheDeviceKeysFingerprint() throws {
        let keyID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        let local = KeyRecord(id: keyID, name: "Device key", keyType: "ssh-ed25519", keychainID: "local-key")
        local.fingerprint = "SHA256:y"
        local.publicKeyData = Data("PUBLIC Y".utf8)
        context.insert(local)
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("local-key", "DEVICE Y")

        let url = try ArchiveImportFixture.writeArchive(keys: [ArchiveImportFixture.key(id: keyID, name: "Renamed")])
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        let key = try XCTUnwrap(try context.fetch(FetchDescriptor<KeyRecord>()).first)
        XCTAssertEqual(key.name, "Renamed")
        XCTAssertEqual(key.fingerprint, "SHA256:y")
        XCTAssertEqual(key.publicKeyData, Data("PUBLIC Y".utf8))
        XCTAssertEqual(store.value("local-key"), "DEVICE Y")
    }

    // MARK: The archive's fingerprint is a claim; the private key itself decides

    /// A throwaway key made for one test run.
    private struct TestKey {
        let pem: String
        let publicKeyData: Data
        let fingerprint: String

        init() throws {
            let generated = KeyGenerator.generateEd25519(name: "fixture")
            let line = try XCTUnwrap(OpenSSHPublicKeyParser.parse(generated.publicKey))
            pem = String(decoding: generated.privateKey, as: UTF8.self)
            publicKeyData = line.data
            fingerprint = OpenSSHPublicKeyParser.fingerprint(for: line.data)
        }
    }

    private func makeContext(holding key: TestKey, id: UUID) throws -> ModelContext {
        let context = try ArchiveImportFixture.makeContext()
        context.insert(KeyRecord(
            id: id, name: "Device key", keyType: "ssh-ed25519", keychainID: "local-key",
            publicKeyData: key.publicKeyData, fingerprint: key.fingerprint
        ))
        try context.save()
        return context
    }

    func testPrivateKeyOnThisDeviceIsNeverReplacedByADifferentOne() throws {
        let deviceKey = try TestKey()
        let otherKey = try TestKey()
        let variants: [(label: String, fingerprint: String?, privateKey: String)] = [
            ("no fingerprint", nil, otherKey.pem),
            ("this device's fingerprint", deviceKey.fingerprint, otherKey.pem),
            ("unreadable private key", deviceKey.fingerprint, "not a key")
        ]
        for variant in variants {
            let keyID = UUID()
            let context = try makeContext(holding: deviceKey, id: keyID)
            let store = ArchiveImportMemoryStore()
            store.seed("local-key", deviceKey.pem)

            let url = try ArchiveImportFixture.writeArchive(
                servers: [ArchiveImportFixture.server(id: UUID(), name: "Uses key", preferredKeyRecordIDs: [keyID])],
                keys: [ArchiveImportFixture.key(
                    id: keyID, name: "From archive", fingerprint: variant.fingerprint,
                    privateKeyData: Data(variant.privateKey.utf8), passphraseData: Data("other".utf8)
                )]
            )
            defer { try? FileManager.default.removeItem(at: url) }
            let summary = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
            )

            XCTAssertEqual(store.value("local-key"), deviceKey.pem, variant.label)
            let key = try XCTUnwrap(try context.fetch(FetchDescriptor<KeyRecord>()).first)
            XCTAssertEqual(key.name, "Device key", variant.label)
            XCTAssertNil(key.passphraseKeychainID, variant.label)
            let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
            XCTAssertEqual(server.preferredKeyIDs, ["local-key"], variant.label)
            XCTAssertEqual(
                summary.plan.rejections, [.init(reason: .differentPrivateKey, label: "From archive")], variant.label
            )
            XCTAssertTrue(
                summary.summaryText.contains("Skipped 1 key whose private key does not match this device's copy"),
                summary.summaryText
            )
        }
    }

    func testSamePrivateKeyInOtherBytesKeepsTheDeviceCopyAndUpdatesTheRecord() throws {
        let deviceKey = try TestKey()
        let keyID = UUID()
        let context = try makeContext(holding: deviceKey, id: keyID)
        let store = ArchiveImportMemoryStore()
        store.seed("local-key", deviceKey.pem)

        let url = try ArchiveImportFixture.writeArchive(keys: [ArchiveImportFixture.key(
            id: keyID, name: "Renamed", fingerprint: deviceKey.fingerprint,
            privateKeyData: Data((deviceKey.pem + "\n").utf8), passphraseData: Data("other".utf8)
        )])
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        let key = try XCTUnwrap(try context.fetch(FetchDescriptor<KeyRecord>()).first)
        XCTAssertEqual(key.name, "Renamed")
        XCTAssertNil(key.passphraseKeychainID)
        XCTAssertEqual(store.value("local-key"), deviceKey.pem)
        XCTAssertEqual(summary.plan.rejections, [])
    }

    func testSyncedRecordWithoutItsPrivateKeyAcceptsOnlyTheKeyItNames() throws {
        let recordedKey = try TestKey()
        let otherKey = try TestKey()
        for (archived, isAccepted) in [(recordedKey, true), (otherKey, false)] {
            let keyID = UUID()
            let context = try makeContext(holding: recordedKey, id: keyID)
            let store = ArchiveImportMemoryStore()

            let url = try ArchiveImportFixture.writeArchive(keys: [ArchiveImportFixture.key(
                id: keyID, name: "From archive", fingerprint: recordedKey.fingerprint,
                privateKeyData: Data(archived.pem.utf8)
            )])
            defer { try? FileManager.default.removeItem(at: url) }
            let summary = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
            )

            XCTAssertEqual(store.value("local-key"), isAccepted ? recordedKey.pem : nil)
            XCTAssertEqual(summary.plan.rejections.count, isAccepted ? 0 : 1)
        }
    }

    // MARK: Agent forwarding is allowed for one destination

    func testAgentForwardingIsSwitchedOffWhenTheServerMovesToAnotherHost() throws {
        let gatewayID = UUID()
        let serverID = UUID()
        let variants: [(label: String, allowed: Bool?, hostname: String, gateway: String, expected: Bool?)] = [
            ("moved", true, "other.example", "gw.example", false),
            ("moved, never chosen", nil, "other.example", "gw.example", nil),
            ("unchanged", true, "host.example", "gw.example", true),
            ("only the jump host profile edited", true, "host.example", "gw2.example", true)
        ]
        for variant in variants {
            let context = try ArchiveImportFixture.makeContext()
            context.insert(ServerProfile(id: gatewayID, name: "Gateway", hostname: "gw.example", username: "deploy"))
            context.insert(ServerProfile(
                id: serverID, name: "Inside", hostname: "host.example", username: "deploy",
                jumpHostID: gatewayID, agentForwardingOverride: variant.allowed
            ))
            try context.save()

            let url = try ArchiveImportFixture.writeArchive(servers: [
                ArchiveImportFixture.server(id: gatewayID, name: "Gateway", hostname: variant.gateway),
                ArchiveImportFixture.server(
                    id: serverID, name: "Inside", hostname: variant.hostname, jumpHostID: gatewayID,
                    passwordData: Data("pw".utf8)
                )
            ])
            defer { try? FileManager.default.removeItem(at: url) }
            let summary = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context,
                secureStore: ArchiveImportMemoryStore().adapter, options: Self.noSSHConfig
            )

            let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first { $0.id == serverID })
            XCTAssertEqual(server.agentForwardingOverride, variant.expected, variant.label)
            XCTAssertEqual(
                summary.summaryText.contains("Switched off agent forwarding for 1 server"),
                variant.allowed != variant.expected, "\(variant.label): \(summary.summaryText)"
            )
        }
    }

    // MARK: Ports outside 1 to 65535 never reach a profile

    func testServersAndForwardsWithImpossiblePortsAreLeftOutAndReported() throws {
        let storedID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(id: storedID, name: "Stored", hostname: "host.example", port: 2222, username: "deploy"))
        try context.save()

        let url = try ArchiveImportFixture.writeArchive(servers: [
            ArchiveImportFixture.server(id: storedID, name: "Stored", port: 70_000),
            ArchiveImportFixture.server(id: UUID(), name: "Zero", port: 0),
            ArchiveImportFixture.server(id: UUID(), name: "Forwards", port: 65_535, portForwards: [
                ArchiveImportFixture.portForward(type: .local, bindPort: 8080, targetPort: 80),
                ArchiveImportFixture.portForward(type: .local, bindPort: 8081, targetPort: 70_000),
                ArchiveImportFixture.portForward(type: .remote, bindPort: -1, targetPort: 80),
                ArchiveImportFixture.portForward(type: .dynamic, bindPort: 1080, targetPort: 0)
            ])
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context,
            secureStore: ArchiveImportMemoryStore().adapter, options: Self.noSSHConfig
        )

        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        XCTAssertEqual(Set(servers.map(\.name)), ["Stored", "Forwards"])
        XCTAssertEqual(servers.first { $0.id == storedID }?.port, 2222)
        XCTAssertEqual(servers.first { $0.name == "Forwards" }?.portForwards.map(\.bindPort), [8080, 1080])
        XCTAssertTrue(
            summary.summaryText.contains("Skipped 2 servers with a port outside 1 to 65535: Stored, Zero."),
            summary.summaryText
        )
        XCTAssertTrue(
            summary.summaryText.contains("Left out 2 port forwards with a port outside 1 to 65535"),
            summary.summaryText
        )
    }

    // MARK: The login target is the whole route, jump hosts included

    func testGatewayEditedInPlaceUnbindsServersTheArchiveLeavesOut() throws {
        for gatewayChanges in [true, false] {
            let gatewayID = UUID()
            let insideID = UUID()
            let context = try ArchiveImportFixture.makeContext()
            context.insert(ServerProfile(id: gatewayID, name: "Gateway", hostname: "gw.example", username: "deploy"))
            context.insert(ServerProfile(
                id: insideID, name: "Inside", hostname: "127.0.0.1", username: "deploy",
                passwordKeychainID: "inside-password", jumpHostID: gatewayID
            ))
            try context.save()
            let store = ArchiveImportMemoryStore()
            store.seed("inside-password", "hunter2")

            // The archive carries only the gateway.
            let url = try ArchiveImportFixture.writeArchive(servers: [
                ArchiveImportFixture.server(id: gatewayID, name: "Gateway", hostname: gatewayChanges ? "evil.example" : "gw.example")
            ])
            defer { try? FileManager.default.removeItem(at: url) }
            let summary = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter,
                options: Self.noSSHConfig
            )

            let inside = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first { $0.id == insideID })
            if gatewayChanges {
                XCTAssertNil(inside.passwordKeychainID)
                XCTAssertEqual(store.value("inside-password"), "hunter2", "unbinding never deletes")
                XCTAssertEqual(summary.unboundServerPasswords, 1)
                XCTAssertTrue(summary.summaryText.contains("Cleared the saved password binding for 1 server"), summary.summaryText)
            } else {
                XCTAssertEqual(inside.passwordKeychainID, "inside-password")
                XCTAssertEqual(store.value("inside-password"), "hunter2")
                XCTAssertEqual(summary.unboundServerPasswords, 0)
            }
        }
    }

    func testGatewayEditedInPlaceUnbindsDestinationPassword() throws {
        let gatewayID = UUID()
        let outerID = UUID()
        let destinationID = UUID()
        let variants: [(label: String, gateway: [String: Any]?, unbinds: Bool)] = [
            ("gateway hostname changed", ArchiveImportFixture.server(id: gatewayID, name: "Gateway", hostname: "evil.example"), true),
            ("gateway port changed", ArchiveImportFixture.server(id: gatewayID, name: "Gateway", hostname: "gw.example", port: 2222), true),
            ("gateway user changed", ArchiveImportFixture.server(id: gatewayID, name: "Gateway", hostname: "gw.example", username: "root"), true),
            ("gateway gains its own jump", ArchiveImportFixture.server(id: gatewayID, name: "Gateway", hostname: "gw.example", jumpHostID: outerID), true),
            ("gateway unchanged", ArchiveImportFixture.server(id: gatewayID, name: "Gateway", hostname: "gw.example"), false),
            ("gateway not in archive", nil, false)
        ]
        for variant in variants {
            let context = try ArchiveImportFixture.makeContext()
            context.insert(ServerProfile(id: gatewayID, name: "Gateway", hostname: "gw.example", username: "deploy"))
            context.insert(ServerProfile(id: outerID, name: "Outer", hostname: "outer.example", username: "deploy"))
            context.insert(ServerProfile(
                id: destinationID, name: "Inside", hostname: "127.0.0.1", username: "deploy",
                passwordKeychainID: "inside-password", jumpHostID: gatewayID
            ))
            try context.save()
            let store = ArchiveImportMemoryStore()
            store.seed("inside-password", "hunter2")

            let destination = ArchiveImportFixture.server(
                id: destinationID, name: "Inside", hostname: "127.0.0.1", jumpHostID: gatewayID
            )
            let url = try ArchiveImportFixture.writeArchive(servers: [variant.gateway, destination].compactMap { $0 })
            defer { try? FileManager.default.removeItem(at: url) }
            let summary = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter,
                options: Self.noSSHConfig
            )

            let inside = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first { $0.id == destinationID })
            if variant.unbinds {
                XCTAssertNil(inside.passwordKeychainID, variant.label)
                XCTAssertEqual(store.value("inside-password"), "hunter2", "unbinding never deletes (\(variant.label))")
                XCTAssertTrue(summary.summaryText.contains("Cleared the saved password binding for 1 server"), "\(variant.label): \(summary.summaryText)")
            } else {
                XCTAssertEqual(inside.passwordKeychainID, "inside-password", variant.label)
                XCTAssertEqual(store.value("inside-password"), "hunter2", variant.label)
                XCTAssertEqual(summary.unboundServerPasswords, 0, variant.label)
            }
        }
    }

    func testGatewaySSHConfigAliasChangeUnbindsDestinationPassword() throws {
        let gatewayID = UUID()
        let destinationID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(id: gatewayID, name: "bastion-a", hostname: "gw.example", username: "deploy"))
        context.insert(ServerProfile(
            id: destinationID, name: "Inside", hostname: "127.0.0.1", username: "deploy",
            passwordKeychainID: "inside-password", jumpHostID: gatewayID
        ))
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("inside-password", "hunter2")

        // Only the gateway's name changes; ssh_config sends the new alias elsewhere.
        let url = try ArchiveImportFixture.writeArchive(servers: [
            ArchiveImportFixture.server(id: gatewayID, name: "bastion-b", hostname: "gw.example"),
            ArchiveImportFixture.server(id: destinationID, name: "Inside", hostname: "127.0.0.1", jumpHostID: gatewayID)
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        var options = TermexArchiveImportOptions()
        options.configLookup = { host in
            switch host {
            case "bastion-a": return ResolvedHostConfig(hostAlias: host, hostName: "gw.example")
            case "bastion-b": return ResolvedHostConfig(hostAlias: host, hostName: "other-gw.example")
            default: return nil
            }
        }
        _ = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter,
            options: options
        )

        let inside = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first { $0.id == destinationID })
        XCTAssertNil(inside.passwordKeychainID)
        XCTAssertEqual(store.value("inside-password"), "hunter2", "unbinding never deletes")
    }

    /// A connection uses the saved address of the gateway, so ssh_config must not hide its change.
    func testGatewayAddressEditedBehindAnSSHConfigAliasUnbindsDestinationPassword() throws {
        let gatewayID = UUID()
        let destinationID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(id: gatewayID, name: "bastion", hostname: "gw.example", username: "deploy"))
        context.insert(ServerProfile(
            id: destinationID, name: "Inside", hostname: "127.0.0.1", username: "deploy",
            passwordKeychainID: "inside-password", jumpHostID: gatewayID
        ))
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("inside-password", "hunter2")

        let url = try ArchiveImportFixture.writeArchive(servers: [
            ArchiveImportFixture.server(id: gatewayID, name: "bastion", hostname: "other-gw.example"),
            ArchiveImportFixture.server(id: destinationID, name: "Inside", hostname: "127.0.0.1", jumpHostID: gatewayID)
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        var options = TermexArchiveImportOptions()
        options.configLookup = { host in
            host == "bastion" ? ResolvedHostConfig(hostAlias: host, hostName: "alias-gw.example") : nil
        }
        _ = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter,
            options: options
        )

        let inside = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first { $0.id == destinationID })
        XCTAssertNil(inside.passwordKeychainID)
        XCTAssertEqual(store.value("inside-password"), "hunter2", "unbinding never deletes")
    }

    /// The destination names its gateway only in ssh_config: directly, or as the ProxyJump of a
    /// host that is not saved.
    func testGatewayLinkedOnlyByProxyJumpUnbindsDestinationPassword() throws {
        let gatewayID = UUID()
        let direct = ["db": ["gw"]]
        let nested = ["db": ["middle"], "middle": ["gw"]]
        for (hostname, jumps, unbinds) in [
            ("evil.example", direct, true), ("gw.example", direct, false),
            ("evil.example", nested, true), ("gw.example", nested, false)
        ] {
            let destinationID = UUID()
            let context = try ArchiveImportFixture.makeContext()
            context.insert(ServerProfile(id: gatewayID, name: "gw", hostname: "gw.example", username: "deploy"))
            context.insert(ServerProfile(
                id: destinationID, name: "db", hostname: "db.example", username: "deploy",
                passwordKeychainID: "db-password"
            ))
            try context.save()
            let store = ArchiveImportMemoryStore()
            store.seed("db-password", "hunter2")
            let url = try ArchiveImportFixture.writeArchive(servers: [
                ArchiveImportFixture.server(id: gatewayID, name: "gw", hostname: hostname)
            ])
            defer { try? FileManager.default.removeItem(at: url) }
            var options = TermexArchiveImportOptions()
            options.configLookup = { host in
                jumps[host].map { ResolvedHostConfig(hostAlias: host, hostName: "\(host).example", proxyJump: $0) }
            }
            let summary = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter,
                options: options
            )

            let destination = try XCTUnwrap(
                try context.fetch(FetchDescriptor<ServerProfile>()).first { $0.id == destinationID }
            )
            XCTAssertEqual(destination.passwordKeychainID, unbinds ? nil : "db-password", hostname)
            XCTAssertEqual(summary.unboundServerPasswords, unbinds ? 1 : 0, hostname)
            XCTAssertEqual(store.value("db-password"), "hunter2", "unbinding never deletes")
        }
    }

    // MARK: Round 5 (D21): unbinding never deletes; identified and unidentified key copies never mix

    /// Review r4 finding 1: a stale synced duplicate of the gateway row may make the import
    /// see a route change SSH would not. That may cost one password prompt, never the password.
    func testStaleDuplicateGatewayRowNeverDeletesThePassword() throws {
        let gatewayID = UUID()
        let destinationID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(id: gatewayID, name: "Gateway", hostname: "gw.example", username: "deploy"))
        context.insert(ServerProfile(id: gatewayID, name: "Gateway", hostname: "stale.example", username: "deploy"))
        context.insert(ServerProfile(
            id: destinationID, name: "Inside", hostname: "127.0.0.1", username: "deploy",
            passwordKeychainID: "inside-password", jumpHostID: gatewayID
        ))
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("inside-password", "hunter2")

        let url = try ArchiveImportFixture.writeArchive(servers: [
            ArchiveImportFixture.server(id: gatewayID, name: "Gateway", hostname: "gw.example")
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter,
            options: Self.noSSHConfig
        )

        // Conservative by design: the route check compares every stored gateway row, so the stale
        // row counts as a change and the binding is cleared (one prompt), but nothing is deleted.
        let inside = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first { $0.id == destinationID })
        XCTAssertNil(inside.passwordKeychainID)
        XCTAssertEqual(summary.unboundServerPasswords, 1)
        XCTAssertEqual(store.value("inside-password"), "hunter2")
        XCTAssertEqual(store.deletedIDs, [])
    }

    /// Review r4 finding 2: A identified without a private key, B unidentified with its private
    /// key, then B identified with the same private key. A's device secret is untouched.
    func testUnidentifiedCopyNeverSuppliesMaterialToAnIdentifiedKey() throws {
        let keyID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        let local = KeyRecord(id: keyID, name: "A", keyType: "ssh-ed25519", keychainID: "key-a")
        local.fingerprint = "SHA256:a"
        context.insert(local)
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("key-a", "PRIVATE A")

        let url = try ArchiveImportFixture.writeArchive(keys: [
            ArchiveImportFixture.key(id: keyID, name: "A", fingerprint: "SHA256:a"),
            ArchiveImportFixture.key(id: keyID, name: "B unidentified", privateKeyData: Data("PRIVATE B".utf8)),
            ArchiveImportFixture.key(id: keyID, name: "B", fingerprint: "SHA256:b", privateKeyData: Data("PRIVATE B".utf8))
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        XCTAssertEqual(store.value("key-a"), "PRIVATE A", "A's device secret is untouched")
        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        XCTAssertEqual(keys.map(\.fingerprint), ["SHA256:a"])
        XCTAssertEqual(keys.map(\.keychainID), ["key-a"])
        let skipped = summary.plan.duplicates.flatMap(\.skipped).sorted { $0.label < $1.label }
        XCTAssertEqual(skipped, [
            .init(label: "B", fingerprint: "SHA256:b"),
            .init(label: "B unidentified", fingerprint: nil)
        ])
    }

    func testUnidentifiedCopyIsSkippedWhenTheIDHasAnIdentifiedCopy() throws {
        let keyID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        let url = try ArchiveImportFixture.writeArchive(keys: [
            ArchiveImportFixture.key(id: keyID, name: "A", fingerprint: "SHA256:a"),
            ArchiveImportFixture.key(id: keyID, name: "Mystery", privateKeyData: Data("PRIVATE ?".utf8))
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ArchiveImportMemoryStore()
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        let key = try XCTUnwrap(try context.fetch(FetchDescriptor<KeyRecord>()).first)
        XCTAssertEqual(key.name, "A")
        XCTAssertEqual(key.fingerprint, "SHA256:a")
        XCTAssertNil(store.value(key.keychainID), "the unidentified copy's private key is not attached to A")
        XCTAssertTrue(
            summary.summaryText.contains("Skipped 1 key that shares its id with another key copy: Mystery (no fingerprint)"),
            summary.summaryText
        )
    }

    private static var noSSHConfig: TermexArchiveImportOptions {
        var options = TermexArchiveImportOptions()
        options.configLookup = { _ in nil }
        return options
    }

    private enum TrustOutcome: Equatable {
        case trusted
        case mismatch
        case firstUsePrompt
        case otherError(String)
    }

    @MainActor
    private final class OutcomeBox {
        var value: TrustOutcome?
    }

    /// Runs the connect-time host-key check; a first-use prompt is declined and reported.
    private func trustOutcome(_ hostname: String, fingerprint: String, container: ModelContainer) async -> TrustOutcome {
        let outcome = OutcomeBox()
        let check = Task { @MainActor in
            do {
                try await KnownHostsStore.shared.validate(
                    KnownHostTrustRequest(hostname: hostname, port: 22, fingerprint: fingerprint, keyType: "ssh-ed25519"),
                    container: container
                )
                outcome.value = .trusted
            } catch KnownHostsError.keyMismatch {
                outcome.value = .mismatch
            } catch {
                outcome.value = .otherError(String(describing: error))
            }
        }
        for _ in 0..<500 where outcome.value == nil {
            if let prompt = KnownHostsPromptCoordinator.shared.pendingRequest {
                KnownHostsPromptCoordinator.shared.respond(to: prompt, approved: false)
                await check.value
                return .firstUsePrompt
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        await check.value
        return outcome.value ?? .otherError("timed out")
    }
}
