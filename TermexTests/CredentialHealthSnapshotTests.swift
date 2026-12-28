import Foundation
import SSHCore
import SwiftData
import XCTest
@testable import Termex

private final class LookupCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [String] = []

    func record(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        ids.append(id)
    }

    var all: [String] {
        lock.lock(); defer { lock.unlock() }
        return ids
    }
}

@MainActor
final class CredentialHealthSnapshotTests: XCTestCase {
    private func makeStore(
        counter: LookupCounter,
        missing: Set<String> = []
    ) -> SecureStoreAdapter {
        SecureStoreAdapter(
            read: { _ in nil },
            presenceStatus: { id in
                counter.record(id)
                return missing.contains(id) ? .missing : .present
            },
            save: { _, _ in },
            delete: { _ in }
        )
    }

    private func makeLibrary(serverCount: Int = 200, keyCount: Int = 50) -> ([ServerProfile], [KeyRecord]) {
        let keys = (0..<keyCount).map { index in
            KeyRecord(
                name: "Key \(index)",
                keyType: "ed25519",
                keychainID: "key-\(index)",
                passphraseKeychainID: "pass-\(index)"
            )
        }
        let servers = (0..<serverCount).map { index in
            ServerProfile(
                name: "Server \(index)",
                hostname: "h\(index).example.com",
                username: "u",
                passwordKeychainID: "pw-\(index)",
                preferredKeyIDsData: try? JSONEncoder().encode([
                    "key-\(index % keyCount)",
                    "key-\((index + 1) % keyCount)"
                ])
            )
        }
        return (servers, keys)
    }

    func testSnapshotLooksUpEachSecretIDAtMostOnce() {
        let (servers, keys) = makeLibrary()
        let counter = LookupCounter()
        let snapshot = CredentialHealth.snapshot(servers: servers, keys: keys, secureStore: makeStore(counter: counter))

        let lookups = counter.all
        XCTAssertEqual(Set(lookups).count, lookups.count, "a secret ID was looked up twice")
        // 200 passwords + 50 keys + 50 passphrases.
        XCTAssertEqual(lookups.count, 300)
        XCTAssertEqual(snapshot.presenceLookupCount, 300)
        XCTAssertEqual(snapshot.issueCount, 0)
    }

    func testSnapshotMatchesPerServerCheck() {
        let (servers, keys) = makeLibrary(serverCount: 20, keyCount: 5)
        let missing: Set<String> = ["pw-1", "key-2", "pass-3", "pw-7"]
        let store = makeStore(counter: LookupCounter(), missing: missing)
        let snapshot = CredentialHealth.snapshot(servers: servers, keys: keys, secureStore: store)
        for server in servers {
            XCTAssertEqual(
                snapshot.issue(for: server)?.summary,
                CredentialHealth.check(server: server, keys: keys, secureStore: store)?.summary
            )
        }
        XCTAssertGreaterThan(snapshot.issueCount, 0)
    }

    func testProgressTickDoesNoLookupsAndChangesRebuild() {
        var (servers, keys) = makeLibrary()
        let counter = LookupCounter()
        let healthStore = CredentialHealthStore(secureStore: makeStore(counter: counter, missing: ["pw-0"]))

        healthStore.refresh(servers: servers, keys: keys)
        XCTAssertEqual(counter.all.count, 300)
        XCTAssertEqual(healthStore.issueCount, 1)
        XCTAssertEqual(healthStore.summary(for: servers[0]), "Password missing on this device")

        // A progress tick re-renders with unchanged inputs.
        for _ in 0..<20 { healthStore.refresh(servers: servers, keys: keys) }
        XCTAssertEqual(counter.all.count, 300)
        XCTAssertEqual(healthStore.rebuildCount, 1)

        // Key removal changes inputs: rows and total refresh together.
        keys.removeAll { $0.keychainID == "key-5" }
        healthStore.refresh(servers: servers, keys: keys)
        XCTAssertEqual(healthStore.rebuildCount, 2)

        // A secure-store change (import, repair, sync) rebuilds with same inputs.
        healthStore.invalidate()
        healthStore.refresh(servers: servers, keys: keys)
        XCTAssertEqual(healthStore.rebuildCount, 3)
        servers.removeAll()
        healthStore.refresh(servers: servers, keys: keys)
        XCTAssertEqual(healthStore.issueCount, 0)
    }

    func testAReplacedServerObjectKeepsItsWarning() {
        let id = UUID()
        let make = { (password: String) in
            ServerProfile(id: id, name: "S", hostname: "s.example.com", username: "u", passwordKeychainID: password)
        }
        let old = [make("pw-a"), make("pw-b")]
        let new = [make("pw-a"), make("pw-b")]
        let counter = LookupCounter()
        let healthStore = CredentialHealthStore(secureStore: makeStore(counter: counter, missing: ["pw-a", "pw-b"]))
        healthStore.refresh(servers: old, keys: [])
        XCTAssertNotEqual(
            CredentialHealthInputs(servers: old, keys: []), CredentialHealthInputs(servers: new, keys: []),
            "the dashboard would not ask for a refresh"
        )

        // The query returns other objects with the same fields. Both share an ID and keep their own row.
        healthStore.refresh(servers: new, keys: [])
        XCTAssertEqual(healthStore.issueCount, 2)
        XCTAssertEqual(new.map(healthStore.summary(for:)), Array(repeating: "Password missing on this device", count: 2))
        XCTAssertEqual(healthStore.rebuildCount, 2)
        XCTAssertEqual(counter.all, ["pw-a", "pw-b", "pw-a", "pw-b"])

        // The same objects again are no change.
        healthStore.refresh(servers: new, keys: [])
        XCTAssertEqual(healthStore.rebuildCount, 2)
        withExtendedLifetime(old) {}
    }

    func testDuplicateKeychainIDsKeepFirstRecordAndDoNotTrap() {
        let first = KeyRecord(name: "A", keyType: "ed25519", keychainID: "dup", passphraseKeychainID: "pass-a")
        let second = KeyRecord(name: "B", keyType: "ed25519", keychainID: "dup", passphraseKeychainID: "pass-b")
        let server = ServerProfile(
            name: "S",
            hostname: "s.example.com",
            username: "u",
            preferredKeyIDsData: try? JSONEncoder().encode(["dup"])
        )
        let store = makeStore(counter: LookupCounter(), missing: ["pass-a"])
        let snapshot = CredentialHealth.snapshot(servers: [server], keys: [first, second], secureStore: store)
        XCTAssertEqual(snapshot.issue(for: server)?.summary, "Saved passphrase missing on this device")
    }

    func testDuplicateServerIDsEachKeepTheirOwnIssue() {
        let id = UUID()
        let a = ServerProfile(id: id, name: "A", hostname: "a", username: "u", passwordKeychainID: "pw-a")
        let b = ServerProfile(id: id, name: "B", hostname: "b", username: "u", passwordKeychainID: "pw-b")
        let store = makeStore(counter: LookupCounter(), missing: ["pw-a", "pw-b"])
        let snapshot = CredentialHealth.snapshot(servers: [a, b], keys: [], secureStore: store)
        XCTAssertEqual(snapshot.issueCount, 2)
        XCTAssertNotNil(snapshot.issue(for: a))
        XCTAssertNotNil(snapshot.issue(for: b))
    }

    func testRegistryReportsTheRunningTransferOfAnEngine() throws {
        let context = try ArchiveImportFixture.makeContext()
        let serverID = UUID().uuidString
        let record = TransferRecord(
            serverID: serverID, kind: .upload, localPath: "/tmp/one.txt", remotePath: "/remote/one.txt", bytesTotal: 10
        )
        // Paused, so that the engine loads the record without starting it.
        record.state = .paused
        context.insert(record)
        try context.save()
        let registry = TransferEngineRegistry()
        let engine = registry.engine(
            forServerID: serverID,
            host: SSHHost(hostname: "host.example", username: "deploy"),
            auth: .none,
            modelContext: context
        )
        defer { engine.testTearDown() }
        XCTAssertTrue(registry.runningTransfers.isEmpty)
        XCTAssertFalse(registry.hasUnfinishedTransfers)

        record.state = .running
        XCTAssertEqual(registry.runningTransfers.map(\.id), [record.id])
        XCTAssertTrue(registry.hasUnfinishedTransfers)
    }
}
