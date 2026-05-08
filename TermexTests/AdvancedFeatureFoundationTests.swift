import XCTest
import CryptoKit
import SwiftData
import SSHCore
@testable import Termex

final class AdvancedFeatureFoundationTests: XCTestCase {
    func testMoshReadinessRequiresUTF8AndBundledCore() {
        XCTAssertEqual(
            MoshReadiness.evaluate(textEncoding: .isoLatin1, clientCoreAvailable: true),
            .blocked(.requiresUTF8)
        )
        XCTAssertEqual(
            MoshReadiness.evaluate(textEncoding: .utf8, clientCoreAvailable: false),
            .blocked(.clientCoreUnavailable)
        )
        XCTAssertEqual(
            MoshReadiness.evaluate(textEncoding: .utf8, clientCoreAvailable: true),
            .ready
        )
    }

    func testMoshBootstrapPlanUsesPersistentTmuxAndUtf8Fallback() {
        let plan = MoshBootstrapPlan.make(
            serverID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            usePersistentTmux: true,
            udpPortRange: 60010...60020,
            environment: ["TERMEX_ENV": "prod value"]
        )

        XCTAssertTrue(plan.expectsUTF8)
        XCTAssertTrue(plan.usesPersistentTmux)
        XCTAssertEqual(plan.udpPortRange, 60010...60020)
        XCTAssertTrue(plan.command.contains("mosh-server new -s -c 256 -p 60010:60020"))
        XCTAssertTrue(plan.command.contains("-l LANG=en_US.UTF-8"))
        XCTAssertTrue(plan.command.contains("-l 'TERMEX_ENV=prod value'"))
        XCTAssertTrue(plan.command.contains("tmux -u new-session -A -s termex_aaaaaaaabbbb"))
    }

    func testMoshBootstrapParserExtractsConnectInfo() throws {
        let info = try MoshBootstrapParser.parse(
            stdout: Data("banner\nMOSH CONNECT 60001 abcDEF+/=\n".utf8),
            stderr: Data(),
            exitStatus: 0,
            serverAddress: "host.example"
        )

        XCTAssertEqual(info, MoshConnectInfo(serverAddress: "host.example", udpPort: 60001, sessionKey: "abcDEF+/="))
    }

    func testMoshBootstrapParserReportsRemoteSetupFailures() {
        XCTAssertThrowsError(
            try MoshBootstrapParser.parse(
                stdout: Data(),
                stderr: Data("mosh-server: command not found".utf8),
                exitStatus: 127,
                serverAddress: "host"
            )
        ) { error in
            XCTAssertEqual(error as? MoshBootstrapError, .missingMoshServer)
        }

        XCTAssertThrowsError(
            try MoshBootstrapParser.parse(
                stdout: Data(),
                stderr: Data("mosh-server needs a UTF-8 locale".utf8),
                exitStatus: 1,
                serverAddress: "host"
            )
        ) { error in
            XCTAssertEqual(error as? MoshBootstrapError, .nonUTF8Locale)
        }
    }

    func testSecurityKeySSHSupportDetectsOpenSSHSkAlgorithms() {
        XCTAssertEqual(
            SecurityKeySSHSupport.detectPublicKeyLine("sk-ssh-ed25519@openssh.com AAAA comment"),
            .supported(.ed25519)
        )
        XCTAssertEqual(
            SecurityKeySSHSupport.detectPublicKeyLine("sk-ecdsa-sha2-nistp256@openssh.com AAAA comment"),
            .supported(.ecdsaP256)
        )
        XCTAssertEqual(
            SecurityKeySSHSupport.detectKeyType("sk-ssh-ed25519@openssh.com"),
            .supported(.ed25519)
        )
        XCTAssertEqual(
            SecurityKeySSHSupport.detectPublicKeyLine("ssh-ed25519 AAAA comment"),
            .notSecurityKey
        )
        XCTAssertEqual(
            SecurityKeySSHSupport.detectPublicKeyLine("sk-unknown@example.com AAAA comment"),
            .unsupportedAlgorithm("sk-unknown@example.com")
        )
    }

    func testSecurityKeyImportPolicyFollowsCTAPAvailability() {
        let unavailable = NativeCoreAvailability(
            moshClientCoreAvailable: false,
            eternalTerminalClientCoreAvailable: false,
            fidoCTAPAvailable: false,
            secureEnclaveAvailable: true
        )
        let available = NativeCoreAvailability(
            moshClientCoreAvailable: false,
            eternalTerminalClientCoreAvailable: false,
            fidoCTAPAvailable: true,
            secureEnclaveAvailable: true
        )

        XCTAssertNotNil(
            SecurityKeyImportPolicy.rejectionMessage(
                keyType: "sk-ssh-ed25519@openssh.com",
                availability: unavailable
            )
        )
        XCTAssertNil(
            SecurityKeyImportPolicy.rejectionMessage(
                keyType: "sk-ssh-ed25519@openssh.com",
                availability: available
            )
        )
        XCTAssertNil(
            SecurityKeyImportPolicy.rejectionMessage(
                keyType: "ssh-ed25519",
                availability: unavailable
            )
        )
    }

    func testAgentEntriesIncludeSecurityKeysOnlyWhenProviderExists() throws {
        let keyData = Data(makeSecurityKeyFixture().utf8)
        let publicInfo = try OpenSSHPrivateKeyParser.publicKeyInfo(keyData)
        let store = RecordingSecureStore()
        try store.adapter.saveSensitive("sk-key", keyData)
        let record = KeyRecord(
            name: "Security Key",
            keyType: publicInfo.type,
            keychainID: "sk-key",
            publicKeyData: publicInfo.data
        )

        XCTAssertTrue(
            buildAgentEntries(
                records: [record],
                certificateLookup: [:],
                passphraseLookup: [:],
                secureStore: store.adapter
            ).isEmpty
        )

        let entries = buildAgentEntries(
            records: [record],
            certificateLookup: [:],
            passphraseLookup: [:],
            secureStore: store.adapter,
            securityKeyProvider: ProbeTermexSecurityKeySignProvider()
        )

        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.publicKey, publicInfo.data)
    }

    func testKeyResolverBuildsDirectSecurityKeyMaterialWhenProviderExists() async throws {
        let keyData = Data(makeSecurityKeyFixture().utf8)
        let publicInfo = try OpenSSHPrivateKeyParser.publicKeyInfo(keyData)
        let store = RecordingSecureStore()
        try store.adapter.saveSensitive("sk-key", keyData)
        let record = KeyRecord(
            name: "Security Key",
            keyType: publicInfo.type,
            keychainID: "sk-key",
            publicKeyData: publicInfo.data
        )
        let resolver = KeyMaterialResolver(
            secureStore: store.adapter,
            securityKeyProvider: ProbeTermexSecurityKeySignProvider()
        ) { _ in nil }

        let result = await resolver.loadKeyMaterials(
            records: [record],
            certificateLookup: [:],
            identitiesOnly: false,
            preferredKeyIDs: [],
            preferredCertificateIDs: []
        )

        XCTAssertEqual(result.materials.count, 1)
        XCTAssertNotNil(result.materials.first?.privateKey)
        XCTAssertNil(result.materials.first?.keyData)
    }

    func testAgentProviderSignsSecurityKeyWithInjectedProvider() async throws {
        let keyData = Data(makeSecurityKeyFixture().utf8)
        let publicInfo = try OpenSSHPrivateKeyParser.publicKeyInfo(keyData)
        let store = RecordingSecureStore()
        try store.adapter.saveSensitive("sk-key", keyData)
        let provider = ProbeTermexSecurityKeySignProvider(
            response: OpenSSHSecurityKeySignResponse(
                signature: .ed25519(Data(repeating: 0xee, count: 64)),
                flags: 0x01,
                counter: 11
            )
        )
        let agent = TermexAgentProvider(
            entries: [
                TermexAgentProvider.Entry(
                    publicKey: publicInfo.data,
                    keychainID: "sk-key",
                    comment: "Security Key",
                    passphrase: nil
                ),
            ],
            secureStore: store.adapter,
            securityKeyProvider: provider
        )
        let payload = Data("ssh-userauth-payload".utf8)

        let signature = try await agent.sign(publicKey: publicInfo.data, data: payload, flags: 0)
        let recorded = await provider.recordedRequest()
        let request = try XCTUnwrap(recorded)

        XCTAssertEqual(request.algorithm, .ed25519)
        XCTAssertEqual(request.application, "ssh:termex")
        XCTAssertEqual(request.keyHandle, Data("termex-sk-handle".utf8))
        XCTAssertEqual(request.message, payload)

        var reader = SSHWireTestReader(data: signature)
        XCTAssertEqual(reader.readStringAsString(), "sk-ssh-ed25519@openssh.com")
        XCTAssertEqual(reader.readString(), Data(repeating: 0xee, count: 64))
        XCTAssertEqual(reader.readUInt8(), 0x01)
        XCTAssertEqual(reader.readUInt32(), 11)
    }

    func testAdvancedCapabilityCatalogSurfacesBlockedNativeCores() {
        let availability = NativeCoreAvailability(
            moshClientCoreAvailable: false,
            eternalTerminalClientCoreAvailable: false,
            fidoCTAPAvailable: false,
            secureEnclaveAvailable: true
        )
        let statuses = AdvancedCapabilityCatalog.statuses(availability: availability)

        XCTAssertEqual(statuses.first(where: { $0.capability == .mosh })?.availability, .partial)
        XCTAssertEqual(
            statuses.first(where: { $0.capability == .mosh })?.detail,
            "GPL Mosh path is selected. SSH bootstrap is ready; bundled libmoshios/protobuf bridge is still required before enabling."
        )
        XCTAssertEqual(statuses.first(where: { $0.capability == .securityKeySSH })?.availability, .partial)
        XCTAssertEqual(
            statuses.first(where: { $0.capability == .securityKeySSH })?.detail,
            "YubiKit is selected, but this build has not linked CTAP signing yet."
        )
        XCTAssertEqual(statuses.first(where: { $0.capability == .secureEnclaveKeys })?.availability, .ready)
        XCTAssertEqual(statuses.first(where: { $0.capability == .eternalTerminal })?.availability, .blocked)
        XCTAssertEqual(AdvancedCapabilityCatalog.summary(statuses: statuses), "7 ready, 1 blocked")
    }

    func testConnectionTransportSelectableReflectsNativeCoreAvailability() {
        let unavailable = NativeCoreAvailability(
            moshClientCoreAvailable: false,
            eternalTerminalClientCoreAvailable: false,
            fidoCTAPAvailable: false,
            secureEnclaveAvailable: true
        )
        XCTAssertTrue(ConnectionTransport.ssh.isSelectable(in: unavailable))
        XCTAssertTrue(ConnectionTransport.local.isSelectable(in: unavailable))
        XCTAssertFalse(ConnectionTransport.mosh.isSelectable(in: unavailable))
        XCTAssertFalse(ConnectionTransport.eternalTerminal.isSelectable(in: unavailable))

        let available = NativeCoreAvailability(
            moshClientCoreAvailable: true,
            eternalTerminalClientCoreAvailable: true,
            fidoCTAPAvailable: false,
            secureEnclaveAvailable: true
        )
        XCTAssertTrue(ConnectionTransport.mosh.isSelectable(in: available))
        XCTAssertTrue(ConnectionTransport.eternalTerminal.isSelectable(in: available))
    }

    func testNativeAvailabilityDetectsBundledMoshAndYubiKit() {
        XCTAssertTrue(NativeCoreAvailability.current.moshClientCoreAvailable)
        XCTAssertTrue(NativeCoreAvailability.current.fidoCTAPAvailable)

        let statuses = AdvancedCapabilityCatalog.statuses(availability: .current)
        XCTAssertEqual(statuses.first(where: { $0.capability == .mosh })?.availability, .ready)
        XCTAssertEqual(statuses.first(where: { $0.capability == .securityKeySSH })?.availability, .ready)
    }

    func testTailnetHostParserAcceptsMagicDNSAndURLForms() throws {
        let magicDNS = try XCTUnwrap(TailnetHostCandidate.parse("devbox.tailnet.ts.net"))
        XCTAssertEqual(magicDNS.hostname, "devbox.tailnet.ts.net")
        XCTAssertEqual(magicDNS.username, nil)
        XCTAssertEqual(magicDNS.port, 22)
        XCTAssertTrue(magicDNS.isLikelyTailnet)

        let url = try XCTUnwrap(TailnetHostCandidate.parse("ssh://root@build.tailnet.ts.net:2222"))
        XCTAssertEqual(url.username, "root")
        XCTAssertEqual(url.hostname, "build.tailnet.ts.net")
        XCTAssertEqual(url.port, 2222)
        XCTAssertTrue(url.isLikelyTailnet)
    }

    func testTailnetImportClientDecodesDevicesAndUsesBasicAuth() async throws {
        StubTailnetProtocol.reset()
        StubTailnetProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.path, "/api/v2/tailnet/-/devices")
            XCTAssertEqual(request.url?.query, "fields=default")
            let expectedAuth = "Basic \(Data("tskey-test:".utf8).base64EncodedString())"
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), expectedAuth)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = """
            {
              "devices": [
                {
                  "id": "device-1",
                  "nodeId": "node-1",
                  "name": "devbox.tailnet.ts.net",
                  "hostname": "devbox",
                  "addresses": ["100.64.0.1"],
                  "user": "owner@example.com",
                  "os": "linux",
                  "authorized": true,
                  "blocksIncomingConnections": false
                }
              ]
            }
            """
            return (response, Data(body.utf8))
        }
        let session = URLSession(configuration: .termexStubbed(protocolClass: StubTailnetProtocol.self))
        let client = TailnetAPIClient(
            baseURL: URL(string: "https://api.tailscale.test/api/v2")!,
            session: session
        )

        let devices = try await client.devices(for: TailnetImportRequest(tailnet: "-", apiToken: "tskey-test"))

        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices[0].stableID, "node-1")
        XCTAssertEqual(devices[0].preferredSSHHost, "devbox.tailnet.ts.net")
    }

    func testTailnetImportPlannerSkipsBlockedAndDuplicateDevices() {
        let existing = ServerProfile(
            name: "Existing",
            hostname: "devbox.tailnet.ts.net",
            username: "root",
            authModeRaw: AuthMode.auto.rawValue
        )
        let devices = [
            TailnetDevice(
                id: "1",
                nodeID: "node-1",
                name: "devbox.tailnet.ts.net",
                hostname: "devbox",
                addresses: ["100.64.0.1"],
                os: "linux",
                blocksIncomingConnections: false,
                authorized: true
            ),
            TailnetDevice(
                id: "2",
                nodeID: "node-2",
                name: "builder.tailnet.ts.net",
                hostname: "builder",
                addresses: ["100.64.0.2"],
                os: "linux",
                blocksIncomingConnections: false,
                authorized: true
            ),
            TailnetDevice(
                id: "3",
                nodeID: "node-3",
                name: "phone.tailnet.ts.net",
                hostname: "phone",
                addresses: ["100.64.0.3"],
                blocksIncomingConnections: true,
                authorized: true
            ),
        ]

        let candidates = TailnetServerImportPlanner.candidates(
            from: devices,
            username: " root ",
            existingServers: [existing]
        )

        XCTAssertEqual(candidates.map { $0.hostname }, ["devbox.tailnet.ts.net", "builder.tailnet.ts.net"])
        XCTAssertTrue(candidates[0].isDuplicate)
        XCTAssertFalse(candidates[1].isDuplicate)
        XCTAssertEqual(candidates[1].username, "root")
    }

    func testTailnetCredentialStoreKeepsTokenInSecureStore() throws {
        let defaults = UserDefaults(suiteName: "Termex.TailnetCredentialStoreTests")!
        defaults.removePersistentDomain(forName: "Termex.TailnetCredentialStoreTests")
        let secureStore = RecordingSecureStore()
        let store = TailnetCredentialStore(defaults: defaults, secureStore: secureStore.adapter)

        try store.save(tailnet: "example.com", apiToken: "tskey-test", rememberToken: true)

        XCTAssertEqual(store.loadTailnet(), "example.com")
        XCTAssertEqual(store.loadToken(), "tskey-test")

        try store.save(tailnet: "-", apiToken: "tskey-test", rememberToken: false)

        XCTAssertEqual(store.loadTailnet(), "-")
        XCTAssertEqual(store.loadToken(), "")
    }

    func testRemoteEditDraftDetectsConflictsAndDisplayName() {
        let draft = RemoteEditDraft(
            serverID: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            remotePath: "/etc/nginx/nginx.conf",
            originalHash: "abc",
            contents: Data("server {}".utf8)
        )

        XCTAssertEqual(draft.displayName, "nginx.conf")
        XCTAssertFalse(draft.hasConflict(currentHash: "abc"))
        XCTAssertTrue(draft.hasConflict(currentHash: "def"))
    }

    @MainActor
    func testSessionLogRetentionKeepsBookmarksAndCapsPerHost() throws {
        let container = try ModelContainer(
            for: SessionLogEntry.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let serverID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let old = SessionLogEntry(
            serverID: serverID,
            hostname: "prod.example.com",
            title: "old",
            transcript: "old",
            createdAt: Date(timeIntervalSince1970: 1)
        )
        let bookmarked = SessionLogEntry(
            serverID: serverID,
            hostname: "prod.example.com",
            title: "keep",
            transcript: "keep",
            isBookmarked: true,
            createdAt: Date(timeIntervalSince1970: 2)
        )
        let newest = SessionLogEntry(
            serverID: serverID,
            hostname: "prod.example.com",
            title: "new",
            transcript: "new",
            createdAt: Date(timeIntervalSince1970: 100)
        )
        [old, bookmarked, newest].forEach(context.insert)

        let deleted = SessionLogRetentionPolicy.entriesToDelete(
            from: [old, bookmarked, newest],
            settings: SessionLogRetentionSettings(maxEntriesPerHost: 1, maxAgeDays: 1, keepBookmarked: true),
            now: Date(timeIntervalSince1970: 200_000)
        )

        XCTAssertEqual(Set(deleted.map(\.id)), [old.id])
    }

    func testCommandPaletteRanksExactServerBeforeSettings() {
        let server = ServerProfile(name: "Prod", hostname: "prod.example.com", username: "deploy")
        let items = CommandPaletteIndex.build(
            servers: [server],
            snippets: [Snippet(name: "Deploy", command: "make deploy")],
            recentCommands: [],
            transfers: [],
            forwards: []
        )

        let ranked = CommandPaletteRanker.rankedItems(query: "prod", items: items)

        XCTAssertEqual(ranked.first?.category, .server)
        XCTAssertEqual(ranked.first?.title, "Prod")
    }

    func testStartupCommandPlanEscapesEnvironmentAndOrdersSnippets() {
        let env = [
            ServerEnvironmentVariable(key: "B_TOKEN", value: "a'b"),
            ServerEnvironmentVariable(key: "1BAD", value: "skip"),
            ServerEnvironmentVariable(key: "A_MODE", value: "prod"),
        ]
        let script = StartupCommandPlan.script(
            environmentVariables: env,
            startupCommands: [" source ~/.profile ", "tmux ls"]
        )

        XCTAssertEqual(
            script,
            """
            export A_MODE='prod'
            export B_TOKEN='a'"'"'b'
            source ~/.profile
            tmux ls
            """
        )
    }

    @MainActor
    func testKnownHostsImportMergesAndExportsOpenSSHLines() throws {
        let container = try ModelContainer(
            for: KnownHostRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let publicBlob = Data("public-key".utf8).base64EncodedString()
        let text = """
        prod.example.com ssh-ed25519 \(publicBlob) prod
        [jump.example.com]:2200 ssh-ed25519 \(publicBlob)
        """

        let first = try KnownHostsImportExport.importKnownHosts(text: text, context: context)
        let second = try KnownHostsImportExport.importKnownHosts(text: text, context: context)
        let records = try context.fetch(FetchDescriptor<KnownHostRecord>())
        let exported = KnownHostsImportExport.exportKnownHosts(records)

        XCTAssertEqual(first.imported, 2)
        XCTAssertEqual(second.updated, 2)
        XCTAssertTrue(exported.contains("prod.example.com ssh-ed25519 \(publicBlob) prod"))
        XCTAssertTrue(exported.contains("[jump.example.com]:2200 ssh-ed25519 \(publicBlob)"))
    }

    func testOfflineRemoteFileCacheUsesStableSafeNames() {
        let key = OfflineRemoteFileCacheKey(
            serverID: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            remotePath: "/var/log/app/current.log"
        )

        XCTAssertEqual(key.relativePath, "22222222-2222-2222-2222-222222222222/var_log_app_current.log")
    }

    func testOfflineRemoteFileCacheRoundTripsDirectorySnapshot() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TermexOfflineCache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = OfflineRemoteFileCache(rootURL: root)
        let serverID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let snapshot = OfflineRemoteDirectorySnapshot(
            serverID: serverID,
            remotePath: "/srv/app",
            capturedAt: Date(timeIntervalSince1970: 10),
            entries: [
                OfflineRemoteDirectoryEntry(filename: "logs", path: "/srv/app/logs", kindRaw: "directory", size: nil),
                OfflineRemoteDirectoryEntry(filename: "app.log", path: "/srv/app/app.log", kindRaw: "file", size: 128),
            ]
        )

        try cache.save(snapshot)
        let loaded = try XCTUnwrap(cache.loadDirectory(serverID: serverID, remotePath: "/srv/app"))

        XCTAssertEqual(loaded, snapshot)
    }

    @MainActor
    func testRemoteBrowserFallsBackToOfflineSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TermexOfflineBrowser-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = OfflineRemoteFileCache(rootURL: root)
        let serverID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        try cache.save(OfflineRemoteDirectorySnapshot(
            serverID: serverID,
            remotePath: "/srv/app",
            capturedAt: Date(timeIntervalSince1970: 10),
            entries: [
                OfflineRemoteDirectoryEntry(filename: "app.log", path: "/srv/app/app.log", kindRaw: "file", size: 128),
            ]
        ))

        let viewModel = RemoteFileBrowserViewModel(
            serverID: serverID,
            initialPath: "/srv/app",
            backend: FailingRemoteFileBrowserBackend(),
            offlineCache: cache
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.entries.map(\.filename), ["app.log"])
        XCTAssertTrue(viewModel.errorMessage?.contains("cached") == true)
    }

    func testAuthorizedKeysInstallPlanIsIdempotentAndEscapesKey() {
        let publicKey = "ssh-ed25519 AAAA'test user@example"
        let command = AuthorizedKeysInstallPlan.command(publicKey: publicKey)

        XCTAssertTrue(command.contains("mkdir -p ~/.ssh"))
        XCTAssertTrue(command.contains("grep -qxF"))
        XCTAssertTrue(command.contains("'ssh-ed25519 AAAA'\"'\"'test user@example'"))
        XCTAssertTrue(command.contains("chmod 600 ~/.ssh/authorized_keys"))
    }

    func testAuthorizedKeysInstallerRunsPlanAndReportsFailure() async throws {
        let success = RecordingRemoteCommandExecutor(exitStatus: 0, stdout: Data("ok\n".utf8), stderr: Data())
        let installer = AuthorizedKeysInstaller(commandExecutor: success)

        let message = try await installer.install(publicKey: "ssh-ed25519 AAAA user@example")

        XCTAssertEqual(message, "ok")
        let command = await success.lastCommand
        XCTAssertTrue(command?.contains("authorized_keys") == true)

        let failure = RecordingRemoteCommandExecutor(exitStatus: 1, stdout: Data(), stderr: Data("denied".utf8))
        do {
            _ = try await AuthorizedKeysInstaller(commandExecutor: failure)
                .install(publicKey: "ssh-ed25519 AAAA user@example")
            XCTFail("Expected deploy failure")
        } catch let error as AuthorizedKeysInstaller.InstallError {
            XCTAssertEqual(error, .failed("denied"))
        }
    }

    func testSecureEnclaveKeyReferencesAreRecognized() throws {
        XCTAssertTrue(SecureEnclaveKeyStore.isStoredReference(Data("termex-secure-enclave-p256-v1\nabc".utf8)))
        XCTAssertFalse(SecureEnclaveKeyStore.isStoredReference(Data("-----BEGIN OPENSSH PRIVATE KEY-----".utf8)))

        if SecureEnclave.isAvailable {
            let generated = try SecureEnclaveKeyStore.generate(comment: "test")
            XCTAssertTrue(SecureEnclaveKeyStore.isStoredReference(generated.keyData))
            XCTAssertEqual(generated.publicKeyLine.split(separator: " ").first, "ecdsa-sha2-nistp256")
            XCTAssertNotNil(try SecureEnclaveKeyStore.privateKey(from: generated.keyData))
        }
    }

    func testActivitySnapshotSummarizesUsefulState() {
        let snapshot = TermexActivitySnapshot(
            activeSessions: 2,
            runningTransfers: 1,
            latestRenderHealth: "Frame budget misses: 3"
        )

        XCTAssertEqual(snapshot.summary, "2 sessions, 1 transfer, Frame budget misses: 3")
        XCTAssertTrue(snapshot.shouldSurface)
    }

    func testShortcutRequestStoreRoundTripsRunSnippetRequest() {
        let defaults = UserDefaults(suiteName: "Termex.AdvancedFeatureFoundationTests")!
        defaults.removePersistentDomain(forName: "Termex.AdvancedFeatureFoundationTests")
        let store = TermexShortcutRequestStore(defaults: defaults)
        let serverID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let snippetID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!

        store.request(.runSnippet(serverID: serverID, snippetID: snippetID))

        XCTAssertEqual(store.consumePendingRequest(), .runSnippet(serverID: serverID, snippetID: snippetID))
        XCTAssertNil(store.consumePendingRequest())
    }

    @MainActor
    func testRemoteFileEditorLoadsAndSavesThroughBackend() async {
        let backend = RecordingRemoteEditorBackend(contents: Data("old".utf8))
        let viewModel = RemoteFileEditorViewModel(
            draft: RemoteEditDraft(
                serverID: UUID(uuidString: "55555555-5555-5555-5555-555555555555")!,
                remotePath: "/etc/app.conf",
                originalHash: nil,
                contents: Data()
            ),
            backend: backend
        )

        await viewModel.load()
        XCTAssertEqual(viewModel.text, "old")

        viewModel.text = "new"
        await viewModel.save()

        XCTAssertEqual(backend.savedPath, "/etc/app.conf")
        XCTAssertEqual(String(data: backend.savedContents ?? Data(), encoding: .utf8), "new")
        XCTAssertFalse(viewModel.hasUnsavedChanges)
    }

    @MainActor
    func testRemoteFileEditorWarnsOnSaveConflict() async {
        let backend = RecordingRemoteEditorBackend(contents: Data("old".utf8))
        let viewModel = RemoteFileEditorViewModel(
            draft: RemoteEditDraft(
                serverID: UUID(uuidString: "55555555-5555-5555-5555-555555555555")!,
                remotePath: "/etc/app.conf",
                originalHash: nil,
                contents: Data()
            ),
            backend: backend
        )

        await viewModel.load()
        backend.loadHash = "changed-hash"
        viewModel.text = "new"
        await viewModel.save()

        XCTAssertNil(backend.savedContents)
        XCTAssertTrue(viewModel.errorMessage?.contains("changed") == true)
    }

    func testFakeSecurityKeySignerProducesDeterministicMaterial() async throws {
        let provider = FakeOpenSSHSecurityKeySignProvider()
        let request = OpenSSHSecurityKeySignRequest(
            algorithm: .ed25519,
            application: "ssh:termex",
            keyHandle: Data("handle".utf8),
            flags: [.userPresenceRequired],
            message: Data("challenge".utf8)
        )

        let response = try await provider.sign(request)

        if case .ed25519(let signature) = response.signature {
            XCTAssertEqual(signature.count, 64)
        } else {
            XCTFail("Expected ed25519 signature.")
        }
        XCTAssertEqual(response.flags, 0x01)
        XCTAssertEqual(response.counter, 1)
    }
}

private final class RecordingRemoteEditorBackend: RemoteFileEditorBackend {
    var contents: Data
    var loadHash = "old-hash"
    var savedPath: String?
    var savedContents: Data?

    init(contents: Data) {
        self.contents = contents
    }

    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile {
        RemoteEditDraft.LoadedFile(contents: contents, hash: loadHash)
    }

    func saveFile(path: String, contents: Data) async throws -> String {
        savedPath = path
        savedContents = contents
        return "new-hash"
    }
}

private actor ProbeTermexSecurityKeySignProvider: OpenSSHSecurityKeySignProvider {
    private let response: OpenSSHSecurityKeySignResponse
    private var request: OpenSSHSecurityKeySignRequest?

    init(
        response: OpenSSHSecurityKeySignResponse = OpenSSHSecurityKeySignResponse(
            signature: .ed25519(Data(repeating: 0xaa, count: 64)),
            flags: 0x01,
            counter: 1
        )
    ) {
        self.response = response
    }

    func sign(_ request: OpenSSHSecurityKeySignRequest) async throws -> OpenSSHSecurityKeySignResponse {
        self.request = request
        return response
    }

    func recordedRequest() -> OpenSSHSecurityKeySignRequest? {
        request
    }
}

private func makeSecurityKeyFixture() -> String {
    let publicKey = Data((0..<32).map(UInt8.init))
    let keyHandle = Data("termex-sk-handle".utf8)
    return makeSecurityKeyFixture(
        type: "sk-ssh-ed25519@openssh.com",
        publicFields: [
            .string(publicKey),
            .string(Data("ssh:termex".utf8)),
        ],
        privateFields: [
            .string(publicKey),
            .string(Data("ssh:termex".utf8)),
            .byte(0x01),
            .string(keyHandle),
            .string(Data()),
        ]
    )
}

private enum SecurityKeyFixtureField {
    case string(Data)
    case byte(UInt8)
}

private func makeSecurityKeyFixture(
    type: String,
    publicFields: [SecurityKeyFixtureField],
    privateFields: [SecurityKeyFixtureField]
) -> String {
    var publicBlob = Data()
    publicBlob.appendSSHString(Data(type.utf8))
    for field in publicFields {
        publicBlob.append(field)
    }

    var privateBlob = Data()
    privateBlob.appendUInt32(0x11223344)
    privateBlob.appendUInt32(0x11223344)
    privateBlob.appendSSHString(Data(type.utf8))
    for field in privateFields {
        privateBlob.append(field)
    }

    var raw = Data("openssh-key-v1".utf8)
    raw.append(0)
    raw.appendSSHString(Data("none".utf8))
    raw.appendSSHString(Data("none".utf8))
    raw.appendSSHString(Data())
    raw.appendUInt32(1)
    raw.appendSSHString(publicBlob)
    raw.appendSSHString(privateBlob)

    return """
    -----BEGIN OPENSSH PRIVATE KEY-----
    \(raw.base64EncodedString())
    -----END OPENSSH PRIVATE KEY-----
    """
}

private struct SSHWireTestReader {
    private var data: Data
    private var offset = 0

    init(data: Data) {
        self.data = data
    }

    mutating func readStringAsString() -> String? {
        guard let data = readString() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    mutating func readString() -> Data? {
        guard let length = readUInt32(),
              offset + Int(length) <= data.count
        else {
            return nil
        }
        defer { offset += Int(length) }
        return data[offset..<(offset + Int(length))]
    }

    mutating func readUInt8() -> UInt8? {
        guard offset < data.count else { return nil }
        defer { offset += 1 }
        return data[offset]
    }

    mutating func readUInt32() -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        let value = data[offset..<(offset + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        offset += 4
        return value
    }
}

private final class RecordingSecureStore: @unchecked Sendable {
    private var data: [String: Data] = [:]

    var adapter: SecureStoreAdapter {
        SecureStoreAdapter(
            read: { [weak self] id in self?.data[id] },
            presenceStatus: { [weak self] id in self?.data[id] == nil ? .missing : .present },
            save: { [weak self] id, data in self?.data[id] = data },
            saveSensitive: { [weak self] id, data in self?.data[id] = data },
            delete: { [weak self] id in self?.data[id] = nil }
        )
    }
}

private extension Data {
    mutating func append(_ field: SecurityKeyFixtureField) {
        switch field {
        case .string(let value):
            appendSSHString(value)
        case .byte(let value):
            append(value)
        }
    }

    mutating func appendSSHString(_ value: Data) {
        appendUInt32(UInt32(value.count))
        append(value)
    }

    mutating func appendUInt32(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xff))
        append(UInt8((value >> 16) & 0xff))
        append(UInt8((value >> 8) & 0xff))
        append(UInt8(value & 0xff))
    }
}

private final class StubTailnetProtocol: URLProtocol {
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var responseError: Error?

    static func reset() {
        requestHandler = nil
        responseError = nil
    }

    override class func canInit(with request: URLRequest) -> Bool {
        _ = request
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        if let responseError = Self.responseError {
            client?.urlProtocol(self, didFailWithError: responseError)
            return
        }
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private extension URLSessionConfiguration {
    static func termexStubbed(protocolClass: AnyClass) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [protocolClass]
        return configuration
    }
}

private final class FailingRemoteFileBrowserBackend: RemoteFileBrowserBackend, @unchecked Sendable {
    func homeDirectory() async throws -> String {
        "/srv/app"
    }

    func listDirectory(_ path: String) async throws -> [SFTPClient.DirectoryEntry] {
        throw NSError(domain: "TermexTests.SFTP", code: 1)
    }

    func createDirectory(path: String) async throws {}

    func rename(oldPath: String, newPath: String) async throws {}

    func removeFile(path: String) async throws {}

    func removeDirectory(path: String) async throws {}

    func chmod(path: String, permissions: UInt32) async throws {}

    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile {
        throw NSError(domain: "TermexTests.SFTP", code: 1)
    }

    func saveFile(path: String, contents: Data) async throws -> String {
        throw NSError(domain: "TermexTests.SFTP", code: 1)
    }

    func close() async {}
}

private actor RecordingRemoteCommandExecutor: RemoteCommandExecuting {
    private(set) var lastCommand: String?
    let exitStatus: Int32
    let stdout: Data
    let stderr: Data

    init(exitStatus: Int32, stdout: Data, stderr: Data) {
        self.exitStatus = exitStatus
        self.stdout = stdout
        self.stderr = stderr
    }

    func execute(_ command: String) async throws -> RemoteCommandResult {
        lastCommand = command
        return RemoteCommandResult(stdout: stdout, stderr: stderr, exitStatus: exitStatus)
    }
}
