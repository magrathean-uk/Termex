import Foundation
import SwiftData
import XCTest
@testable import Termex

@MainActor
final class ArchiveImportLifecycleTests: XCTestCase {
    func testImportPausesAutosaveAndRestoresTheCallersSetting() throws {
        for saveFails in [false, true] {
            let context = try ArchiveImportFixture.makeContext()
            context.autosaveEnabled = true
            let url = try ArchiveImportFixture.writeArchive(
                servers: [ArchiveImportFixture.server(id: UUID(), name: "Imported")]
            )
            defer { try? FileManager.default.removeItem(at: url) }
            var autosaveDuringImport: Bool?
            var options = TermexArchiveImportOptions()
            options.saveModel = {
                autosaveDuringImport = $0.autosaveEnabled
                if saveFails { throw CocoaError(.coderInvalidValue) }
                try $0.save()
            }

            let result = Result {
                try TermexArchiveTransfer.importArchive(
                    from: url, password: ArchiveImportFixture.password, into: context,
                    secureStore: ArchiveImportMemoryStore().adapter, options: options
                )
            }

            XCTAssertEqual((try? result.get()) == nil, saveFails)
            XCTAssertEqual(autosaveDuringImport, false, "a half-done import must not be saved")
            XCTAssertTrue(context.autosaveEnabled)
            XCTAssertEqual(try context.fetch(FetchDescriptor<ServerProfile>()).count, saveFails ? 0 : 1)
        }
    }

    // MARK: #23 absent secrets never delete existing Keychain items

    func testImportWithoutServerPasswordKeepsExistingKeychainPassword() throws {
        let serverID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(
            id: serverID, name: "Local", hostname: "host.example", username: "deploy",
            passwordKeychainID: "local-password"
        ))
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("local-password", "hunter2")

        // Same login target (name, host, port, username); only a non-target field changes.
        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: serverID, name: "Local", startupCommand: "uptime")]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
        XCTAssertEqual(server.startupCommand, "uptime")
        XCTAssertEqual(server.passwordKeychainID, "local-password")
        XCTAssertEqual(store.value("local-password"), "hunter2")
        XCTAssertEqual(store.deletedIDs, [])
        XCTAssertEqual(summary.plan.entries.map(\.action), [.update])
        XCTAssertEqual(summary.plan.entries.first?.secrets, [.init(kind: .password, action: .keepExisting)])
    }

    func testImportWithoutKeySecretsKeepsExistingPrivateKeyAndPassphrase() throws {
        let keyID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        let key = KeyRecord(id: keyID, name: "Local", keyType: "ssh-ed25519", keychainID: "local-key")
        key.passphraseKeychainID = "local-passphrase"
        context.insert(key)
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("local-key", "PRIVATE KEY")
        store.seed("local-passphrase", "passphrase")

        let url = try ArchiveImportFixture.writeArchive(
            keys: [ArchiveImportFixture.key(id: keyID, name: "From archive")]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        let imported = try XCTUnwrap(try context.fetch(FetchDescriptor<KeyRecord>()).first)
        XCTAssertEqual(imported.name, "From archive")
        XCTAssertEqual(imported.keychainID, "local-key")
        XCTAssertEqual(imported.passphraseKeychainID, "local-passphrase")
        XCTAssertEqual(store.value("local-key"), "PRIVATE KEY")
        XCTAssertEqual(store.value("local-passphrase"), "passphrase")
        XCTAssertEqual(store.deletedIDs, [])
        XCTAssertEqual(summary.plan.entries.first?.secrets, [
            .init(kind: .privateKey, action: .keepExisting),
            .init(kind: .passphrase, action: .keepExisting)
        ])
    }

    func testImportWithSecretsStillReplacesExistingSecrets() throws {
        let serverID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(
            id: serverID, name: "Local", hostname: "host.example", username: "deploy",
            passwordKeychainID: "local-password"
        ))
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("local-password", "old")

        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: serverID, name: "Local", passwordData: Data("new".utf8))]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        XCTAssertEqual(store.value("local-password"), "new")
    }

    func testImportWithoutSnippetAndEnvironmentFieldsKeepsTheDeviceValues() throws {
        let serverID = UUID()
        let snippetID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        let local = ServerProfile(id: serverID, name: "Local", hostname: "host.example", username: "deploy")
        local.startupSnippetIDs = [snippetID]
        local.startupSnippetCommands = ["uptime"]
        local.environmentVariables = [ServerEnvironmentVariable(key: "LANG", value: "C")]
        local.startupCommand = "date"
        context.insert(local)
        try context.save()

        // The fixture's server has none of the three fields, like an archive made before 3.1.
        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: serverID, name: "From archive")]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context,
            secureStore: ArchiveImportMemoryStore().adapter
        )

        let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
        XCTAssertEqual(server.name, "From archive")
        XCTAssertEqual(server.startupSnippetIDs, [snippetID])
        XCTAssertEqual(server.startupSnippetCommands, ["uptime"])
        XCTAssertEqual(server.environmentVariables.map(\.key), ["LANG"])
        XCTAssertNil(server.startupCommand, "an absent startup command means that none is set")
    }

    // MARK: Export names what the archive cannot restore

    func testExportWarningNamesSecretsTheArchiveCannotRestore() throws {
        let context = try ArchiveImportFixture.makeContext()
        context.insert(KeyRecord(name: "Held", keyType: "ssh-ed25519", keychainID: "held-key"))
        context.insert(ServerProfile(
            name: "Complete", hostname: "a.example", username: "deploy", passwordKeychainID: "held-password"
        ))
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("held-key", "PRIVATE KEY")
        store.seed("held-password", "hunter2")
        XCTAssertNil(try TermexArchiveTransfer.exportWarning(from: context, secureStore: store.adapter))

        context.insert(KeyRecord(
            name: "Synced", keyType: "ssh-ed25519", keychainID: "absent-key", passphraseKeychainID: "absent-passphrase"
        ))
        context.insert(KeyRecord(name: "Enclave", keyType: "ecdsa-sha2-nistp256", keychainID: "enclave-key"))
        store.seed("enclave-key", "termex-secure-enclave-p256-v1\nabc")
        context.insert(ServerProfile(
            name: "Incomplete", hostname: "b.example", username: "deploy", passwordKeychainID: "absent-password"
        ))
        try context.save()

        XCTAssertEqual(
            try TermexArchiveTransfer.exportWarning(from: context, secureStore: store.adapter),
            """
            Private keys not on this device: Synced.
            Saved passphrases not on this device: Synced.
            Passwords not on this device: Incomplete.
            Secure Enclave keys, which work only on the device that made them: Enclave.
            """
        )
    }

    // MARK: #25 a different host key for a trusted record is a conflict

    func testImportKeepsTrustedHostKeyWhenArchiveHasSameIDAndDifferentFingerprint() throws {
        let hostID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(KnownHostRecord(
            id: hostID, hostname: "host.example", port: 22,
            keyFingerprint: "SHA256:rotated", keyType: "ssh-ed25519",
            createdAt: Date(timeIntervalSince1970: 500)
        ))
        try context.save()

        let url = try ArchiveImportFixture.writeArchive(knownHosts: [
            ArchiveImportFixture.knownHost(id: hostID, hostname: "host.example", fingerprint: "SHA256:stale")
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context,
            secureStore: ArchiveImportMemoryStore().adapter
        )

        let hosts = try context.fetch(FetchDescriptor<KnownHostRecord>())
        XCTAssertEqual(hosts.count, 1)
        XCTAssertEqual(hosts.first?.keyFingerprint, "SHA256:rotated")
        XCTAssertEqual(summary.plan.conflicts.map(\.action), [
            .conflict(.hostKeyChanged(trustedFingerprint: "SHA256:rotated", incomingFingerprint: "SHA256:stale"))
        ])
        XCTAssertEqual(summary.insertedKnownHosts, 0)
        XCTAssertTrue(summary.summaryText.contains("Skipped 1 conflicting host key"), summary.summaryText)
    }

    func testImportLeavesMatchingTrustedHostKeyUnchanged() throws {
        let hostID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(KnownHostRecord(
            id: hostID, hostname: "host.example", port: 22,
            keyFingerprint: "SHA256:same", keyType: "ssh-ed25519"
        ))
        try context.save()

        let url = try ArchiveImportFixture.writeArchive(knownHosts: [
            ArchiveImportFixture.knownHost(id: hostID, hostname: "host.example", fingerprint: "SHA256:same"),
            ArchiveImportFixture.knownHost(
                id: UUID(), hostname: "new.example", fingerprint: "SHA256:new",
                createdAt: Date(timeIntervalSince1970: 2_000)
            )
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let plan = try TermexArchiveTransfer.planImport(from: url, password: ArchiveImportFixture.password, into: context)
        XCTAssertEqual(plan.entries.map(\.action), [.unchanged, .add])
        XCTAssertEqual(try context.fetch(FetchDescriptor<KnownHostRecord>()).count, 1, "planning writes nothing")

        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context,
            secureStore: ArchiveImportMemoryStore().adapter
        )
        XCTAssertEqual(summary.plan, plan)
        XCTAssertEqual(summary.insertedKnownHosts, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KnownHostRecord>()).count, 2)
    }

    func testImportDoesNotMoveTrustedHostKeyRecordToAnotherEndpoint() throws {
        let hostID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(KnownHostRecord(
            id: hostID, hostname: "host.example", port: 22,
            keyFingerprint: "SHA256:local", keyType: "ssh-ed25519"
        ))
        try context.save()

        let url = try ArchiveImportFixture.writeArchive(knownHosts: [
            ArchiveImportFixture.knownHost(id: hostID, hostname: "elsewhere.example", fingerprint: "SHA256:other")
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context,
            secureStore: ArchiveImportMemoryStore().adapter
        )

        let host = try XCTUnwrap(try context.fetch(FetchDescriptor<KnownHostRecord>()).first { $0.id == hostID })
        XCTAssertEqual(host.hostname, "host.example")
        XCTAssertEqual(host.keyFingerprint, "SHA256:local")
        XCTAssertEqual(summary.plan.conflicts.map(\.action), [
            .conflict(.hostKeyIDInUse(trustedEndpoint: KnownHostEndpointKey(hostname: "host.example", port: 22)))
        ])
        XCTAssertFalse(summary.summaryText.contains("different key"), summary.summaryText)
        XCTAssertTrue(summary.summaryText.contains("Skipped 1 conflicting host key"), summary.summaryText)
    }

    // MARK: #27 duplicate model ids do not crash and resolve deterministically

    func testImportWithDuplicateArchiveIDsKeepsFirstOccurrence() throws {
        let serverID = UUID()
        let keyID = UUID()
        let context = try ArchiveImportFixture.makeContext()

        let url = try ArchiveImportFixture.writeArchive(
            servers: [
                ArchiveImportFixture.server(id: serverID, name: "First"),
                ArchiveImportFixture.server(id: serverID, name: "Second")
            ],
            keys: [
                ArchiveImportFixture.key(id: keyID, name: "First key", privateKeyData: Data("one".utf8)),
                // Same key material, so the copies collapse (different material is skipped, see ArchiveImportSafetyTests).
                ArchiveImportFixture.key(id: keyID, name: "Second key", privateKeyData: Data("one".utf8))
            ]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ArchiveImportMemoryStore()
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        XCTAssertEqual(servers.map(\.name), ["First"])
        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        XCTAssertEqual(keys.map(\.name), ["First key"])
        XCTAssertEqual(store.value(try XCTUnwrap(keys.first?.keychainID)), "one")
        XCTAssertEqual(summary.plan.duplicates, [
            .init(kind: .key, id: keyID, source: .incoming, count: 2),
            .init(kind: .server, id: serverID, source: .incoming, count: 2)
        ])
        XCTAssertTrue(summary.summaryText.contains("Ignored 2 repeated archive items"), summary.summaryText)
    }

    func testImportToleratesDuplicateExistingIDs() throws {
        let serverID = UUID()
        let keyID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(id: serverID, name: "Copy A", hostname: "a.example", username: "deploy"))
        context.insert(ServerProfile(id: serverID, name: "Copy B", hostname: "b.example", username: "deploy"))
        context.insert(KeyRecord(id: keyID, name: "Key A", keyType: "ssh-ed25519", keychainID: "key-a"))
        context.insert(KeyRecord(id: keyID, name: "Key B", keyType: "ssh-ed25519", keychainID: "key-b"))
        try context.save()

        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: serverID, name: "Imported")],
            keys: [ArchiveImportFixture.key(id: keyID, name: "Imported key")]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context,
            secureStore: ArchiveImportMemoryStore().adapter
        )

        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        XCTAssertEqual(servers.count, 2)
        XCTAssertEqual(Set(servers.map(\.name)), ["Imported"])
        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        XCTAssertEqual(keys.count, 2)
        XCTAssertEqual(Set(keys.map(\.name)), ["Imported key"])
        XCTAssertEqual(Set(summary.plan.duplicates.map(\.source)), [.existing])
        XCTAssertEqual(summary.updatedServers, 1)
        XCTAssertEqual(summary.updatedKeys, 1)
    }

    func testDuplicateExistingKeysPointServersAtTheCopyWhoseSecretIsPresent() throws {
        let keyID = UUID()
        let serverID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(KeyRecord(id: keyID, name: "Key A", keyType: "ssh-ed25519", keychainID: "key-a"))
        context.insert(KeyRecord(id: keyID, name: "Key B", keyType: "ssh-ed25519", keychainID: "key-b"))
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("key-b", "PRIVATE KEY")

        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: serverID, name: "Uses key", preferredKeyRecordIDs: [keyID])],
            keys: [ArchiveImportFixture.key(id: keyID, name: "Imported key")]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
        XCTAssertEqual(server.preferredKeyIDs, ["key-b"])
    }
}
