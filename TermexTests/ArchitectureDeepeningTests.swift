import ConfigKit
import SwiftData
import SSHCore
import SwiftUI
import XCTest
@testable import Termex

@MainActor
final class ArchitectureDeepeningTests: XCTestCase {
    func testServerProfileDraftBuilderTrimsFieldsAndBuildsCustomJumpHost() {
        let keyID = "key-id"
        let certificateID = UUID()
        let builder = ServerProfileDraftBuilder(
            name: " Prod ",
            hostname: " prod.example.com ",
            port: " 2200 ",
            username: " deploy ",
            password: "secret",
            authMode: .password,
            selectedKeyIDs: [keyID],
            selectedCertificateIDs: [certificateID],
            identitiesOnly: true,
            portForwards: [],
            jumpHost: .custom(
                ServerProfileDraftBuilder.JumpHostFields(
                    name: " Jump ",
                    hostname: " jump.example.com ",
                    port: " 2201 ",
                    username: " jump ",
                    password: "jump-secret",
                    authMode: .password,
                    selectedKeyIDs: [],
                    selectedCertificateIDs: [],
                    identitiesOnly: false
                )
            ),
            usePersistentTmux: true,
            tmuxWorkingDirectory: " ~/prod ",
            startupCommand: " uptime "
        )

        let draft = builder.makeDraft()

        XCTAssertEqual(draft?.name, "Prod")
        XCTAssertEqual(draft?.hostname, "prod.example.com")
        XCTAssertEqual(draft?.port, 2200)
        XCTAssertEqual(draft?.username, "deploy")
        XCTAssertEqual(draft?.preferredKeyIDs, [keyID])
        XCTAssertEqual(draft?.preferredCertificateIDs, [certificateID])
        XCTAssertEqual(draft?.tmuxWorkingDirectory, "~/prod")
        XCTAssertEqual(draft?.startupCommand, " uptime ")
        XCTAssertEqual(draft?.customJumpHost?.name, "Jump")
        XCTAssertEqual(draft?.customJumpHost?.hostname, "jump.example.com")
        XCTAssertEqual(draft?.customJumpHost?.port, 2201)
    }

    func testSyncedSchemaLeavesKnownHostsLocalOnly() {
        XCTAssertFalse(TermexModelSchemas.syncedModelTypes.containsType(KnownHostRecord.self))
        XCTAssertTrue(TermexModelSchemas.localModelTypes.containsType(KnownHostRecord.self))
    }

    func testSecretInventoryMapsRecordsAndCleanupOwnership() {
        let passwordID = "password-id"
        let keyID = "key-id"
        let passphraseID = "passphrase-id"
        let server = ServerProfile(
            name: "Prod",
            hostname: "prod.example.com",
            username: "deploy",
            passwordKeychainID: passwordID,
            preferredKeyIDsData: try? JSONEncoder().encode([keyID])
        )
        let key = KeyRecord(
            name: "Deploy Key",
            keyType: "ed25519",
            keychainID: keyID,
            passphraseKeychainID: passphraseID
        )

        let serverInventory = SecretInventory.forServer(server, keys: [key])
        let keyInventory = SecretInventory.forKey(key)
        let catalog = SecretInventory.catalog(servers: [server], keys: [key])

        XCTAssertEqual(
            Set(serverInventory.entries.map(\.kind)),
            [.serverPassword, .privateKey, .keyPassphrase]
        )
        XCTAssertEqual(serverInventory.ownedSecretIDs, [passwordID])
        XCTAssertEqual(keyInventory.ownedSecretIDs, [keyID, passphraseID])
        XCTAssertEqual(catalog.ownedSecretIDs, [passwordID, keyID, passphraseID])
    }

    func testCredentialHealthReportsServerPasswordPreferredKeyAndPassphraseGaps() {
        let passwordID = "password-id"
        let keyID = "key-id"
        let passphraseID = "passphrase-id"
        let server = ServerProfile(
            name: "Prod",
            hostname: "prod.example.com",
            username: "deploy",
            passwordKeychainID: passwordID,
            preferredKeyIDsData: try? JSONEncoder().encode([keyID])
        )
        let key = KeyRecord(
            name: "Deploy Key",
            keyType: "ed25519",
            keychainID: keyID,
            passphraseKeychainID: passphraseID
        )
        func store(missing: Set<String>) -> SecureStoreAdapter {
            SecureStoreAdapter(
                read: { _ in nil },
                presenceStatus: { missing.contains($0) ? .missing : .present },
                save: { _, _ in },
                delete: { _ in }
            )
        }
        func issue(_ kind: CredentialHealthIssue.Kind, _ summary: String) -> CredentialHealthIssue {
            CredentialHealthIssue(kind: kind, recordID: server.id, summary: summary)
        }
        let password = issue(.serverPassword, "Password missing on this device")
        let preferredKey = issue(.preferredKey, "Preferred key needs re-import")
        let passphrase = issue(.keyPassphrase, "Saved passphrase missing on this device")

        // One gap at a time, so that no warning can stand in for another. Then the order of precedence.
        let cases: [(missing: Set<String>, expected: CredentialHealthIssue?)] = [
            ([], nil),
            ([passwordID], password),
            ([keyID], preferredKey),
            ([passphraseID], passphrase),
            ([keyID, passphraseID], preferredKey),
            ([passwordID, keyID, passphraseID], password),
        ]
        for (missing, expected) in cases {
            XCTAssertEqual(
                CredentialHealth.check(server: server, keys: [key], secureStore: store(missing: missing)),
                expected,
                "Missing: \(missing.sorted())"
            )
        }

        XCTAssertEqual(
            CredentialHealth.check(
                key: key, secureStore: store(missing: [passwordID, keyID, passphraseID])
            ).map(\.summary),
            [
                "Private key missing on this device",
                "Saved passphrase missing on this device"
            ]
        )
    }

    func testConnectionResolverReadsKeyMaterialThroughSecureStoreAdapter() async throws {
        let keyID = "adapter-key-id"
        let container = try makeContainer()
        let context = ModelContext(container)
        let server = ServerProfile(
            name: "Adapter Key",
            hostname: "adapter.example.com",
            username: "deploy",
            authModeRaw: AuthMode.key.rawValue
        )
        server.preferredKeyIDs = [keyID]
        let key = KeyRecord(name: "adapter-key", keyType: "ed25519", keychainID: keyID)
        context.insert(server)
        context.insert(key)
        try context.save()

        let store = RecordingSecureStore()
        store.seed(id: keyID, value: "not-a-real-private-key")
        let resolver = KeyMaterialResolver(secureStore: store.adapter) { _ in nil }

        // A stored key that cannot be parsed must fail the connection, naming the key,
        // instead of reaching SSHCore as an empty or deferred key list that ends in `none`.
        do {
            _ = try await ConnectionResolver.resolve(
                snapshot: ServerSnapshot(server: server),
                context: context,
                keyResolver: resolver,
                secureStore: store.adapter,
                configStorage: makeSSHConfigFixture().storage
            )
            XCTFail("An unreadable key must fail the connection")
        } catch let AuthResolutionError.keyUnreadable(failures) {
            XCTAssertEqual(failures.map(\.displayName), ["adapter-key"])
            XCTAssertEqual(
                failures.first?.message,
                "Key adapter-key could not be read: it is not a valid OpenSSH private key."
            )
        }
        XCTAssertTrue(store.readIDs.contains(keyID))
    }

    /// Generated per run, so no private key is committed.
    private static let usableKeyFixture = String(decoding: KeyGenerator.generateEd25519(name: "fixture").privateKey, as: UTF8.self)

    private func makeKeyServer(
        authMode: AuthMode,
        password: String? = nil,
        keys: [(id: String, name: String, contents: String)]
    ) throws -> (ModelContext, ServerSnapshot, RecordingSecureStore) {
        let context = ModelContext(try makeContainer())
        let store = RecordingSecureStore()
        let server = ServerProfile(
            name: "Mixed Keys",
            hostname: "mixed.example.com",
            username: "deploy",
            authModeRaw: authMode.rawValue
        )
        server.preferredKeyIDs = keys.map(\.id)
        if let password {
            let passwordID = "mixed-password-id"
            server.passwordKeychainID = passwordID
            store.seed(id: passwordID, value: password)
        }
        context.insert(server)
        for key in keys {
            context.insert(KeyRecord(name: key.name, keyType: "ed25519", keychainID: key.id))
            store.seed(id: key.id, value: key.contents)
        }
        try context.save()
        return (context, ServerSnapshot(server: server), store)
    }

    func testConnectionResolverDropsUnreadableKeyWhenAnotherKeyIsUsable() async throws {
        let (context, snapshot, store) = try makeKeyServer(
            authMode: .key,
            keys: [
                (id: "bad-id", name: "a-broken", contents: "not-a-real-private-key"),
                (id: "good-id", name: "b-good", contents: Self.usableKeyFixture),
            ]
        )
        let resolver = KeyMaterialResolver(secureStore: store.adapter) { _ in nil }

        let plan = try await ConnectionResolver.resolve(
            snapshot: snapshot,
            context: context,
            keyResolver: resolver,
            secureStore: store.adapter,
            configStorage: makeSSHConfigFixture().storage
        )

        guard case .keys(let materials) = plan.auth else { return XCTFail("Expected key authentication.") }
        XCTAssertEqual(materials.count, 1)
        XCTAssertNotNil(materials.first?.privateKey)
    }

    func testConnectionResolverNamesEveryUnreadableKeyWhenNoneIsUsable() async throws {
        let (context, snapshot, store) = try makeKeyServer(
            authMode: .key,
            keys: [
                (id: "bad-1", name: "first-bad", contents: "junk"),
                (id: "bad-2", name: "second-bad", contents: "more junk"),
            ]
        )
        let resolver = KeyMaterialResolver(secureStore: store.adapter) { _ in nil }

        do {
            _ = try await ConnectionResolver.resolve(
                snapshot: snapshot,
                context: context,
                keyResolver: resolver,
                secureStore: store.adapter,
                configStorage: makeSSHConfigFixture().storage
            )
            XCTFail("Expected failure")
        } catch let AuthResolutionError.keyUnreadable(failures) {
            XCTAssertEqual(Set(failures.map(\.displayName)), ["first-bad", "second-bad"])
        }
    }

    func testEncryptedKeyStillPromptsAndDismissingThePromptFailsByName() async throws {
        let (context, snapshot, store) = try makeKeyServer(
            authMode: .key,
            keys: [(id: "enc-id", name: "locked", contents: ThrowawayKeyFixtures.encryptedEd25519FixturePass)]
        )
        let prompted = PromptLog()
        let dismissing = KeyMaterialResolver(secureStore: store.adapter) { prompt in
            prompted.record(prompt.displayName)
            return nil
        }
        do {
            _ = try await ConnectionResolver.resolve(
                snapshot: snapshot,
                context: context,
                keyResolver: dismissing,
                secureStore: store.adapter,
                configStorage: makeSSHConfigFixture().storage
            )
            XCTFail("Expected failure")
        } catch let AuthResolutionError.keyUnreadable(failures) {
            XCTAssertEqual(failures.map(\.displayName), ["locked"])
        }
        XCTAssertEqual(prompted.names, ["locked"])

        let answering = KeyMaterialResolver(secureStore: store.adapter) { _ in "fixture-pass" }
        let plan = try await ConnectionResolver.resolve(
            snapshot: snapshot,
            context: context,
            keyResolver: answering,
            secureStore: store.adapter,
            configStorage: makeSSHConfigFixture().storage
        )
        guard case .keys(let materials) = plan.auth else { return XCTFail("Expected key authentication.") }
        XCTAssertFalse(materials.isEmpty)
    }

    func testAutoModeWithPasswordAndUnreadableKeyUsesThePassword() async throws {
        let (context, snapshot, store) = try makeKeyServer(
            authMode: .auto,
            password: "configured-password",
            keys: [(id: "bad-id", name: "broken", contents: "junk")]
        )
        let resolver = KeyMaterialResolver(secureStore: store.adapter) { _ in nil }

        let plan = try await ConnectionResolver.resolve(
            snapshot: snapshot,
            context: context,
            keyResolver: resolver,
            secureStore: store.adapter,
            configStorage: makeSSHConfigFixture().storage
        )

        guard case .password(let password) = plan.auth else { return XCTFail("Expected the configured password.") }
        XCTAssertEqual(password, "configured-password")
    }

    func testAutoModeWithoutPasswordAndUnreadableKeyFailsInsteadOfTryingNone() async throws {
        let (context, snapshot, store) = try makeKeyServer(
            authMode: .auto,
            keys: [(id: "bad-id", name: "broken", contents: "junk")]
        )
        let resolver = KeyMaterialResolver(secureStore: store.adapter) { _ in nil }

        do {
            _ = try await ConnectionResolver.resolve(
                snapshot: snapshot,
                context: context,
                keyResolver: resolver,
                secureStore: store.adapter,
                configStorage: makeSSHConfigFixture().storage
            )
            XCTFail("Expected failure")
        } catch AuthResolutionError.keyUnreadable {
        }
    }

    func testArchiveExportReadsSecretsThroughSecureStoreAdapter() throws {
        let passwordID = "archive-password-id"
        let sourceContainer = try makeContainer()
        let sourceContext = ModelContext(sourceContainer)
        let server = ServerProfile(
            name: "Archive Source",
            hostname: "archive.example.com",
            username: "deploy",
            passwordKeychainID: passwordID
        )
        sourceContext.insert(server)
        try sourceContext.save()

        let sourceStore = RecordingSecureStore()
        sourceStore.seed(id: passwordID, value: "adapter-secret")
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArchitectureArchiveTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archiveURL = try TermexArchiveTransfer.exportArchive(
            from: sourceContext,
            password: "archive-secret",
            secureStore: sourceStore.adapter,
            in: folder
        )

        let targetContainer = try makeContainer()
        let targetContext = ModelContext(targetContainer)
        let targetStore = RecordingSecureStore()
        _ = try TermexArchiveTransfer.importArchive(
            from: archiveURL,
            password: "archive-secret",
            into: targetContext,
            secureStore: targetStore.adapter,
            options: TermexArchiveImportOptions(configLookup: { _ in nil })
        )

        let importedServer = try XCTUnwrap(
            try targetContext.fetch(FetchDescriptor<ServerProfile>()).first
        )
        XCTAssertEqual(sourceStore.readIDs, [passwordID])
        XCTAssertEqual(
            targetStore.savedPayloads[try XCTUnwrap(importedServer.passwordKeychainID)],
            Data("adapter-secret".utf8)
        )
    }

    func testAppDataMaintenanceUsesSecretInventoryForCredentialGaps() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let server = ServerProfile(
            name: "Prod",
            hostname: "prod.example.com",
            username: "deploy",
            passwordKeychainID: "password-id"
        )
        let key = KeyRecord(
            name: "Deploy Key",
            keyType: "ed25519",
            keychainID: "key-id",
            passphraseKeychainID: "passphrase-id"
        )
        context.insert(server)
        context.insert(key)
        try context.save()
        let store = RecordingSecureStore()

        let result = try AppDataMaintenance.repairDanglingReferences(
            in: context,
            secureStore: store.adapter
        )

        XCTAssertEqual(result.missingLocalSecrets.count, 3)
        XCTAssertEqual(
            Set(result.missingLocalSecrets.map(\.kind)),
            [.serverPassword, .privateKey, .keyPassphrase]
        )
        XCTAssertFalse(result.didMutate)
    }

    func testServerProfileWriterValidatesBeforeSavingSecrets() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let store = RecordingSecureStore()
        let draft = OnboardingServerDraft(
            name: "Bad Forward",
            hostname: "example.com",
            port: 22,
            username: "deploy",
            password: "secret",
            authMode: .password,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [
                PortForwardConfig(
                    type: .local,
                    bindAddress: "127.0.0.1",
                    bindPort: 22,
                    targetAddress: "",
                    targetPort: 0
                )
            ],
            jumpHostID: nil
        )

        XCTAssertThrowsError(
            try ServerProfileWriter.save(
                draft,
                mode: .insert,
                context: context,
                secureStore: store.adapter
            )
        ) { error in
            XCTAssertEqual(error as? ServerProfileWriterError, .invalidPortForward)
        }
        XCTAssertEqual(store.saveAttemptIDs, [])
        XCTAssertTrue(try context.fetch(FetchDescriptor<ServerProfile>()).isEmpty)
    }

    /// The tests of validation before saving rely on this: a rolled-back write must still count.
    func testRecordingStoreRemembersASaveThatWasDeletedAgain() throws {
        let store = RecordingSecureStore()
        store.seed(id: "seeded", value: "old-secret")
        XCTAssertEqual(store.saveAttemptIDs, [])

        try store.adapter.save("staged", Data("secret".utf8))
        store.adapter.delete("staged")

        XCTAssertEqual(store.savedIDs, ["seeded"])
        XCTAssertEqual(store.saveAttemptIDs, ["staged"])
    }

    func testServerProfileWriterAllowsLocalTransportWithoutSSHHostFields() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let draft = OnboardingServerDraft(
            name: "Local",
            hostname: "",
            port: 0,
            username: "",
            password: "",
            authMode: .password,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHostID: nil,
            connectionTransport: .local
        )
        let store = RecordingSecureStore()

        let id = try ServerProfileWriter.save(
            draft,
            mode: .insert,
            context: context,
            secureStore: store.adapter
        )

        let server = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
        XCTAssertEqual(server.id, id)
        XCTAssertEqual(server.connectionTransport, .local)
    }

    func testServerProfileWriterRejectsUnavailableNativeTransportsBeforeSavingSecrets() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let store = RecordingSecureStore()
        let draft = OnboardingServerDraft(
            name: "ET",
            hostname: "example.com",
            port: 22,
            username: "deploy",
            password: "secret",
            authMode: .password,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHostID: nil,
            connectionTransport: .eternalTerminal
        )

        XCTAssertThrowsError(
            try ServerProfileWriter.save(
                draft,
                mode: .insert,
                context: context,
                secureStore: store.adapter
            )
        ) { error in
            XCTAssertEqual(
                error as? ServerProfileWriterError,
                .unavailableTransport("Termex does not support Eternal Terminal. Choose SSH for this server.")
            )
        }
        XCTAssertEqual(store.saveAttemptIDs, [])
        XCTAssertTrue(try context.fetch(FetchDescriptor<ServerProfile>()).isEmpty)
    }

    func testServerProfileWriterCreatesCustomJumpHostAndNormalizesTerminalFields() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let store = RecordingSecureStore()
        let draft = OnboardingServerDraft(
            name: "Prod",
            hostname: "prod.example.com",
            port: 22,
            username: "deploy",
            password: "main-secret",
            authMode: .password,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHostID: nil,
            usePersistentTmux: true,
            tmuxWorkingDirectory: "  ~/work  ",
            startupCommand: "  uptime  ",
            customJumpHost: OnboardingJumpHostDraft(
                name: "",
                hostname: "jump.example.com",
                port: 2200,
                username: "jump",
                password: "jump-secret",
                authMode: .password,
                preferredKeyIDs: [],
                preferredCertificateIDs: [],
                identitiesOnly: false
            )
        )

        let serverID = try ServerProfileWriter.save(
            draft,
            mode: .insert,
            context: context,
            secureStore: store.adapter
        )

        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        XCTAssertEqual(servers.count, 2)
        let saved = try XCTUnwrap(servers.first { $0.id == serverID })
        let jump = try XCTUnwrap(servers.first { $0.id == saved.jumpHostID })
        XCTAssertEqual(saved.tmuxWorkingDirectory, "~/work")
        XCTAssertEqual(saved.startupCommand, "uptime")
        XCTAssertEqual(jump.name, "jump.example.com")
        XCTAssertEqual(jump.port, 2200)
        XCTAssertEqual(store.savedPayloads.count, 2)
    }

    func testTypedLoginOfASavedJumpHostIsNeverDropped() throws {
        let context = ModelContext(try makeContainer())
        let store = RecordingSecureStore()
        store.seed(id: "jump-password", value: "old-secret")
        let jump = ServerProfile(
            name: "Bastion",
            hostname: "Jump.example.com",
            username: "ops",
            passwordKeychainID: "jump-password"
        )
        context.insert(jump)
        try context.save()

        func draft(jumpPassword: String) -> OnboardingServerDraft {
            OnboardingServerDraft(
                name: "Prod",
                hostname: "prod.example.com",
                port: 22,
                username: "deploy",
                password: "main-secret",
                authMode: .password,
                preferredKeyIDs: [],
                preferredCertificateIDs: [],
                identitiesOnly: false,
                portForwards: [],
                jumpHostID: nil,
                customJumpHost: OnboardingJumpHostDraft(
                    name: "",
                    hostname: "jump.example.com",
                    port: 22,
                    username: "ops",
                    password: jumpPassword,
                    authMode: .password,
                    preferredKeyIDs: [],
                    preferredCertificateIDs: [],
                    identitiesOnly: false
                )
            )
        }

        XCTAssertThrowsError(
            try ServerProfileWriter.save(
                draft(jumpPassword: "new-secret"), mode: .insert, context: context, secureStore: store.adapter
            )
        ) { error in
            XCTAssertEqual(
                error as? ServerProfileWriterError,
                .jumpHostSavedWithOtherLogin(name: "Bastion", address: "ops@jump.example.com:22")
            )
        }
        XCTAssertEqual(store.savedPayloads, ["jump-password": Data("old-secret".utf8)])
        XCTAssertEqual(try context.fetch(FetchDescriptor<ServerProfile>()).count, 1)

        let serverID = try ServerProfileWriter.save(
            draft(jumpPassword: "old-secret"), mode: .insert, context: context, secureStore: store.adapter
        )
        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        XCTAssertEqual(servers.count, 2)
        XCTAssertEqual(servers.first { $0.id == serverID }?.jumpHostID, jump.id)
    }

    func testChangedOrDeletedSnippetReachesTheServersThatRunIt() throws {
        let context = ModelContext(try makeContainer())
        let first = Snippet(name: "First", command: "cd /srv", sortOrder: 0)
        let second = Snippet(name: "Second", command: "uptime", sortOrder: 1)
        let unsyncedID = UUID()
        let server = ServerProfile(name: "Prod", hostname: "prod.example.com", username: "deploy")
        server.startupSnippetIDs = [second.id, unsyncedID, first.id]
        server.startupSnippetCommands = ["make status", "cd /srv", "uptime"]
        // A copy that an earlier edit left behind.
        let stale = ServerProfile(name: "Stale", hostname: "stale.example.com", username: "deploy")
        stale.startupSnippetIDs = [first.id]
        stale.startupSnippetCommands = ["cd /old"]
        let unrelated = ServerProfile(name: "Other", hostname: "other.example.com", username: "deploy")
        unrelated.startupSnippetIDs = [second.id]
        unrelated.startupSnippetCommands = ["uptime"]
        for server in [server, stale, unrelated] { context.insert(server) }
        context.insert(first)
        context.insert(second)
        try context.save()

        try StartupSnippetCopies.update(for: first, to: "cd /new", in: context)
        first.command = "cd /new"
        XCTAssertEqual(server.startupSnippetCommands, ["make status", "cd /new", "uptime"])
        XCTAssertEqual(stale.startupSnippetCommands, ["cd /new"])
        XCTAssertEqual(unrelated.startupSnippetCommands, ["uptime"])

        try StartupSnippetCopies.update(for: first, to: nil, in: context)
        context.delete(first)
        try context.save()
        XCTAssertEqual(server.startupSnippetIDs, [second.id, unsyncedID])
        XCTAssertEqual(server.startupSnippetCommands, ["make status", "uptime"])
        XCTAssertEqual(stale.startupSnippetIDs, [])
        XCTAssertEqual(stale.startupSnippetCommands, [])
    }

    func testServerProfileWriterReplacesEditedPasswordUnderTheSameIdentifier() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let store = RecordingSecureStore()
        store.seed(id: "old-password", value: "old-secret")
        let server = ServerProfile(
            name: "Old",
            hostname: "old.example.com",
            username: "deploy",
            passwordKeychainID: "old-password"
        )
        context.insert(server)
        try context.save()

        let draft = OnboardingServerDraft(
            name: " Prod ",
            hostname: " prod.example.com ",
            port: 2200,
            username: " admin ",
            password: "new-secret",
            authMode: .password,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHostID: nil,
            usePersistentTmux: true,
            tmuxWorkingDirectory: "  ~/prod  ",
            startupCommand: "  uptime  "
        )

        let serverID = try ServerProfileWriter.save(
            draft,
            mode: .update(server),
            context: context,
            secureStore: store.adapter
        )

        XCTAssertEqual(serverID, server.id)
        XCTAssertEqual(server.name, "Prod")
        XCTAssertEqual(server.hostname, "prod.example.com")
        XCTAssertEqual(server.username, "admin")
        XCTAssertEqual(server.tmuxWorkingDirectory, "~/prod")
        XCTAssertEqual(server.startupCommand, "uptime")
        // Another device holds the old server's password under the old identifier, so a new
        // destination gets a new one.
        let newID = try XCTUnwrap(server.passwordKeychainID)
        XCTAssertNotEqual(newID, "old-password")
        XCTAssertEqual(store.deletedIDs, ["old-password"])
        XCTAssertEqual(store.savedPayloads, [newID: Data("new-secret".utf8)])

        // With the same destination the identifier stays, so other devices keep their password.
        var changedPassword = draft
        changedPassword.password = "newer-secret"
        try ServerProfileWriter.save(
            changedPassword, mode: .update(server), context: context, secureStore: store.adapter
        )
        XCTAssertEqual(server.passwordKeychainID, newID)
        XCTAssertEqual(store.deletedIDs, ["old-password"])
        XCTAssertEqual(store.savedPayloads, [newID: Data("newer-secret".utf8)])
    }

    func testRenamedServerKeepsItsPasswordIdentifierOnlyWhenSSHConfigLeadsToTheSamePlace() throws {
        let aliases = [
            "alpha": ResolvedHostConfig(hostAlias: "alpha", hostName: "alpha.example"),
            "beta": ResolvedHostConfig(hostAlias: "beta", hostName: "beta.example"),
            "alpha-again": ResolvedHostConfig(hostAlias: "alpha-again", hostName: "alpha.example"),
            "alpha-admin": ResolvedHostConfig(hostAlias: "alpha-admin", hostName: "alpha.example", user: "admin"),
            "alpha-port": ResolvedHostConfig(hostAlias: "alpha-port", hostName: "alpha.example", port: 2200),
            "alpha-jump": ResolvedHostConfig(hostAlias: "alpha-jump", hostName: "alpha.example", proxyJump: ["gw"]),
        ]
        let cases: [(from: String, to: String, keepsIdentifier: Bool)] = [
            ("alpha", "beta", false),
            ("alpha", "Display Name", false),
            ("alpha", "alpha-admin", false),
            ("alpha", "alpha-port", false),
            ("alpha", "alpha-jump", false),
            ("First", "unreadable", false),
            ("alpha", "alpha-again", true),
            ("First", "Second", true),
        ]
        for (from, to, keepsIdentifier) in cases {
            let context = ModelContext(try makeContainer())
            let store = RecordingSecureStore()
            store.seed(id: "old-password", value: "old-secret")
            let server = ServerProfile(
                name: from, hostname: "shared.example", username: "deploy", passwordKeychainID: "old-password"
            )
            context.insert(server)
            try context.save()

            try ServerProfileWriter.save(
                OnboardingServerDraft(
                    name: to,
                    hostname: "shared.example",
                    port: 22,
                    username: "deploy",
                    password: "new-secret",
                    authMode: .password,
                    preferredKeyIDs: [],
                    preferredCertificateIDs: [],
                    identitiesOnly: false,
                    portForwards: [],
                    jumpHostID: nil
                ),
                mode: .update(server),
                context: context,
                secureStore: store.adapter,
                configLookup: { host in
                    if host == "unreadable" { throw CommitFailure() }
                    return aliases[host] ?? ResolvedHostConfig(hostAlias: host, hostName: host)
                }
            )

            let id = try XCTUnwrap(server.passwordKeychainID)
            XCTAssertEqual(id == "old-password", keepsIdentifier, "\(from) to \(to)")
            XCTAssertEqual(store.savedPayloads, [id: Data("new-secret".utf8)], "\(from) to \(to)")
        }
    }

    func testEditedNameDoesNotUncoverTheSecretBehindIt() {
        let r = DiagnosticsRedactor.generic
        let cases: [(input: String, expected: String)] = [
            // The name is overwritten, deleted or made longer; the value stays on the screen.
            ("password=hunter2\u{1B}[16Dordinary", "ordinary=*******"),
            ("password=hunter2" + String(repeating: "\u{08}", count: 16) + "ordinary", "ordinary=*******"),
            ("password=hunter2\u{1B}[16D\u{1B}[8P", "=*******"),
            ("password=hunter2\u{1B}[8D\u{1B}[1@x", "passwordx=*******"),
            // Only the second name is overwritten.
            ("token=Hn7tr2 password=hunter2\u{1B}[16Dordinary", "token=\(r) ordinary********"),
            // Edits after which the redactor still finds the value.
            ("PASSWORX=hunter2 next\u{1B}[14DD", "PASSWORD=\(r) next"),
            ("token=Hn7tr2 next\u{1B}[10DZ", "token=\(r) next"),
            // The whole line is printed again, or erased with spaces.
            ("token=Hn7tr2 next\u{1B}[17Dmy token=Hn7tr2 next", "my token=\(r) next"),
            ("token=Hn7" + String(repeating: "\u{08} \u{08}", count: 9) + "ls", "ls       "),
        ]
        for (input, expected) in cases {
            let output = DiagnosticsRedactor.redact(input)
            XCTAssertEqual(output, expected)
            XCTAssertEqual(DiagnosticsRedactor.redact(output), output)
        }
    }

    func testServerWithoutACredentialStaysEditableWhileItsLoginModeIsKept() throws {
        let context = ModelContext(try makeContainer())
        let store = RecordingSecureStore()
        func draft(name: String, authMode: AuthMode) -> OnboardingServerDraft {
            OnboardingServerDraft(
                name: name,
                hostname: "prod.example.com",
                port: 22,
                username: "deploy",
                password: "",
                authMode: authMode,
                preferredKeyIDs: [],
                preferredCertificateIDs: [],
                identitiesOnly: false,
                portForwards: [],
                jumpHostID: nil
            )
        }

        let switches: [(mode: AuthMode, other: AuthMode, expected: ServerProfileWriterError)] = [
            (.auto, .password, .missingPassword),
            (.password, .key, .missingKey),
            (.key, .auto, .missingPassword),
        ]
        for (mode, other, expected) in switches {
            let server = ServerProfile(
                name: "Imported",
                hostname: "prod.example.com",
                username: "deploy",
                authModeRaw: mode.rawValue
            )
            context.insert(server)
            try context.save()

            XCTAssertThrowsError(
                try ServerProfileWriter.save(
                    draft(name: "Switched", authMode: other), mode: .update(server), context: context, secureStore: store.adapter
                ),
                "Switching from \(mode) to \(other) needs a credential"
            ) { error in
                XCTAssertEqual(error as? ServerProfileWriterError, expected)
            }
            XCTAssertEqual(server.name, "Imported")

            try ServerProfileWriter.save(
                draft(name: "Renamed", authMode: mode), mode: .update(server), context: context, secureStore: store.adapter
            )
            XCTAssertEqual(server.name, "Renamed")
        }
        XCTAssertThrowsError(
            try ServerProfileWriter.save(
                draft(name: "New", authMode: .auto), mode: .insert, context: context, secureStore: store.adapter
            )
        ) { error in
            XCTAssertEqual(error as? ServerProfileWriterError, .missingPassword)
        }
        XCTAssertEqual(store.saveAttemptIDs, [])
    }

    /// The form of a Local server shows no jump host, so a missing one must not block other edits.
    func testLocalServerWithADeletedJumpHostCanBeSaved() throws {
        let context = ModelContext(try makeContainer())
        let store = RecordingSecureStore()
        let server = ServerProfile(name: "Shell", hostname: "", username: "")
        server.connectionTransport = .local
        server.jumpHostID = UUID()
        context.insert(server)
        try context.save()

        var draft = OnboardingServerDraft(
            name: "Renamed", hostname: "", port: 22, username: "", password: "", authMode: server.authMode,
            preferredKeyIDs: [], preferredCertificateIDs: [], identitiesOnly: false, portForwards: [],
            jumpHostID: server.jumpHostID
        )
        draft.connectionTransport = .local
        try ServerProfileWriter.save(draft, mode: .update(server), context: context, secureStore: store.adapter)
        XCTAssertEqual(server.name, "Renamed")
        XCTAssertNotNil(server.jumpHostID, "the choice is kept for a switch back")
    }

    func testServerProfileWriterDeletesEditedPasswordWhenSwitchingToKeyAuth() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let store = RecordingSecureStore()
        store.seed(id: "old-password", value: "old-secret")
        let server = ServerProfile(
            name: "Prod",
            hostname: "prod.example.com",
            username: "deploy",
            passwordKeychainID: "old-password",
            authModeRaw: AuthMode.password.rawValue
        )
        context.insert(server)
        try context.save()

        let draft = OnboardingServerDraft(
            name: "Prod",
            hostname: "prod.example.com",
            port: 22,
            username: "deploy",
            password: "",
            authMode: .key,
            preferredKeyIDs: ["key-id"],
            preferredCertificateIDs: [],
            identitiesOnly: true,
            portForwards: [],
            jumpHostID: nil
        )

        try ServerProfileWriter.save(
            draft,
            mode: .update(server),
            context: context,
            secureStore: store.adapter
        )

        XCTAssertNil(server.passwordKeychainID)
        XCTAssertEqual(server.authMode, .key)
        XCTAssertEqual(server.preferredKeyIDs, ["key-id"])
        XCTAssertEqual(store.deletedIDs, ["old-password"])
        XCTAssertNil(store.savedPayloads["old-password"])
    }

    func testSwitchingToKeyAuthKeepsAPasswordThatAnotherRecordUses() throws {
        let context = ModelContext(try makeContainer())
        let store = RecordingSecureStore()
        store.seed(id: "shared-password", value: "secret")
        // A sync can bring a second record of the same server, with the same identifiers.
        let servers = (0..<2).map { _ in
            ServerProfile(
                name: "Prod",
                hostname: "prod.example.com",
                username: "deploy",
                passwordKeychainID: "shared-password"
            )
        }
        servers.forEach { context.insert($0) }
        try context.save()

        try ServerProfileWriter.save(
            OnboardingServerDraft(
                name: "Prod",
                hostname: "prod.example.com",
                port: 22,
                username: "deploy",
                password: "",
                authMode: .key,
                preferredKeyIDs: ["key-id"],
                preferredCertificateIDs: [],
                identitiesOnly: false,
                portForwards: [],
                jumpHostID: nil
            ),
            mode: .update(servers[0]),
            context: context,
            secureStore: store.adapter
        )

        XCTAssertNil(servers[0].passwordKeychainID)
        XCTAssertTrue(store.deletedIDs.isEmpty)
        XCTAssertEqual(store.savedPayloads["shared-password"], Data("secret".utf8))
    }

    func testServerProfileWriterRollsBackEditedPasswordWhenCommitFails() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let store = RecordingSecureStore()
        store.seed(id: "old-password", value: "old-secret")
        let server = ServerProfile(
            name: "Prod",
            hostname: "prod.example.com",
            username: "deploy",
            passwordKeychainID: "old-password"
        )
        context.insert(server)
        try context.save()

        let draft = OnboardingServerDraft(
            name: "Broken",
            hostname: "prod.example.com",
            port: 22,
            username: "deploy",
            password: "new-secret",
            authMode: .password,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHostID: nil
        )

        var commitCount = 0
        XCTAssertThrowsError(
            try ServerProfileWriter.save(
                draft,
                mode: .update(server),
                context: context,
                secureStore: store.adapter,
                commit: { _ in
                    // The edit and the new password must both be staged, or there is nothing to roll back.
                    commitCount += 1
                    XCTAssertEqual(server.name, "Broken")
                    XCTAssertEqual(server.passwordKeychainID, "old-password")
                    XCTAssertEqual(store.savedPayloads, ["old-password": Data("new-secret".utf8)])
                    throw CommitFailure()
                },
                configLookup: { _ in nil }
            )
        ) { error in
            XCTAssertTrue(error is CommitFailure, "Unexpected error: \(error)")
        }

        XCTAssertEqual(commitCount, 1)
        XCTAssertEqual(server.name, "Prod")
        XCTAssertEqual(server.hostname, "prod.example.com")
        XCTAssertEqual(server.port, 22)
        XCTAssertEqual(server.username, "deploy")
        XCTAssertEqual(server.passwordKeychainID, "old-password")
        XCTAssertEqual(store.savedPayloads, ["old-password": Data("old-secret".utf8)])
        XCTAssertEqual(store.saveAttemptIDs, ["old-password", "old-password"], "Staged once, restored once")
        XCTAssertTrue(store.deletedIDs.isEmpty)
    }

    /// A form that is opened again reads the stored server, so that is what each ending is checked with.
    func testStoredSignInChoiceChangesOnlyWhenTheEditIsSaved() throws {
        for saved in AuthMode.allCases {
            for chosen in AuthMode.allCases where chosen != saved {
                let label = "\(saved) to \(chosen)"
                let container = try makeContainer()
                let context = ModelContext(container)
                let store = RecordingSecureStore()
                let keys = saved == .password ? [] : ["key-id"]
                let passwordID = saved == .key ? nil : "old-password"
                if let passwordID { store.seed(id: passwordID, value: "old-secret") }
                let secrets = store.savedPayloads
                let server = ServerProfile(
                    name: "Prod", hostname: "prod.example.com", username: "deploy",
                    passwordKeychainID: passwordID, authModeRaw: saved.rawValue
                )
                server.preferredKeyIDs = keys
                context.insert(server)
                try context.save()

                typealias Login = (mode: AuthMode, passwordID: String?, keys: [String])
                func stored() throws -> Login {
                    let context = ModelContext(container)
                    // The context has to outlive its model.
                    return try withExtendedLifetime(context) {
                        let copy = try XCTUnwrap(context.fetch(FetchDescriptor<ServerProfile>()).first, label)
                        return (copy.authMode, copy.passwordKeychainID, copy.preferredKeyIDs)
                    }
                }
                func save(
                    password: String, keys: [String], commit: (ModelContext) throws -> Void = { try $0.save() }
                ) throws {
                    try ServerProfileWriter.save(
                        OnboardingServerDraft(
                            name: "Prod", hostname: "prod.example.com", port: 22, username: "deploy",
                            password: password, authMode: chosen, preferredKeyIDs: keys, preferredCertificateIDs: [],
                            identitiesOnly: false, portForwards: [], jumpHostID: nil
                        ),
                        mode: .update(server), context: context, secureStore: store.adapter, commit: commit
                    )
                }
                func assertNothingChanged(_ ending: String) throws {
                    // A later save of something else must not write what the failed edit had staged.
                    try context.save()
                    let shown: Login = (server.authMode, server.passwordKeychainID, server.preferredKeyIDs)
                    for login in [shown, try stored()] {
                        XCTAssertEqual(login.mode, saved, "\(label), \(ending)")
                        XCTAssertEqual(login.passwordID, passwordID, "\(label), \(ending)")
                        XCTAssertEqual(login.keys, keys, "\(label), \(ending)")
                    }
                    XCTAssertEqual(store.savedPayloads, secrets, "\(label), \(ending)")
                }

                let newPassword = chosen == .key ? "" : "new-secret"
                let newKeys = chosen == .password ? [] : ["key-id"]
                XCTAssertThrowsError(try save(password: newPassword, keys: newKeys) { _ in
                    XCTAssertEqual(server.authMode, chosen, "\(label) was never staged")
                    throw CommitFailure()
                }, label) { XCTAssertTrue($0 is CommitFailure, "\(label): \($0)") }
                try assertNothingChanged("failed")

                // Without a credential for the new choice the edit is refused. A saved password counts as one.
                if chosen == .key || passwordID == nil {
                    XCTAssertThrowsError(try save(password: "", keys: []), label) {
                        XCTAssertTrue($0 is ServerProfileWriterError, "\(label): \($0)")
                    }
                    try assertNothingChanged("refused")
                }

                try save(password: newPassword, keys: newKeys)
                XCTAssertEqual(server.authMode, chosen, label)
                let login = try stored()
                XCTAssertEqual(login.mode, chosen, label)
                XCTAssertEqual(login.keys, newKeys, label)
                XCTAssertEqual(login.passwordID == nil, chosen == .key, label)
            }
        }
    }

    func testTmuxResumeCoordinatorConsumesSplitMarkersAndPreservesCleanOutput() {
        var coordinator = TmuxResumeCoordinator()

        XCTAssertNil(coordinator.consume(Array("hello __TERMEX_TMUX_ATT".utf8)).attachResult)
        let result = coordinator.consume(Array("ACHED__ world".utf8))

        XCTAssertEqual(result.attachResult, .attached)
        XCTAssertEqual(String(decoding: result.cleanedOutput, as: UTF8.self), "hello  world")
    }

    func testCredentialRepairSavesUpdatesAndClearsPasswordInSecureStoreOnly() throws {
        let store = RecordingSecureStore()
        let server = ServerProfile(name: "Prod", hostname: "prod", username: "root")

        try CredentialRepair.savePassword("secret", for: server, secureStore: store.adapter)
        let firstID = try XCTUnwrap(server.passwordKeychainID)
        XCTAssertEqual(store.savedPayloads[firstID], Data("secret".utf8))

        try CredentialRepair.savePassword("updated", for: server, secureStore: store.adapter)
        XCTAssertEqual(server.passwordKeychainID, firstID)
        XCTAssertEqual(store.savedPayloads[firstID], Data("updated".utf8))

        let context = ModelContext(try makeContainer())
        context.insert(server)
        try CredentialRepair.clearPassword(for: server, in: context, secureStore: store.adapter)
        XCTAssertNil(server.passwordKeychainID)
        XCTAssertEqual(store.deletedIDs, [firstID])
    }

    func testFailedSaveKeepsPasswordAndPassphraseSecrets() throws {
        let store = RecordingSecureStore()
        let context = ModelContext(try makeContainer())
        let server = ServerProfile(name: "Prod", hostname: "prod", username: "root", passwordKeychainID: "pw-id")
        let key = KeyRecord(name: "Deploy", keyType: "ed25519", keychainID: "key-id", passphraseKeychainID: "phrase-id")
        context.insert(server)
        context.insert(key)
        store.seed(id: "pw-id", value: "secret")
        store.seed(id: "phrase-id", value: "phrase")

        XCTAssertThrowsError(try CredentialRepair.clearPassword(
            for: server, in: context, secureStore: store.adapter, save: { _ in throw CommitFailure() }
        ))
        XCTAssertThrowsError(try CredentialRepair.clearPassphrase(
            for: key, in: context, secureStore: store.adapter, save: { _ in throw CommitFailure() }
        ))
        XCTAssertEqual(server.passwordKeychainID, "pw-id")
        XCTAssertEqual(key.passphraseKeychainID, "phrase-id")
        XCTAssertTrue(store.deletedIDs.isEmpty)
        XCTAssertNotNil(store.savedPayloads["pw-id"])
        XCTAssertNotNil(store.savedPayloads["phrase-id"])
    }

    func testDeleteKeysRemovesSecretsOnlyAfterSuccessfulSave() throws {
        let store = RecordingSecureStore()
        let context = ModelContext(try makeContainer())
        let key = KeyRecord(name: "Deploy", keyType: "ed25519", keychainID: "key-id", passphraseKeychainID: "phrase-id")
        context.insert(key)
        try context.save()
        store.seed(id: "key-id", value: "private")
        store.seed(id: "phrase-id", value: "phrase")

        XCTAssertThrowsError(try CredentialRepair.deleteKeys(
            [key], servers: [], in: context, secureStore: store.adapter, unlockCache: KeyUnlockCache(),
            save: { _ in throw CommitFailure() }
        ))
        XCTAssertTrue(store.deletedIDs.isEmpty, "A failed save must leave the secrets in place")
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeyRecord>()).count, 1)

        try CredentialRepair.deleteKeys(
            [key], servers: [], in: context, secureStore: store.adapter, unlockCache: KeyUnlockCache()
        )
        XCTAssertEqual(Set(store.deletedIDs), ["key-id", "phrase-id"])
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeyRecord>()).count, 0)
    }

    func testDeletingOneCopyOfAKeyKeepsReferencesAndSecretsUntilNoCopyRemains() throws {
        for deletesTogether in [false, true] {
            let store = RecordingSecureStore()
            let context = ModelContext(try makeContainer())
            let server = ServerProfile(name: "Prod", hostname: "prod", username: "root")
            server.preferredKeyIDs = ["key-id"]
            let copies = ["First", "Second"].map { name in
                KeyRecord(name: name, keyType: "ed25519", keychainID: "key-id", passphraseKeychainID: "phrase-id")
            }
            context.insert(server)
            copies.forEach { context.insert($0) }
            try context.save()
            store.seed(id: "key-id", value: "private")
            store.seed(id: "phrase-id", value: "phrase")

            if !deletesTogether {
                try CredentialRepair.deleteKeys(
                    [copies[0]], servers: [server], in: context, secureStore: store.adapter, unlockCache: KeyUnlockCache()
                )
                XCTAssertEqual(server.preferredKeyIDs, ["key-id"])
                XCTAssertTrue(store.deletedIDs.isEmpty)
                XCTAssertEqual(try context.fetch(FetchDescriptor<KeyRecord>()).map(\.name), ["Second"])
            }

            try CredentialRepair.deleteKeys(
                deletesTogether ? copies : [copies[1]],
                servers: [server], in: context, secureStore: store.adapter, unlockCache: KeyUnlockCache()
            )
            XCTAssertTrue(server.preferredKeyIDs.isEmpty)
            XCTAssertEqual(Set(store.deletedIDs), ["key-id", "phrase-id"])
        }
    }

    func testDeletingOneCopyOfACertificateKeepsItsReferencesUntilNoCopyRemains() throws {
        let context = ModelContext(try makeContainer())
        let id = UUID()
        let copies = ["First", "Second"].map { name in
            CertificateRecord(id: id, name: name, certType: "user", publicKeyData: Data([1]))
        }
        let key = KeyRecord(name: "Deploy", keyType: "ed25519", keychainID: "key-id")
        key.certificateIDs = [id]
        let server = ServerProfile(name: "Prod", hostname: "prod", username: "root")
        server.preferredCertificateIDs = [id]
        copies.forEach { context.insert($0) }
        context.insert(key)
        context.insert(server)
        try context.save()

        try CredentialRepair.deleteCertificate(copies[0], in: context)
        XCTAssertEqual(key.certificateIDs, [id])
        XCTAssertEqual(server.preferredCertificateIDs, [id])

        try CredentialRepair.deleteCertificate(copies[1], in: context)
        XCTAssertTrue(key.certificateIDs.isEmpty)
        XCTAssertTrue(server.preferredCertificateIDs.isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<CertificateRecord>()).isEmpty)
    }

    func testImportingAKeyMissingOnThisDeviceRestoresTheRecordServersUse() throws {
        let generated = KeyGenerator.generateEd25519(name: "deploy")
        let publicInfo = try OpenSSHPrivateKeyParser.publicKeyInfo(generated.privateKey)
        let fingerprint = OpenSSHPublicKeyParser.fingerprint(for: publicInfo.data)

        for storesPublicKey in [true, false] {
            let store = RecordingSecureStore()
            let context = ModelContext(try makeContainer())
            context.insert(KeyRecord(
                name: "Deploy",
                keyType: publicInfo.type,
                keychainID: "key-id",
                publicKeyData: storesPublicKey ? publicInfo.data : nil,
                // The unpadded form that OpenSSH prints.
                fingerprint: storesPublicKey ? nil : "SHA256:\(fingerprint.dropLast())"
            ))
            try context.save()

            let imported = try KeyImportService.importKey(
                name: "Again",
                keyText: String(decoding: generated.privateKey, as: UTF8.self),
                secureStore: store.adapter,
                modelContext: context
            )

            XCTAssertEqual(imported.keychainID, "key-id")
            XCTAssertEqual(imported.name, "Deploy")
            XCTAssertEqual(store.savedIDs, ["key-id"])
            XCTAssertEqual(try context.fetch(FetchDescriptor<KeyRecord>()).count, 1)
        }
    }

    func testImportingAKeyLeavesOtherMissingKeysAlone() throws {
        let store = RecordingSecureStore()
        let context = ModelContext(try makeContainer())
        let missing = try OpenSSHPrivateKeyParser.publicKeyInfo(KeyGenerator.generateEd25519(name: "other").privateKey)
        context.insert(KeyRecord(
            name: "Other", keyType: missing.type, keychainID: "other-id", publicKeyData: missing.data
        ))
        try context.save()

        let imported = try KeyImportService.importKey(
            name: "Deploy",
            keyText: Self.usableKeyFixture,
            secureStore: store.adapter,
            modelContext: context
        )

        XCTAssertNotEqual(imported.keychainID, "other-id")
        XCTAssertEqual(store.savedIDs, [imported.keychainID])
        XCTAssertEqual(try context.fetch(FetchDescriptor<KeyRecord>()).count, 2)
    }

    func testCredentialRepairRetriesSavesUpdatesAndClearsKeyPassphrase() throws {
        let store = RecordingSecureStore()
        let key = KeyRecord(name: "Deploy", keyType: "ed25519", keychainID: "key-id")

        try CredentialRepair.savePassphrase("phrase", for: key, secureStore: store.adapter)
        let firstID = try XCTUnwrap(key.passphraseKeychainID)
        XCTAssertEqual(store.savedPayloads[firstID], Data("phrase".utf8))

        try CredentialRepair.savePassphrase("phrase2", for: key, secureStore: store.adapter)
        XCTAssertEqual(key.passphraseKeychainID, firstID)
        XCTAssertEqual(store.savedPayloads[firstID], Data("phrase2".utf8))

        let context = ModelContext(try makeContainer())
        context.insert(key)
        try CredentialRepair.clearPassphrase(for: key, in: context, secureStore: store.adapter)
        XCTAssertNil(key.passphraseKeychainID)
        XCTAssertEqual(store.deletedIDs, [firstID])
    }

    func testCredentialRepairReimportsPrivateKeyIntoSameKeyRecord() throws {
        let store = RecordingSecureStore()
        let oldID = "key-id"
        let key = KeyRecord(name: "Deploy", keyType: "old", keychainID: oldID)
        let generated = KeyGenerator.generateEd25519(name: "deploy")
        let expectedPublic = try OpenSSHPrivateKeyParser.publicKeyInfo(generated.privateKey)

        try CredentialRepair.reimportPrivateKey(
            generated.privateKey,
            for: key,
            secureStore: store.adapter
        )

        XCTAssertEqual(key.keychainID, oldID)
        XCTAssertEqual(store.savedPayloads[oldID], generated.privateKey)
        XCTAssertEqual(key.keyType, expectedPublic.type)
        XCTAssertEqual(key.publicKeyData, expectedPublic.data)
        XCTAssertEqual(key.fingerprint, OpenSSHPublicKeyParser.fingerprint(for: expectedPublic.data))
    }

    func testOneOffServersAreReleasedWithTheirSession() {
        var oneOffs = OneOffServers()
        // As in SessionStore, the session is what keeps a profile that was never saved.
        var sessions: [UUID: TerminalSessionViewModel] = [:]
        func connectOnce(to host: String) -> UUID {
            let server = ServerProfile(name: host, hostname: host, username: "deploy")
            oneOffs.insert(server)
            sessions[server.id] = TerminalSessionViewModel(server: server)
            return server.id
        }

        let openID = connectOnce(to: "open.example")
        for index in 0 ..< 5 {
            let id = connectOnce(to: "host\(index).example")
            XCTAssertEqual(oneOffs[id]?.hostname, "host\(index).example")
            XCTAssertEqual(oneOffs.count, 2, "Ended sessions must not add up")
            sessions[id] = nil
            XCTAssertNil(oneOffs[id], "Disconnect must release the profile")
        }
        XCTAssertEqual(oneOffs[openID]?.hostname, "open.example")

        // Wiping app data ends every session at once.
        sessions.removeAll()
        XCTAssertNil(oneOffs[openID])
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            ServerProfile.self,
            KeyRecord.self,
            CertificateRecord.self,
            KnownHostRecord.self,
            Workplace.self,
            Snippet.self,
        ])
        return try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
    }
}

private struct CommitFailure: Error {}

private final class RecordingSecureStore: @unchecked Sendable {
    private(set) var savedPayloads: [String: Data] = [:]
    /// Every identifier passed to `save`, in order. A later delete does not remove it, and `seed` adds none.
    private(set) var saveAttemptIDs: [String] = []
    private(set) var deletedIDs: [String] = []
    private(set) var readIDs: [String] = []

    func seed(id: String, value: String) {
        savedPayloads[id] = Data(value.utf8)
    }

    var savedIDs: [String] {
        Array(savedPayloads.keys)
    }

    var adapter: SecureStoreAdapter {
        SecureStoreAdapter(
            read: { [weak self] id in
                self?.readIDs.append(id)
                return self?.savedPayloads[id]
            },
            presenceStatus: { [weak self] id in
                self?.savedPayloads[id] == nil ? .missing : .present
            },
            save: { [weak self] id, data in
                self?.saveAttemptIDs.append(id)
                self?.savedPayloads[id] = data
            },
            delete: { [weak self] id in
                self?.deletedIDs.append(id)
                self?.savedPayloads.removeValue(forKey: id)
            }
        )
    }
}

private final class PromptLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    func record(_ name: String) {
        lock.lock()
        recorded.append(name)
        lock.unlock()
    }

    var names: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}
