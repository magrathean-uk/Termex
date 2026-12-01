import ConfigKit
import Foundation
import SSHCore
import SwiftData
import XCTest
@testable import Termex

@MainActor
final class ConnectionResolverAgentForwardingTests: XCTestCase {
    func testWildcardHostnameDoesNotTurnDisplayNamesIntoSavedAliases() async throws {
        let schema = Schema([ServerProfile.self, KeyRecord.self, CertificateRecord.self,
                             KnownHostRecord.self, Workplace.self, Snippet.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let context = ModelContext(container)
        let configURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            ConfigStore.clearBookmark()
            try? FileManager.default.removeItem(at: configURL)
        }
        try """
        Host display-target display-jump
          User alias-account
        Host display-*
          HostName wrong.example
        Host *.example
          Port 2222
        """.write(to: configURL, atomically: true, encoding: .utf8)
        try ConfigStore.saveBookmark(for: configURL)
        let gateway = ServerProfile(name: "display-jump", hostname: "jump.example", username: "jump", passwordKeychainID: "password")
        context.insert(gateway)
        try context.save()
        let store = AgentForwardingTestStore(keyID: "password", key: Data("password".utf8))
        let resolver = KeyMaterialResolver(secureStore: store.adapter) { _ in nil }
        let server = ServerProfile(name: "display-target", hostname: "target.example", username: "target", jumpHostID: gateway.id)
        let plan = try await ConnectionResolver.resolve(snapshot: ServerSnapshot(server: server), context: context,
            keyResolver: resolver, secureStore: store.adapter, passwordOverride: "password")
        XCTAssertEqual(plan.host.hostname, "target.example")
        XCTAssertEqual(plan.host.port, 2222)
        XCTAssertEqual(plan.host.username, "target")
        XCTAssertEqual(plan.proxyHops.first?.host.hostname, "jump.example")
        XCTAssertEqual(plan.proxyHops.first?.host.port, 2222)
        XCTAssertEqual(plan.proxyHops.first?.host.username, "jump")

        gateway.hostname = "127.0.0.1"
        gateway.port = 2223
        try context.save()
        server.hostname = "127.0.0.1"
        server.port = 2224
        let customPorts = try await ConnectionResolver.resolve(snapshot: ServerSnapshot(server: server), context: context,
            keyResolver: resolver, secureStore: store.adapter, passwordOverride: "password")
        XCTAssertEqual(customPorts.host.port, 2224)
        XCTAssertEqual(customPorts.proxyHops.first?.host.port, 2223)
    }

    func testSavedDestinationIsUsedWithUnrelatedSSHConfig() async throws {
        let schema = Schema([ServerProfile.self, KeyRecord.self, CertificateRecord.self,
                             KnownHostRecord.self, Workplace.self, Snippet.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let configURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            ConfigStore.clearBookmark()
            try? FileManager.default.removeItem(at: configURL)
        }
        try "Host other\n  HostName other.example\nHost My*\n  Port 2022\nHost *.example\n  Port 2222\n".write(
            to: configURL, atomically: true, encoding: .utf8
        )
        try ConfigStore.saveBookmark(for: configURL)
        let store = AgentForwardingTestStore(keyID: "unused", key: Data())
        let resolver = KeyMaterialResolver(secureStore: store.adapter) { _ in nil }
        let server = ServerProfile(name: "My server", hostname: "actual.example", username: "deploy")
        let plan = try await ConnectionResolver.resolve(
            snapshot: ServerSnapshot(server: server), context: ModelContext(container),
            keyResolver: resolver, secureStore: store.adapter, passwordOverride: "password"
        )
        XCTAssertEqual(plan.host.hostname, "actual.example")
        XCTAssertEqual(plan.host.port, 2222)
        XCTAssertEqual(plan.report.effectiveHost, "deploy@actual.example:2222")
        let unnamed = ServerProfile(name: "", hostname: "actual.example", username: "deploy")
        let unnamedPlan = try await ConnectionResolver.resolve(
            snapshot: ServerSnapshot(server: unnamed), context: ModelContext(container),
            keyResolver: resolver, secureStore: store.adapter, passwordOverride: "password"
        )
        XCTAssertEqual(unnamedPlan.host.hostname, "actual.example")
        XCTAssertEqual(unnamedPlan.host.port, 2222)
    }

    func testSavedAliasAndJumpUseTheSameResolvedEndpoint() async throws {
        let schema = Schema([ServerProfile.self, KeyRecord.self, CertificateRecord.self,
                             KnownHostRecord.self, Workplace.self, Snippet.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = ModelContext(container)
        let configURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            ConfigStore.clearBookmark()
            try? FileManager.default.removeItem(at: configURL)
        }
        try "Host alias\n  HostName alias.example\n  Port 2200\nHost *.example\n  Port 2222\n".write(
            to: configURL, atomically: true, encoding: .utf8
        )
        try ConfigStore.saveBookmark(for: configURL)
        let gateway = ServerProfile(
            name: "Gateway label", hostname: "gateway.example", username: "jump",
            passwordKeychainID: "jump-password"
        )
        context.insert(gateway)
        try context.save()
        let store = AgentForwardingTestStore(keyID: "jump-password", key: Data("password".utf8))
        let resolver = KeyMaterialResolver(secureStore: store.adapter) { _ in nil }
        let server = ServerProfile(name: "alias", hostname: "saved.example", username: "deploy", jumpHostID: gateway.id)
        let plan = try await ConnectionResolver.resolve(
            snapshot: ServerSnapshot(server: server), context: context, keyResolver: resolver,
            secureStore: store.adapter, passwordOverride: "password"
        )
        XCTAssertEqual(plan.host.hostname, "alias.example")
        XCTAssertEqual(plan.host.port, 2200)
        XCTAssertEqual(plan.report.effectiveHost, "deploy@alias.example:2200")
        XCTAssertEqual(plan.proxyHops.count, 1)
        XCTAssertEqual(plan.proxyHops.first?.host.hostname, "gateway.example")
        XCTAssertEqual(plan.proxyHops.first?.host.port, 2222)
        XCTAssertEqual(plan.report.proxySummary, "jump@gateway.example:2222")
    }

    func testForwardingPrecedenceControlsProviderAndKeyReads() async throws {
        // Password authentication deliberately excludes the agent-only key.
        // config: nil = no ssh_config, "" = matching Host block without ForwardAgent.
        let cases: [(String, Bool?, String?, Bool, Bool)] = [
            ("override on without config", true, nil, false, true),
            ("override off over config yes", false, "yes", true, false),
            ("override on over config no", true, "no", false, true),
            ("config yes over default off", nil, "yes", false, true),
            ("config no over default on", nil, "no", true, false),
            ("default on without config", nil, nil, true, true),
            ("default off without config", nil, nil, false, false),
            ("default on, host block silent", nil, "", true, true),
            ("default off, host block silent", nil, "", false, false)
        ]
        let schema = Schema([ServerProfile.self, KeyRecord.self, CertificateRecord.self,
                             KnownHostRecord.self, Workplace.self, Snippet.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = ModelContext(container)
        let keyID = "agent-only-" + UUID().uuidString
        context.insert(KeyRecord(name: "Agent key", keyType: "ssh-ed25519", keychainID: keyID))
        try context.save()
        let store = AgentForwardingTestStore(keyID: keyID, key: KeyGenerator.generateEd25519().privateKey)
        let resolver = KeyMaterialResolver(secureStore: store.adapter) { _ in nil }
        let configURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            ConfigStore.clearBookmark()
            try? FileManager.default.removeItem(at: configURL)
        }

        for (label, override, config, defaultValue, expected) in cases {
            ConfigStore.clearBookmark()
            if let config {
                let forwardLine = config.isEmpty ? "  Port 22\n" : "  ForwardAgent \(config)\n"
                try "Host test-forwarding\n\(forwardLine)".write(to: configURL, atomically: true, encoding: .utf8)
                try ConfigStore.saveBookmark(for: configURL)
            }
            store.resetReads()
            let server = ServerProfile(
                name: "test-forwarding", hostname: "test-forwarding", username: "user",
                identitiesOnly: true, agentForwardingOverride: override
            )
            let plan = try await ConnectionResolver.resolve(
                snapshot: ServerSnapshot(server: server), context: context, keyResolver: resolver,
                secureStore: store.adapter, passwordOverride: "password", agentForwardingDefault: defaultValue
            )
            XCTAssertEqual(plan.forwardAgent, expected, label)
            XCTAssertEqual(plan.agentProvider != nil, expected, label)
            XCTAssertEqual(store.readKey, expected, label)
        }
    }


}

@MainActor
final class SavedSSHOpenSSHPeerTests: XCTestCase {
    func testSavedRoutesConnectToDisposableOpenSSHPeers() async throws {
        let fixtureURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("tmp/termex-saved-route-peer.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixtureURL.path), "Disposable OpenSSH fixture is required")
        let fixture = try JSONDecoder().decode(SavedRoutePeerFixture.self, from: Data(contentsOf: fixtureURL))
        let schema = Schema([ServerProfile.self, KeyRecord.self, CertificateRecord.self,
                             KnownHostRecord.self, Workplace.self, Snippet.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let context = ModelContext(container)
        let configURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            ConfigStore.clearBookmark()
            try? FileManager.default.removeItem(at: configURL)
        }
        try """
        Host display-target display-jump
          User wrong-user
        Host display-*
          HostName 127.0.0.2
        """.write(to: configURL, atomically: true, encoding: .utf8)
        try ConfigStore.saveBookmark(for: configURL)
        let keyID = UUID().uuidString
        context.insert(KeyRecord(name: "fixture", keyType: "ssh-ed25519", keychainID: keyID))
        let preferred = try JSONEncoder().encode([keyID])
        let gateway = ServerProfile(name: "display-jump", hostname: "127.0.0.1", port: fixture.jumpPort,
            username: fixture.username, authModeRaw: AuthMode.key.rawValue, preferredKeyIDsData: preferred, identitiesOnly: true)
        context.insert(gateway)
        let target = ServerProfile(name: "display-target", hostname: "127.0.0.1", port: fixture.targetPort,
            username: fixture.username, authModeRaw: AuthMode.key.rawValue, preferredKeyIDsData: preferred, identitiesOnly: true)
        context.insert(KnownHostRecord(hostname: "127.0.0.1", port: fixture.targetPort, keyFingerprint: fixture.targetFingerprint, keyType: "ssh-ed25519"))
        context.insert(KnownHostRecord(hostname: "127.0.0.1", port: fixture.jumpPort, keyFingerprint: fixture.jumpFingerprint, keyType: "ssh-ed25519"))
        try context.save()
        let store = AgentForwardingTestStore(keyID: keyID, key: Data(fixture.clientKey.utf8))
        let resolver = KeyMaterialResolver(secureStore: store.adapter) { _ in nil }
        let direct = try await ConnectionResolver.resolve(snapshot: ServerSnapshot(server: target), context: context,
            keyResolver: resolver, secureStore: store.adapter)
        XCTAssertEqual(direct.report.effectiveHost, "\(fixture.username)@127.0.0.1:\(fixture.targetPort)")
        let client = SSHClient()
        addTeardownBlock { try? await client.shutdown() }
        await client.setHostKeyValidator(KnownHostsValidator(container: container))
        let marker = UUID().uuidString
        let first = try await client.executeCommand("printf '%s' '\(marker)'", on: direct.host, auth: direct.auth)
        XCTAssertEqual(first.exitStatus, 0)
        XCTAssertEqual(String(decoding: first.stdout, as: UTF8.self), marker)
        target.jumpHostID = gateway.id
        let jumped = try await ConnectionResolver.resolve(snapshot: ServerSnapshot(server: target), context: context,
            keyResolver: resolver, secureStore: store.adapter)
        XCTAssertEqual(jumped.report.proxySummary, "\(fixture.username)@127.0.0.1:\(fixture.jumpPort)")
        let second = try await client.executeCommand("printf '%s' '\(marker)'", on: jumped.host, auth: jumped.auth, proxyHops: jumped.proxyHops)
        XCTAssertEqual(second.exitStatus, 0)
        XCTAssertEqual(String(decoding: second.stdout, as: UTF8.self), marker)
        try await client.shutdown()

        let badContainer = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let badContext = ModelContext(badContainer)
        badContext.insert(KnownHostRecord(hostname: "127.0.0.1", port: fixture.targetPort,
            keyFingerprint: fixture.jumpFingerprint, keyType: "ssh-ed25519"))
        try badContext.save()
        let rejected = SSHClient()
        addTeardownBlock { try? await rejected.shutdown() }
        await rejected.setHostKeyValidator(KnownHostsValidator(container: badContainer))
        do {
            _ = try await rejected.executeCommand("printf must-not-run", on: direct.host, auth: direct.auth)
            XCTFail("A changed known host key must reject the connection")
        } catch {
            XCTAssertTrue(String(describing: error).contains("keyMismatch") || error.localizedDescription.contains("Host key mismatch"), "Unexpected rejection: \(error)")
        }
        try await rejected.shutdown()
        print("TERMEX_SAVED_ROUTES_OPENSSH_PASSED")
    }

}

private struct SavedRoutePeerFixture: Decodable {
    let username: String
    let jumpPort: Int
    let targetPort: Int
    let jumpFingerprint: String
    let targetFingerprint: String
    let clientKey: String
}

/// #33 check findings 3/4: with no IdentityFile directive, imported keys still match OpenSSH's
/// default identity names (hop and direct ordering), while identityFiles stays explicit-only.
@MainActor
final class ConnectionResolverDefaultIdentityTests: XCTestCase {
    private func records() -> [KeyRecord] {
        ["a-one", "a-two", "a-three", "a-four"].map {
            KeyRecord(name: $0, keyType: "ssh-ed25519", keychainID: "unrelated-" + $0)
        } + [KeyRecord(name: "id_ed25519", keyType: "ssh-ed25519", keychainID: "imported-id_ed25519")]
    }

    func testConfigOnlyHopWithoutIdentityFileSelectsImportedDefaultKey() {
        let hop = ResolvedHostConfig(hostAlias: "bastion", hostName: "bastion.example.com")
        XCTAssertTrue(hop.identityFiles.isEmpty)
        XCTAssertFalse(hop.identityFilesForKeyMatching.isEmpty)
        XCTAssertEqual(preferredKeyIDs(from: hop, records: records()), ["imported-id_ed25519"])
        XCTAssertEqual(unmatchedIdentityFilePaths(config: hop, records: records()), [])
    }

    func testDirectKeyAuthWithoutIdentityFilePrefersImportedDefaultKey() {
        let config = ResolvedHostConfig(hostAlias: "prod", hostName: "prod.example.com")
        let server = ServerProfile(name: "prod", hostname: "prod.example.com", username: "user", identitiesOnly: false)
        let ids = preferredKeyIDs(from: config, server: ServerSnapshot(server: server), records: records())
        XCTAssertEqual(ids, ["imported-id_ed25519"])
        let ordered = orderedKeyRecords(records: records(), identitiesOnly: false, preferredKeyIDs: ids)
        XCTAssertEqual(ordered.map(\.keychainID), ["imported-id_ed25519"])
    }
}

private final class AgentForwardingTestStore: @unchecked Sendable {
    private let lock = NSLock()
    private let keyID: String
    private let key: Data
    private var reads: [String] = []

    init(keyID: String, key: Data) {
        self.keyID = keyID
        self.key = key
    }

    var readKey: Bool {
        lock.lock()
        defer { lock.unlock() }
        return reads.contains(keyID)
    }

    func resetReads() {
        lock.lock()
        defer { lock.unlock() }
        reads.removeAll()
    }

    var adapter: SecureStoreAdapter {
        SecureStoreAdapter(
            read: { [self] id in
                lock.lock()
                defer { lock.unlock() }
                reads.append(id)
                return id == keyID ? key : nil
            },
            presenceStatus: { _ in .missing },
            save: { _, _ in }, saveSensitive: { _, _ in }, delete: { _ in }
        )
    }
}
