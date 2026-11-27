import Foundation
import SwiftData
import XCTest
@testable import Termex

/// Review round 2 of the archive import plan: a password never follows a server to a
/// new destination, host-key spelling follows the archive, duplicate ids neither lose
/// secrets nor leave the store trapping at launch.
@MainActor
final class ArchiveImportSafetyTests: XCTestCase {
    // MARK: Finding 1: a changed login target never keeps the old password

    func testImportChangingLoginTargetWithoutPasswordUnbindsDevicePassword() throws {
        let variants: [(label: String, server: (UUID) -> [String: Any])] = [
            ("hostname", { ArchiveImportFixture.server(id: $0, name: "Local", hostname: "other.example") }),
            ("port", { ArchiveImportFixture.server(id: $0, name: "Local", port: 2222) }),
            ("username", { ArchiveImportFixture.server(id: $0, name: "Local", username: "root") }),
            ("name (ssh_config alias)", { ArchiveImportFixture.server(id: $0, name: "Elsewhere") })
        ]
        for variant in variants {
            let serverID = UUID()
            let context = try ArchiveImportFixture.makeContext()
            context.insert(ServerProfile(
                id: serverID, name: "Local", hostname: "host.example", username: "deploy",
                passwordKeychainID: "local-password"
            ))
            try context.save()
            let store = ArchiveImportMemoryStore()
            store.seed("local-password", "hunter2")

            let url = try ArchiveImportFixture.writeArchive(servers: [variant.server(serverID)])
            defer { try? FileManager.default.removeItem(at: url) }
            let summary = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context, secureStore: store.adapter
            )

            let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
            XCTAssertNil(server.passwordKeychainID, variant.label)
            XCTAssertNil(loadPassword(from: ServerSnapshot(server: server), secureStore: store.adapter), variant.label)
            XCTAssertNil(store.value("local-password"), "unreferenced password is removed (\(variant.label))")
            XCTAssertEqual(store.deletedIDs, ["local-password"], variant.label)
            XCTAssertTrue(summary.summaryText.contains("Removed the saved password from 1 server"), summary.summaryText)
            XCTAssertEqual(summary.plan.entries.first?.secrets, [.init(kind: .password, action: .unbind)], variant.label)
            XCTAssertEqual(summary.unboundServerPasswords, 1, variant.label)
        }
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

    // MARK: Finding 2: a matching host key takes the archive's hostname spelling

    func testMatchingHostKeyTakesArchiveSpellingSoTheServerFindsItsPin() throws {
        for spelling in ["host.example", "Host.Example"] {
            let context = try ArchiveImportFixture.makeContext()
            let trustedID = UUID()
            context.insert(KnownHostRecord(
                id: trustedID, hostname: "host.example", port: 22,
                keyFingerprint: "SHA256:same", keyType: "ssh-ed25519"
            ))
            try context.save()

            let url = try ArchiveImportFixture.writeArchive(
                servers: [ArchiveImportFixture.server(id: UUID(), name: "Server", hostname: spelling)],
                knownHosts: [ArchiveImportFixture.knownHost(id: UUID(), hostname: spelling, fingerprint: "SHA256:same")]
            )
            defer { try? FileManager.default.removeItem(at: url) }
            let summary = try TermexArchiveTransfer.importArchive(
                from: url, password: ArchiveImportFixture.password, into: context,
                secureStore: ArchiveImportMemoryStore().adapter
            )

            let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
            let pins = try connectLookup(hostname: server.hostname, port: server.port, in: context)
            XCTAssertEqual(pins.map(\.id), [trustedID], spelling)
            XCTAssertEqual(pins.map(\.keyFingerprint), ["SHA256:same"], spelling)
            XCTAssertEqual(try context.fetch(FetchDescriptor<KnownHostRecord>()).count, 1, spelling)
            XCTAssertTrue(summary.plan.conflicts.isEmpty, spelling)
            let hostEntry = try XCTUnwrap(summary.plan.entries.first { $0.kind == .knownHost })
            XCTAssertEqual(hostEntry.action, spelling == "host.example" ? .unchanged : .update, spelling)
            XCTAssertEqual(summary.updatedKnownHosts, spelling == "host.example" ? 0 : 1, spelling)
        }
    }

    func testDifferentHostKeyWithOtherSpellingStaysAConflict() throws {
        let context = try ArchiveImportFixture.makeContext()
        context.insert(KnownHostRecord(
            hostname: "host.example", port: 22, keyFingerprint: "SHA256:trusted", keyType: "ssh-ed25519"
        ))
        try context.save()

        let url = try ArchiveImportFixture.writeArchive(knownHosts: [
            ArchiveImportFixture.knownHost(id: UUID(), hostname: "Host.Example", fingerprint: "SHA256:other")
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try TermexArchiveTransfer.importArchive(
            from: url, password: ArchiveImportFixture.password, into: context,
            secureStore: ArchiveImportMemoryStore().adapter
        )

        let hosts = try context.fetch(FetchDescriptor<KnownHostRecord>())
        XCTAssertEqual(hosts.map(\.hostname), ["host.example"])
        XCTAssertEqual(hosts.map(\.keyFingerprint), ["SHA256:trusted"])
        XCTAssertEqual(summary.plan.conflicts.count, 1)
    }

    // MARK: Finding 3: duplicate server ids plus a jump host do not trap at launch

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

    // MARK: Finding 4: the duplicate copy that carries the secret wins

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

    func testExportEmitsOneRecordPerKeyIDCarryingTheSecret() throws {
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

        XCTAssertEqual(summary.plan.duplicates.count, 0, "export repeats no id")
        let key = try XCTUnwrap(try target.fetch(FetchDescriptor<KeyRecord>()).first)
        XCTAssertEqual(key.name, "Copy B")
        XCTAssertEqual(targetStore.value(key.keychainID), "PRIVATE")
    }

    /// The exact-match fetch KnownHostsStore performs when connecting.
    private func connectLookup(hostname: String, port: Int, in context: ModelContext) throws -> [KnownHostRecord] {
        try context.fetch(FetchDescriptor<KnownHostRecord>(
            predicate: #Predicate { $0.hostname == hostname && $0.port == port }
        ))
    }
}
