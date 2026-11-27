import ConfigKit
import Foundation
import SwiftData
import XCTest
@testable import Termex

/// Review rounds 2 and 3 of the archive import plan: a password never follows a server
/// to a new destination, trusted host keys match whatever the hostname spelling,
/// duplicate ids neither lose keys nor leave the store trapping at launch.
@MainActor
final class ArchiveImportSafetyTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        KnownHostsPromptCoordinator.shared.resetForTesting()
    }

    // MARK: A changed login target never keeps the old password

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
            XCTAssertNil(store.value("local-password"), "unreferenced password is removed (\(variant.label))")
            XCTAssertEqual(store.deletedIDs, ["local-password"], variant.label)
            XCTAssertTrue(summary.summaryText.contains("Cleared the saved password for 1 server"), summary.summaryText)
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
        XCTAssertEqual(store.deletedIDs, ["local-password"])
        XCTAssertEqual(summary.plan.entries.first?.secrets, [.init(kind: .password, action: .unbind)])
    }

    func testFailedModelSaveLeavesStagedPasswordDeletionUndone() throws {
        let serverID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(
            id: serverID, name: "Local", hostname: "host.example", username: "deploy",
            passwordKeychainID: "local-password"
        ))
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("local-password", "hunter2")
        var options = Self.noSSHConfig
        options.saveModel = { _ in throw CocoaError(.coderInvalidValue) }

        let url = try ArchiveImportFixture.writeArchive(
            servers: [ArchiveImportFixture.server(id: serverID, name: "Local", hostname: "other.example")]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter,
            options: options
        ))

        XCTAssertEqual(store.value("local-password"), "hunter2")
        XCTAssertEqual(store.deletedIDs, [])
        let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
        XCTAssertEqual(server.passwordKeychainID, "local-password")
        XCTAssertEqual(server.hostname, "host.example")
    }

    func testUnboundPasswordStillReferencedElsewhereIsKept() throws {
        let serverID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        context.insert(ServerProfile(
            id: serverID, name: "Local", hostname: "host.example", username: "deploy",
            passwordKeychainID: "shared-password"
        ))
        context.insert(ServerProfile(
            name: "Sibling", hostname: "sibling.example", username: "deploy",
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
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        XCTAssertNil(servers.first { $0.id == serverID }?.passwordKeychainID)
        XCTAssertEqual(servers.first { $0.name == "Sibling" }?.passwordKeychainID, "shared-password")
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

        let result = try AppDataMaintenance.repairDanglingReferences(
            in: context, secureStore: ArchiveImportMemoryStore().adapter
        )
        XCTAssertEqual(result.removedJumpHostCycles, 0)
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

    // MARK: Distinct keys sharing one id are all kept

    func testExportAndImportKeepDistinctKeysSharingAnID() throws {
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
        XCTAssertEqual(Set(keys.map(\.name)), ["Copy A", "Copy B"], "export emits both copies, import keeps both")
        XCTAssertEqual(Set(keys.compactMap { targetStore.value($0.keychainID) }), ["PRIVATE A", "PRIVATE B"])
        XCTAssertEqual(Set(keys.map(\.id)).count, 2, "the extra copy gets its own id")
        XCTAssertTrue(keys.contains { $0.id == keyID })
        XCTAssertTrue(summary.summaryText.contains("1 key that shared an id"), summary.summaryText)
    }

    func testImportKeepsDistinctKeyCopiesAndServerUsesThePreferredOne() throws {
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
        XCTAssertEqual(Set(keys.map(\.name)), ["Public only", "Other key"])
        let preferred = try XCTUnwrap(keys.first { $0.id == keyID })
        XCTAssertEqual(preferred.name, "Other key", "the copy with the secret keeps the id servers point at")
        XCTAssertEqual(store.value(preferred.keychainID), "B")
        let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
        XCTAssertEqual(server.preferredKeyIDs, [preferred.keychainID])
        XCTAssertEqual(summary.plan.duplicates.map(\.source), [.distinctIncoming])
        XCTAssertEqual(summary.plan.entries.filter { $0.kind == .key }.map(\.action), [.add, .add])
    }

    func testDistinctPrivateKeysSharingAFingerprintEachGetTheirOwnID() throws {
        let keyID = UUID()
        let context = try ArchiveImportFixture.makeContext()
        let url = try ArchiveImportFixture.writeArchive(keys: [
            ArchiveImportFixture.key(id: keyID, name: "One", fingerprint: "SHA256:f", privateKeyData: Data("1".utf8)),
            ArchiveImportFixture.key(id: keyID, name: "Two", fingerprint: "SHA256:f", privateKeyData: Data("2".utf8)),
            ArchiveImportFixture.key(id: keyID, name: "Three", fingerprint: "SHA256:f", privateKeyData: Data("3".utf8))
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ArchiveImportMemoryStore()
        _ = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        XCTAssertEqual(keys.count, 3)
        XCTAssertEqual(Set(keys.map(\.id)).count, 3, "no two restored copies share an id")
        XCTAssertEqual(Set(keys.compactMap { store.value($0.keychainID) }), ["1", "2", "3"])
    }

    func testDeviceCopyOfADistinctKeyKeepsItsIDOnImport() throws {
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
            ArchiveImportFixture.key(id: keyID, name: "Device key", fingerprint: "SHA256:device", privateKeyData: Data("DEVICE".utf8))
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
        )

        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        let kept = try XCTUnwrap(keys.first { $0.id == keyID })
        XCTAssertEqual(kept.fingerprint, "SHA256:device", "the copy this device holds keeps the id")
        XCTAssertEqual(store.value("local-key"), "DEVICE")
        XCTAssertEqual(Set(keys.map(\.fingerprint)), ["SHA256:device", "SHA256:other"])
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
