import AgentKit
import ConfigKit
import Foundation
import Security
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
        // The name finds the block, but the saved host name decides where the password goes.
        XCTAssertEqual(plan.host.hostname, "saved.example")
        XCTAssertEqual(plan.host.port, 2200)
        XCTAssertEqual(plan.report.effectiveHost, "deploy@saved.example:2200")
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

/// Which credentials and which route a connection takes when an SSH config is imported.
@MainActor
final class ConnectionResolverConfigTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        KeyUnlockCache.shared.clearAll()
    }

    override func tearDown() async throws {
        ConfigStore.clearBookmark()
        KeyUnlockCache.shared.clearAll()
        try await super.tearDown()
    }

    func testIdentityFileChoosesKeysButTheSavedModeDecidesHowToLogIn() async throws {
        try importConfig("Host *\n  IdentityFile ~/.ssh/work\n")
        let context = try makeContext(keyNames: ["other", "work"])
        let secrets = ["pw": Data("saved".utf8), "work": usableKey(), "other": usableKey()]

        let password = try await resolve(makeServer(mode: .password), in: context, secrets: secrets)
        XCTAssertEqual(offer(password.auth), "password saved")

        let automatic = try await resolve(makeServer(mode: .auto), in: context, secrets: secrets)
        XCTAssertEqual(offer(automatic.auth), "1 key, then password saved")

        let key = try await resolve(makeServer(mode: .key), in: context, secrets: secrets)
        XCTAssertEqual(offer(key.auth), "1 key")

        let withoutPassword = makeServer(mode: .password)
        withoutPassword.passwordKeychainID = nil
        let named = try await resolve(withoutPassword, in: context, secrets: secrets)
        XCTAssertEqual(offer(named.auth), "1 key")
    }

    func testMissingIdentityFileLeavesThePasswordAndIsReported() async throws {
        try importConfig("Host *\n  IdentityFile ~/.ssh/not-imported\n")
        let plan = try await resolve(
            makeServer(mode: .auto), in: makeContext(), secrets: ["pw": Data("saved".utf8)]
        )

        XCTAssertEqual(offer(plan.auth), "password saved")
        XCTAssertEqual(plan.readFailures.map(\.displayName), ["not-imported"])
        XCTAssertTrue(plan.report.authSummary.contains("not-imported"), plan.report.authSummary)
    }

    func testPasswordServerWithoutPasswordOffersNoUnrelatedKey() async throws {
        try importConfig("Host *\n  IdentityFile ~/.ssh/not-imported\n")
        let server = makeServer(mode: .password)
        server.passwordKeychainID = nil
        do {
            _ = try await resolve(
                server, in: makeContext(keyNames: ["other"]), secrets: ["other": usableKey()]
            )
            XCTFail("A stored key that nothing links to the server must not be offered")
        } catch AuthResolutionError.missingPassword {
        }
    }

    // `resolve` fails the test when a passphrase is requested.
    func testPasswordServerUnlocksNoKeyButTheAgentKeepsSavedPassphrases() async throws {
        let context = try makeContext()
        context.insert(KeyRecord(
            name: "locked", keyType: "ssh-ed25519", keychainID: "locked", passphraseKeychainID: "locked-passphrase"
        ))
        try context.save()
        let server = makeServer(mode: .password)
        server.agentForwardingOverride = true
        let plan = try await resolve(server, in: context, secrets: [
            "pw": Data("saved".utf8),
            "locked": Data(ThrowawayKeyFixtures.encryptedEd25519FixturePass.utf8),
            "locked-passphrase": Data("fixture-pass".utf8)
        ])

        XCTAssertEqual(offer(plan.auth), "password saved")
        XCTAssertNotNil(plan.agentProvider, "The agent reads the saved passphrase itself")

        server.agentForwardingOverride = false
        let locked = try makeContext(keyNames: ["locked"])
        let withoutPassphrase = try await resolve(server, in: locked, secrets: [
            "pw": Data("saved".utf8),
            "locked": Data(ThrowawayKeyFixtures.encryptedEd25519FixturePass.utf8)
        ])
        XCTAssertEqual(offer(withoutPassphrase.auth), "password saved")
    }

    func testTypedPasswordIsSentAloneExceptInAuto() async throws {
        try importConfig("Host *\n  IdentityFile ~/.ssh/work\n")
        let context = try makeContext(keyNames: ["work"])
        for mode in AuthMode.allCases {
            let plan = try await resolve(
                makeServer(mode: mode), in: context,
                secrets: ["pw": Data("saved".utf8), "work": usableKey()], typedPassword: "typed"
            )
            // A server can ask for a key and a password together, so Auto offers both.
            let expected = mode == .auto ? "1 key, then password typed" : "password typed"
            XCTAssertEqual(offer(plan.auth), expected, mode.rawValue)
        }
    }

    func testSavedJumpHostIsUsedOnceAndWinsOverTheConfig() async throws {
        try importConfig("""
        Host target
          HostName target.example
          ProxyJump bastion,inner
        Host bastion
          HostName Bastion.example
        Host inner
          HostName inner.example
          User inner-user
        """)
        let bastion = ServerProfile(
            name: "Office", hostname: "bastion.example", username: "ops", passwordKeychainID: "bastion-pw"
        )
        let inner = ServerProfile(
            name: "Inner", hostname: "inner.example", username: "inner-user", passwordKeychainID: "inner-pw"
        )
        let other = ServerProfile(
            name: "Other", hostname: "other.example", username: "other", passwordKeychainID: "other-pw"
        )
        let context = try makeContext(servers: [bastion, inner, other])
        let secrets = [
            "pw": Data("saved".utf8), "bastion-pw": Data("bastion".utf8),
            "inner-pw": Data("inner".utf8), "other-pw": Data("other".utf8)
        ]
        let target = makeServer(mode: .password)

        // The import saves the first ProxyJump host only; a config used without it takes the same route.
        for jumpHostID in [bastion.id, nil] {
            target.jumpHostID = jumpHostID
            let plan = try await resolve(target, in: context, secrets: secrets)
            XCTAssertEqual(plan.proxyHops.map(\.host.username), ["ops", "inner-user"])
            XCTAssertEqual(plan.proxyHops.map { $0.host.hostname.lowercased() }, ["bastion.example", "inner.example"])
            XCTAssertEqual(plan.proxyHops.map { offer($0.authentication) }, ["password bastion", "password inner"])
        }

        target.jumpHostID = other.id
        let chosen = try await resolve(target, in: context, secrets: secrets)
        XCTAssertEqual(chosen.report.proxySummary, "other@other.example:22")
        XCTAssertEqual(chosen.proxyHops.map { offer($0.authentication) }, ["password other"])
    }

    func testFirstProxyJumpHostIsReachedThroughItsOwnJumpHost() async throws {
        try importConfig("""
        Host target
          HostName target.example
          ProxyJump middle,last
        Host middle
          HostName middle.example
          ProxyJump outer
        Host outer
          HostName outer.example
        Host last
          HostName last.example
          ProxyJump elsewhere
        Host *
          User jump
          IdentityFile ~/.ssh/work
        """)
        let plan = try await resolve(
            makeServer(mode: .password), in: makeContext(keyNames: ["work"]),
            secrets: ["pw": Data("saved".utf8), "work": usableKey()]
        )
        XCTAssertEqual(
            plan.report.proxySummary,
            "jump@outer.example:22 -> jump@middle.example:22 -> jump@last.example:22"
        )
    }

    func testBastionNamedForEveryHostIsNotItsOwnJumpHost() async throws {
        try importConfig("""
        Host bastion
          HostName bastion.example
          User jump
        Host *
          ProxyJump bastion
          IdentityFile ~/.ssh/work
        """)
        let context = try makeContext(keyNames: ["work"])
        let secrets = ["pw": Data("saved".utf8), "work": usableKey()]
        let target = try await resolve(makeServer(mode: .password), in: context, secrets: secrets)
        XCTAssertEqual(target.report.proxySummary, "jump@bastion.example:22")

        let bastion = makeServer(mode: .password, name: "bastion")
        let direct = try await resolve(bastion, in: context, secrets: secrets)
        XCTAssertEqual(direct.report.proxySummary, "Direct")
    }

    func testProxyJumpLoopStopsTheConnection() async throws {
        try importConfig("""
        Host target
          HostName target.example
          ProxyJump first
        Host first
          ProxyJump second
        Host second
          ProxyJump first
        Host *
          IdentityFile ~/.ssh/work
        """)
        do {
            _ = try await resolve(
                makeServer(mode: .password), in: makeContext(keyNames: ["work"]),
                secrets: ["pw": Data("saved".utf8), "work": usableKey()]
            )
            XCTFail("Expected a jump host cycle")
        } catch AuthResolutionError.jumpHostCycle(_) {
        }
    }

    func testProxyCommandStopsTheConnectionUnlessAJumpHostIsSaved() async throws {
        try importConfig("""
        Host target
          HostName target.example
          ProxyCommand tunnel-client %h
        Host gateway
          HostName gateway.example
          ProxyCommand tunnel-client %h
        """)
        let bastion = ServerProfile(
            name: "Office", hostname: "bastion.example", username: "ops", passwordKeychainID: "pw"
        )
        let gateway = ServerProfile(
            name: "gateway", hostname: "gateway.example", username: "ops", passwordKeychainID: "pw"
        )
        let context = try makeContext(servers: [bastion, gateway])
        let secrets = ["pw": Data("saved".utf8)]
        let target = makeServer(mode: .password)

        for jumpHostID in [nil, gateway.id] {
            target.jumpHostID = jumpHostID
            do {
                _ = try await resolve(target, in: context, secrets: secrets)
                XCTFail("A host behind ProxyCommand must not be contacted directly")
            } catch let error as SSHConfigError {
                XCTAssertTrue(error.localizedDescription.contains("ProxyCommand"), error.localizedDescription)
            }
        }

        target.jumpHostID = bastion.id
        let plan = try await resolve(target, in: context, secrets: secrets)
        XCTAssertEqual(plan.report.proxySummary, "ops@bastion.example:22")
    }

    func testProxyJumpInAMatchBlockStopsTheConnectionUnlessAJumpHostIsSaved() async throws {
        try importConfig("""
        Host bastion
          HostName bastion.example
        Match host *.example
          ProxyJump bastion
        """)
        let bastion = ServerProfile(
            name: "Office", hostname: "bastion.example", username: "ops", passwordKeychainID: "pw"
        )
        let context = try makeContext(servers: [bastion])
        let secrets = ["pw": Data("saved".utf8)]
        let target = makeServer(mode: .password)
        do {
            _ = try await resolve(target, in: context, secrets: secrets)
            XCTFail("A host behind a jump host must not be contacted directly")
        } catch is SSHConfigError {
        }

        // The block names the bastion too, which must stay usable as the saved jump host.
        target.jumpHostID = bastion.id
        let plan = try await resolve(target, in: context, secrets: secrets)
        XCTAssertEqual(plan.report.proxySummary, "ops@bastion.example:22")
    }

    func testSavedHostPortAndUserWinOverTheConfig() async throws {
        try importConfig("""
        Host target jump
          HostName redirected.example
          User config-user
          Port 2200
        Host address-alias
          HostName real.example
          User config-user
          Port 2200
        """)
        let jump = ServerProfile(
            name: "jump", hostname: "jump.example", port: 2022, username: "ops", passwordKeychainID: "pw"
        )
        let context = try makeContext(servers: [jump])
        let secrets = ["pw": Data("saved".utf8)]
        let server = makeServer(mode: .password)
        server.port = 2222
        server.jumpHostID = jump.id
        let plan = try await resolve(server, in: context, secrets: secrets)
        XCTAssertEqual(plan.report.effectiveHost, "deploy@target.example:2222")
        XCTAssertEqual(plan.report.proxySummary, "ops@jump.example:2022")

        // An alias saved as the host name still needs its address, and 22 leaves the port open.
        let alias = ServerProfile(
            name: "Anything", hostname: "address-alias", username: "deploy", passwordKeychainID: "pw"
        )
        let resolved = try await resolve(alias, in: context, secrets: secrets)
        XCTAssertEqual(resolved.report.effectiveHost, "deploy@real.example:2200")
        XCTAssertTrue(
            resolved.report.configSummary.contains("Port from the SSH config: 2200"), resolved.report.configSummary
        )
    }

    func testTypedPasswordReachesOnlyTheLoginThatAskedForIt() async throws {
        let outer = ServerProfile(
            name: "Outer", hostname: "outer.example", username: "ops", passwordKeychainID: "outer-pw"
        )
        let inner = ServerProfile(
            name: "Inner", hostname: "inner.example", username: "ops", passwordKeychainID: "inner-pw",
            jumpHostID: outer.id
        )
        let context = try makeContext(servers: [outer, inner])
        let secrets = [
            "pw": Data("saved".utf8), "outer-pw": Data("outer".utf8), "inner-pw": Data("inner".utf8)
        ]
        let target = makeServer(mode: .password)
        target.jumpHostID = inner.id

        var typed = TypedPasswords()
        typed.set(" typed ", for: JumpHostLogin(hostname: "INNER.example", port: 22, username: "ops"))
        XCTAssertNil(typed.destination)
        let forJumpHost = try await resolve(
            target, in: context, secrets: secrets, jumpHostPasswords: typed.jumpHosts
        )
        XCTAssertEqual(offer(forJumpHost.auth), "password saved")
        XCTAssertEqual(
            forJumpHost.proxyHops.map { offer($0.authentication) }, ["password outer", "password  typed "]
        )

        let forTarget = try await resolve(target, in: context, secrets: secrets, typedPassword: "typed ")
        XCTAssertEqual(offer(forTarget.auth), "password typed ")
        XCTAssertEqual(
            forTarget.proxyHops.map { offer($0.authentication) }, ["password outer", "password inner"]
        )
    }

    func testSSHFPCheckReachesTheJumpHosts() async throws {
        let original = AppSettings.shared.defaultSSHFPCheck
        defer { AppSettings.shared.defaultSSHFPCheck = original }
        try importConfig("""
        Host target
          HostName target.example
          ProxyJump first,config-only
        Host first
          HostName first.example
        Host config-only
          HostName last.example
          User jump
          IdentityFile ~/.ssh/work
        """)
        let first = ServerProfile(
            name: "first", hostname: "first.example", username: "ops", passwordKeychainID: "pw",
            sshfpCheckOverride: true
        )
        let context = try makeContext(servers: [first], keyNames: ["work"])
        let secrets = ["pw": Data("saved".utf8), "work": usableKey()]
        let target = makeServer(mode: .password)

        for jumpHostID in [first.id, nil] {
            target.jumpHostID = jumpHostID
            AppSettings.shared.defaultSSHFPCheck = false
            let own = try await resolve(target, in: context, secrets: secrets)
            XCTAssertEqual(own.proxyHops.map(\.host.sshfpCheck), [true, false])
            AppSettings.shared.defaultSSHFPCheck = true
            let byDefault = try await resolve(target, in: context, secrets: secrets)
            XCTAssertEqual(byDefault.proxyHops.map(\.host.sshfpCheck), [true, true])
        }
    }

    func testKeyNamedAfterItsFolderIsPreferredAndAMereFileNameIsReported() async throws {
        try importConfig("Host *\n  IdentityFile ~/.ssh/acme/id_ed25519\n")
        let secrets = ["id_ed25519": usableKey(), "acme/id_ed25519": usableKey()]
        let server = makeServer(mode: .key)

        let guessed = try await resolve(server, in: makeContext(keyNames: ["id_ed25519"]), secrets: secrets)
        XCTAssertTrue(guessed.report.authSummary.contains("because of its file name only"), guessed.report.authSummary)

        let config = try XCTUnwrap(resolveConfig(for: ServerSnapshot(server: server)))
        let records = ["id_ed25519", "acme/id_ed25519"].map {
            KeyRecord(name: $0, keyType: "ssh-ed25519", keychainID: $0)
        }
        XCTAssertEqual(matchingImportedKeyIDs(for: config, records: records), ["acme/id_ed25519"])
        let named = try await resolve(
            server, in: makeContext(keyNames: ["id_ed25519", "acme/id_ed25519"]), secrets: secrets
        )
        XCTAssertFalse(named.report.authSummary.contains("file name only"), named.report.authSummary)
    }

    func testChosenCertificateWithoutItsKeyIsReported() async throws {
        let context = try makeContext(keyNames: ["work"])
        let certificate = CertificateRecord(
            name: "Office certificate", certType: "ssh-ed25519-cert-v01@openssh.com", publicKeyData: Data([1])
        )
        context.insert(certificate)
        try context.save()
        let server = makeServer(mode: .key)
        server.preferredCertificateIDs = [certificate.id]
        let plan = try await resolve(server, in: context, secrets: ["work": usableKey()])
        XCTAssertTrue(plan.report.authSummary.contains("Office certificate"), plan.report.authSummary)
    }

    func testForwardedAgentStopsUsingAKeyWhenItsPassphraseHasExpired() async throws {
        let secrets = ["locked": Data(ThrowawayKeyFixtures.encryptedEd25519FixturePass.utf8)]
        let context = try makeContext(keyNames: ["locked"])
        let server = makeServer(mode: .password)
        server.agentForwardingOverride = true
        let withPassword = secrets.merging(["pw": Data("saved".utf8)]) { first, _ in first }

        let locked = try await resolve(server, in: context, secrets: withPassword)
        XCTAssertNil(locked.agentProvider)
        XCTAssertTrue(locked.report.authSummary.contains("Not forwarded: locked"), locked.report.authSummary)

        KeyUnlockCache.shared.storePassphrase("fixture-pass", for: "locked")
        let plan = try await resolve(server, in: context, secrets: withPassword)
        let agent = try XCTUnwrap(plan.agentProvider)
        let identities = try await agent.listIdentities()
        let identity = try XCTUnwrap(identities.first)
        let signature = try await agent.sign(publicKey: identity.publicKey, data: Data("data".utf8), flags: 0)
        XCTAssertFalse(signature.isEmpty)

        KeyUnlockCache.shared.clear(id: "locked")
        let remaining = try await agent.listIdentities()
        XCTAssertTrue(remaining.isEmpty)
        do {
            _ = try await agent.sign(publicKey: identity.publicKey, data: Data("data".utf8), flags: 0)
            XCTFail("The passphrase is no longer available")
        } catch is AgentProviderError {
        }
    }

    func testForwardedAgentLeavesOutExpiredCertificates() throws {
        let expired = CertificateRecord(
            name: "old", certType: "ssh-ed25519-cert-v01@openssh.com", publicKeyData: Data([1]),
            validBefore: Date(timeIntervalSinceNow: -60)
        )
        let valid = CertificateRecord(
            name: "new", certType: "ssh-ed25519-cert-v01@openssh.com", publicKeyData: Data([2]),
            validBefore: Date(timeIntervalSinceNow: 3600)
        )
        let key = KeyRecord(name: "work", keyType: "ssh-ed25519", keychainID: "work")
        key.certificateIDs = [expired.id, valid.id]
        let entries = buildAgentEntries(
            records: [key],
            certificateLookup: [expired.id: expired, valid.id: valid],
            passphraseLookup: [:],
            secureStore: secureStore(["work": usableKey()])
        )
        XCTAssertEqual(entries.map(\.comment), ["work", "new"])
    }

    func testJumpHostWithoutAPasswordIsNamedAndAsksForNoneOfTheDestination() async throws {
        try importConfig("Host target\n  HostName target.example\n  ProxyJump office\n")
        let bastion = ServerProfile(name: "office", hostname: "bastion.example", username: "ops", passwordKeychainID: nil)
        bastion.authModeRaw = AuthMode.password.rawValue
        let context = try makeContext(servers: [bastion])
        let target = makeServer(mode: .password)

        for jumpHostID in [bastion.id, nil] {
            target.jumpHostID = jumpHostID
            do {
                _ = try await resolve(target, in: context, secrets: ["pw": Data("saved".utf8)], typedPassword: "typed")
                XCTFail("The jump host has no password")
            } catch let error as JumpHostCredentialsError {
                guard case .missingPassword = error.reason else {
                    return XCTFail("\(error)")
                }
                XCTAssertEqual(error.name, "office")
                XCTAssertEqual(error.login, JumpHostLogin(SSHHost(hostname: "bastion.example", username: "ops")))
            }
        }
    }

    func testLoginTokensInIdentityFileUseTheSavedServer() throws {
        try importConfig("Host target\n  HostName target.example\n  IdentityFile ~/.ssh/%r_%p\n")
        let config = try XCTUnwrap(resolveConfig(for: ServerSnapshot(server: makeServer(mode: .key))))
        XCTAssertEqual(config.identityFiles.map { URL(fileURLWithPath: $0).lastPathComponent }, ["deploy_22"])
    }

    func testEscapedPercentIsNoLoginTokenWhenTheConfigSetsTheLogin() throws {
        let server = ServerSnapshot(server: makeServer(mode: .key))
        try importConfig("""
        Host target
          HostName target.example
          User config-user
          Port 2222
          IdentityFile ~/.ssh/100%%r_key
          IdentityFile ~/.ssh/100%%p_%r_%p
        """)
        let both = try XCTUnwrap(resolveConfig(for: server))
        XCTAssertEqual(
            both.identityFiles.map { URL(fileURLWithPath: $0).lastPathComponent },
            ["100%r_key", "100%p_config-user_2222"]
        )

        // The port still comes from the saved server when the config sets only the user.
        try importConfig("""
        Host target
          HostName target.example
          User config-user
          IdentityFile ~/.ssh/100%%r_%p
        """)
        let userOnly = try XCTUnwrap(resolveConfig(for: server))
        XCTAssertEqual(
            userOnly.identityFiles.map { URL(fileURLWithPath: $0).lastPathComponent },
            ["100%r_22"]
        )
    }

    func testUnsupportedCipherIsNotReportedAsAWrongPassphrase() async {
        let key = encryptedKeyFile(cipher: "aes256-cbc")
        let resolver = KeyMaterialResolver(secureStore: secureStore(["old": key])) { _ in "right-passphrase" }
        let result = await resolver.loadKeyMaterials(
            records: [KeyRecord(name: "old", keyType: "ssh-ed25519", keychainID: "old")],
            certificateLookup: [:],
            identitiesOnly: false,
            preferredKeyIDs: [],
            preferredCertificateIDs: []
        )
        XCTAssertTrue(result.materials.isEmpty)
        XCTAssertTrue(result.unlockFailures.isEmpty)
        XCTAssertEqual(result.readFailures.map(\.reason), ["its cipher is not supported"])
    }

    func testEmptyPassphraseDoesNotStayInTheUnlockCache() async {
        let id = "empty-passphrase-key"
        defer { KeyUnlockCache.shared.clear(id: id) }
        let key = Data(ThrowawayKeyFixtures.encryptedEd25519FixturePass.utf8)
        let resolver = KeyMaterialResolver(secureStore: secureStore([id: key])) { prompt in
            // The prompt stores what was typed before anything checks it.
            KeyUnlockCache.shared.storePassphrase("", for: prompt.keychainID)
            return ""
        }
        let result = await resolver.loadKeyMaterials(
            records: [KeyRecord(name: "locked", keyType: "ssh-ed25519", keychainID: id)],
            certificateLookup: [:],
            identitiesOnly: false,
            preferredKeyIDs: [],
            preferredCertificateIDs: []
        )
        XCTAssertTrue(result.materials.isEmpty)
        XCTAssertEqual(result.unlockFailures.count, 1)
        XCTAssertNil(KeyUnlockCache.shared.allPassphrases()[id])
    }

    func testWrongSavedPassphraseLeadsToThePrompt() async {
        let id = "wrong-passphrase-key"
        defer { KeyUnlockCache.shared.clear(id: id) }
        let store = secureStore([
            id: Data(ThrowawayKeyFixtures.encryptedEd25519FixturePass.utf8),
            "passphrase": Data("wrong".utf8),
        ])
        let key = KeyRecord(name: "locked", keyType: "ssh-ed25519", keychainID: id, passphraseKeychainID: "passphrase")

        for (typed, materials, unlockFailures) in [("fixture-pass", 1, 0), ("also wrong", 0, 1)] {
            let result = await KeyMaterialResolver(secureStore: store) { _ in typed }.loadKeyMaterials(
                records: [key],
                certificateLookup: [:],
                identitiesOnly: false,
                preferredKeyIDs: [],
                preferredCertificateIDs: []
            )
            XCTAssertEqual(result.materials.count, materials, typed)
            XCTAssertEqual(result.unlockFailures.count, unlockFailures, typed)
            XCTAssertEqual(result.readFailures.isEmpty, materials == 1, typed)
        }
    }

    func testLockedDeviceIsNotReportedAsAMissingPasswordOrKey() async throws {
        let context = try makeContext(keyNames: ["work"])
        for mode in [AuthMode.password, .key, .auto] {
            let server = makeServer(mode: mode)
            server.preferredKeyIDs = ["work"]
            do {
                _ = try await resolve(server, in: context, secrets: [:], isLocked: true)
                XCTFail("Nothing can be read")
            } catch let error as SecretUnavailableError {
                XCTAssertTrue(error.message.contains("while the device is locked"), error.message)
            }
        }

        // As a jump host, the message names it.
        let jumpHost = makeServer(mode: .password, name: "bastion")
        jumpHost.passwordKeychainID = "jump-pw"
        let target = makeServer(mode: .password)
        target.jumpHostID = jumpHost.id
        do {
            _ = try await resolve(
                target, in: makeContext(servers: [jumpHost]), secrets: ["pw": Data("saved".utf8)], isLocked: true
            )
            XCTFail("The jump host's password cannot be read")
        } catch let error as SecretUnavailableError {
            XCTAssertTrue(error.message.contains("bastion.example"), error.message)
        }
    }

    func testUnreadablePasswordDoesNotStopAKeyLogin() async throws {
        let server = makeServer(mode: .auto)
        server.preferredKeyIDs = ["work"]
        let plan = try await resolve(
            server, in: makeContext(keyNames: ["work"]), secrets: ["work": usableKey()], isLocked: true
        )
        XCTAssertEqual(offer(plan.auth), "1 key")
        XCTAssertTrue(plan.report.authSummary.contains("saved password"), plan.report.authSummary)
    }

    // `resolve` fails the test when a passphrase is requested.
    func testUnreadablePassphraseIsNotAskedForAgain() async throws {
        let context = try makeContext()
        context.insert(KeyRecord(
            name: "locked", keyType: "ssh-ed25519", keychainID: "locked", passphraseKeychainID: "locked-passphrase"
        ))
        try context.save()
        let server = makeServer(mode: .key)
        server.preferredKeyIDs = ["locked"]
        do {
            _ = try await resolve(
                server, in: context,
                secrets: ["locked": Data(ThrowawayKeyFixtures.encryptedEd25519FixturePass.utf8)], isLocked: true
            )
            XCTFail("The passphrase cannot be read")
        } catch let error as SecretUnavailableError {
            XCTAssertTrue(error.message.contains("saved passphrase"), error.message)
        }
    }

    func testConfigCanRuleOutPasswordsOrKeysInAuto() async throws {
        let context = try makeContext(keyNames: ["work"])
        let secrets = ["pw": Data("saved".utf8), "work": usableKey()]
        let server = makeServer(mode: .auto)
        server.preferredKeyIDs = ["work"]

        try importConfig("Host *\n  PasswordAuthentication no\n")
        let keyOnly = try await resolve(server, in: context, secrets: secrets)
        XCTAssertEqual(offer(keyOnly.auth), "1 key")
        let typed = try await resolve(server, in: context, secrets: secrets, typedPassword: "typed")
        XCTAssertEqual(offer(typed.auth), "1 key, then password typed")

        try importConfig("Host *\n  PubkeyAuthentication no\n")
        let passwordOnly = try await resolve(server, in: context, secrets: secrets)
        XCTAssertEqual(offer(passwordOnly.auth), "password saved")

        // The mode saved with the server wins over the config.
        let keyMode = makeServer(mode: .key)
        keyMode.preferredKeyIDs = ["work"]
        let ownMode = try await resolve(keyMode, in: context, secrets: secrets)
        XCTAssertEqual(offer(ownMode.auth), "1 key")
    }

    func testKeepAliveOfTheConfigIsUsedUnlessTheServerHasItsOwn() async throws {
        try importConfig("Host *\n  ServerAliveInterval 45\n")
        let context = try makeContext()
        let secrets = ["pw": Data("saved".utf8)]
        let server = makeServer(mode: .password)

        let fromConfig = try await resolve(server, in: context, secrets: secrets)
        XCTAssertEqual(fromConfig.keepAliveInterval, 45)
        XCTAssertEqual(fromConfig.report.keepAliveSummary, "Every 45s")

        server.keepAliveIntervalOverride = 20
        let own = try await resolve(server, in: context, secrets: secrets)
        XCTAssertEqual(own.keepAliveInterval, 20)
    }

    private func importConfig(_ text: String) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try text.write(to: url, atomically: true, encoding: .utf8)
        try ConfigStore.saveBookmark(for: url)
    }

    private func makeServer(mode: AuthMode, name: String = "target") -> ServerProfile {
        ServerProfile(
            name: name, hostname: "\(name).example", username: "deploy",
            passwordKeychainID: "pw", authModeRaw: mode.rawValue
        )
    }

    private func makeContext(servers: [ServerProfile] = [], keyNames: [String] = []) throws -> ModelContext {
        let schema = Schema([ServerProfile.self, KeyRecord.self, CertificateRecord.self,
                             KnownHostRecord.self, Workplace.self, Snippet.self])
        let context = ModelContext(try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ]))
        for server in servers {
            context.insert(server)
        }
        for name in keyNames {
            context.insert(KeyRecord(name: name, keyType: "ssh-ed25519", keychainID: name))
        }
        try context.save()
        return context
    }

    private func resolve(
        _ server: ServerProfile,
        in context: ModelContext,
        secrets: [String: Data],
        isLocked: Bool = false,
        typedPassword: String? = nil,
        jumpHostPasswords: [JumpHostLogin: String] = [:]
    ) async throws -> ConnectionPlan {
        var store = secureStore(secrets)
        if isLocked {
            store.presenceStatus = { _ in .unavailable(errSecInteractionNotAllowed) }
        }
        return try await ConnectionResolver.resolve(
            snapshot: ServerSnapshot(server: server),
            context: context,
            keyResolver: KeyMaterialResolver(secureStore: store) { prompt in
                XCTFail("Asked for the passphrase of \(prompt.displayName)")
                return nil
            },
            secureStore: store,
            passwordOverride: typedPassword,
            jumpHostPasswords: jumpHostPasswords
        )
    }

    private func secureStore(_ secrets: [String: Data]) -> SecureStoreAdapter {
        SecureStoreAdapter(
            read: { secrets[$0] },
            presenceStatus: { secrets[$0] == nil ? .missing : .present },
            save: { _, _ in }, delete: { _ in }
        )
    }

    private func usableKey() -> Data {
        KeyGenerator.generateEd25519().privateKey
    }

    private func offer(_ auth: SSHAuthentication) -> String {
        switch auth {
        case .none: "nothing"
        case .password(let password): "password \(password)"
        case .keys(let keys): "\(keys.count) key"
        case .keysThenPassword(let keys, let password): "\(keys.count) key, then password \(password)"
        }
    }

    /// The header of an encrypted key file; its key fields are zeros.
    private func encryptedKeyFile(cipher: String) -> Data {
        func integer(_ value: Int) -> Data {
            withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
        }
        func string(_ value: Data) -> Data {
            integer(value.count) + value
        }
        var file = Data("openssh-key-v1".utf8) + Data([0])
        file += string(Data(cipher.utf8)) + string(Data("bcrypt".utf8))
        file += string(string(Data(count: 16)) + integer(16))
        file += integer(1)
        file += string(string(Data("ssh-ed25519".utf8)) + string(Data(count: 32)))
        file += string(Data(count: 64))
        let label = "OPENSSH PRIVATE KEY"
        return Data("-----BEGIN \(label)-----\n\(file.base64EncodedString())\n-----END \(label)-----\n".utf8)
    }
}

@MainActor
final class KeyUnlockCacheLifetimeTests: XCTestCase {
    private var originalLifetime = PassphraseLifetime.fiveMinutes

    override func setUp() async throws {
        try await super.setUp()
        originalLifetime = AppSettings.shared.passphraseLifetime
        AppSettings.shared.passphraseLifetime = .fiveMinutes
    }

    override func tearDown() async throws {
        AppSettings.shared.passphraseLifetime = originalLifetime
        try await super.tearDown()
    }

    func testReconnectingDoesNotExtendTheTimeLimit() {
        let cache = KeyUnlockCache(notificationCenter: NotificationCenter())
        let start = Date()
        cache.storePassphrase("synthetic", for: "key", at: start)
        cache.storePassphrase("synthetic", for: "key", at: start.addingTimeInterval(4 * 60))
        XCTAssertNil(cache.passphrase(for: "key", now: start.addingTimeInterval(6 * 60)))

        cache.storePassphrase("synthetic", for: "key", at: start.addingTimeInterval(7 * 60))
        XCTAssertEqual(cache.passphrase(for: "key", now: start.addingTimeInterval(11 * 60)), "synthetic")
    }

    func testExpiredPassphraseIsRemovedWithoutBeingRead() async throws {
        let cache = KeyUnlockCache(notificationCenter: NotificationCenter())
        cache.storePassphrase("synthetic", for: "key", at: Date(timeIntervalSinceNow: -5 * 60 + 0.2))
        XCTAssertEqual(cache.passphrasesByID.count, 1)
        let deadline = Date().addingTimeInterval(5)
        while !cache.passphrasesByID.isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(cache.passphrasesByID.isEmpty)
    }

    func testOnePassphraseAnswersEveryWaiterOfItsKey() {
        let cache = KeyUnlockCache(notificationCenter: NotificationCenter())
        var answers: [String] = []
        _ = cache.whenPassphraseIsStored(for: "key") { answers.append("first \($0)") }
        _ = cache.whenPassphraseIsStored(for: "key") { answers.append("second \($0)") }
        _ = cache.whenPassphraseIsStored(for: "other") { answers.append("other \($0)") }
        let cancelled = cache.whenPassphraseIsStored(for: "key") { answers.append("cancelled \($0)") }
        cache.cancelWaiter(cancelled)

        cache.storePassphrase("synthetic", for: "key")
        cache.storePassphrase("synthetic", for: "key")
        XCTAssertEqual(answers.sorted(), ["first synthetic", "second synthetic"])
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
            save: { _, _ in }, delete: { _ in }
        )
    }
}
