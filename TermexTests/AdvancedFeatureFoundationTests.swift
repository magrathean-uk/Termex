import XCTest
import CryptoKit
import Darwin
import SwiftData
import SSHCore
@testable import Termex

final class AdvancedFeatureFoundationTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testSecurityKeySSHSupportDetectsOpenSSHSkAlgorithms() {
        XCTAssertEqual(
            SecurityKeySSHSupport.detectKeyType("sk-ecdsa-sha2-nistp256@openssh.com"),
            .supported(.ecdsaP256)
        )
        XCTAssertEqual(
            SecurityKeySSHSupport.detectKeyType("sk-ssh-ed25519@openssh.com"),
            .supported(.ed25519)
        )
        XCTAssertEqual(
            SecurityKeySSHSupport.detectKeyType("ssh-ed25519"),
            .notSecurityKey
        )
        XCTAssertEqual(
            SecurityKeySSHSupport.detectKeyType("sk-unknown@example.com"),
            .unsupportedAlgorithm("sk-unknown@example.com")
        )
    }

    func testAppReviewBuildDoesNotDeclareHardwareAccessorySupport() throws {
        let plistURL = repoRoot.appendingPathComponent("Termex/Resources/Termex-Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )

        XCTAssertEqual(plist["UIRequiredDeviceCapabilities"] as? [String], ["arm64"])
        XCTAssertNil(plist["UISupportedExternalAccessoryProtocols"])
        XCTAssertNil(plist["NFCReaderUsageDescription"])
        XCTAssertNil(plist["com.apple.developer.nfc.readersession.iso7816.select-identifiers"])
    }

    func testDefaultSecurityKeyProviderIsDisabledForAppStoreReview() {
        XCTAssertFalse(SecurityKeySignProviderFactory.isCTAPAvailable)
        XCTAssertNil(SecurityKeySignProviderFactory.makeProvider())
    }

    func testSecurityKeyImportPolicyFollowsCTAPAvailability() {
        let unavailable = NativeCoreAvailability(
            fidoCTAPAvailable: false,
            secureEnclaveAvailable: true
        )
        let available = NativeCoreAvailability(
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
        try store.adapter.save("sk-key", keyData)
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
        try store.adapter.save("sk-key", keyData)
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
        try store.adapter.save("sk-key", keyData)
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

    func testAdvancedCapabilityCatalogListsOnlyWhatTheBuildHas() {
        var availability = NativeCoreAvailability(
            fidoCTAPAvailable: false,
            secureEnclaveAvailable: true
        )
        let statuses = AdvancedCapabilityCatalog.statuses(availability: availability)

        XCTAssertEqual(statuses.first(where: { $0.capability == .remoteFiles })?.availability, .ready)
        XCTAssertFalse(statuses.contains { $0.capability == .securityKeySSH })
        XCTAssertEqual(statuses.first(where: { $0.capability == .secureEnclaveKeys })?.availability, .ready)
        XCTAssertEqual(AdvancedCapabilityCatalog.summary(statuses: statuses), "6 ready, 1 need configuration")

        availability.fidoCTAPAvailable = true
        XCTAssertTrue(AdvancedCapabilityCatalog.statuses(availability: availability).contains { $0.capability == .securityKeySSH })
    }

    func testConnectionTransportOffersUnsupportedTransportOnlyForSavedServer() {
        XCTAssertTrue(ConnectionTransport.ssh.isSelectable())
        XCTAssertTrue(ConnectionTransport.local.isSelectable())
        XCTAssertFalse(ConnectionTransport.eternalTerminal.isSelectable())

        XCTAssertEqual(ConnectionTransport.offered(savedTransport: nil), [.ssh, .local])
        XCTAssertEqual(ConnectionTransport.offered(savedTransport: .ssh), [.ssh, .local])
        XCTAssertEqual(
            ConnectionTransport.offered(savedTransport: .eternalTerminal),
            [.ssh, .eternalTerminal, .local]
        )
    }

    func testNativeAvailabilityHasNoFIDOCTAP() {
        XCTAssertFalse(NativeCoreAvailability.current.fidoCTAPAvailable)

        let statuses = AdvancedCapabilityCatalog.statuses(availability: .current)
        XCTAssertEqual(statuses.first(where: { $0.capability == .remoteFiles })?.availability, .ready)
        XCTAssertFalse(statuses.contains { $0.capability == .securityKeySSH })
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

    func testFailedTailnetSaveKeepsTheOldNameAndToken() throws {
        struct SaveFailure: Error {}
        let suite = "Termex.TailnetCredentialStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secureStore = RecordingSecureStore()
        let store = TailnetCredentialStore(defaults: defaults, secureStore: secureStore.adapter)
        try store.save(tailnet: "old.example", apiToken: "old-token", rememberToken: true)
        var failingSave = store
        failingSave.secureStore.save = { _, _ in throw SaveFailure() }
        var failingDelete = store
        failingDelete.secureStore.delete = { _ in }

        XCTAssertThrowsError(try failingSave.save(tailnet: "new.example", apiToken: "new-token", rememberToken: true)) {
            XCTAssertTrue($0 is SaveFailure, "\($0)")
        }
        XCTAssertThrowsError(try failingDelete.save(tailnet: "new.example", apiToken: "new-token", rememberToken: false)) {
            XCTAssertEqual($0 as? TailnetImportError, .savedTokenNotDeleted)
        }

        // As the screen loads them when it is opened again.
        let reopened = TailnetCredentialStore(defaults: defaults, secureStore: secureStore.adapter)
        XCTAssertEqual(reopened.loadTailnet(), "old.example")
        XCTAssertEqual(reopened.loadToken(), "old-token")

        try reopened.save(tailnet: "new.example", apiToken: "new-token", rememberToken: true)
        XCTAssertEqual(reopened.loadTailnet(), "new.example")
        XCTAssertEqual(reopened.loadToken(), "new-token")
    }

    func testRemoteEditDraftDisplayName() {
        let draft = RemoteEditDraft(
            serverID: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            remotePath: "/etc/nginx/nginx.conf",
            originalHash: "abc",
            contents: Data("server {}".utf8)
        )

        XCTAssertEqual(draft.displayName, "nginx.conf")
    }

    func testCommandPaletteRanksExactServerBeforeSettings() {
        let server = ServerProfile(name: "Keys", hostname: "prod.example.com", username: "deploy")
        let items = CommandPaletteIndex.build(
            servers: [server],
            snippets: [Snippet(name: "Deploy", command: "make deploy")],
            sessionEvents: [],
            transfers: [],
            forwards: []
        )

        // The Keys setting matches exactly as well, so the server must win whatever the input order.
        let expected = ["server:\(server.id.uuidString)", "setting:keys"]
        XCTAssertEqual(CommandPaletteRanker.rankedItems(query: "keys", items: items).map(\.id), expected)
        XCTAssertEqual(CommandPaletteRanker.rankedItems(query: "keys", items: items.reversed()).map(\.id), expected)
    }

    func testCommandPaletteExcludesItemsThatDoNotMatchQuery() {
        let server = ServerProfile(name: "Prod", hostname: "prod.example.com", username: "deploy")
        let items = CommandPaletteIndex.build(
            servers: [server],
            snippets: [Snippet(name: "Deploy", command: "make deploy")],
            sessionEvents: [],
            transfers: [],
            forwards: []
        )

        XCTAssertTrue(CommandPaletteRanker.rankedItems(query: "zzzqx", items: items).isEmpty)
        XCTAssertFalse(CommandPaletteRanker.rankedItems(query: "", items: items).isEmpty)
        XCTAssertEqual(CommandPaletteRanker.rankedItems(query: "KNÖWN", items: items).map(\.id), ["setting:known-hosts"])
        XCTAssertEqual(CommandPaletteRanker.rankedItems(query: "Known Hosts", items: items).map(\.id), ["setting:known-hosts"])
    }

    func testCommandPaletteLabelsSessionEventsAndOnlyOffersCurrentServer() {
        let current = ServerProfile(name: "Prod", hostname: "prod.example.com", username: "deploy")
        let other = ServerProfile(name: "Prod Two", hostname: "two.example.com", username: "deploy")
        let event = DiagnosticsEvent(timestamp: Date(), subsystem: "ssh", state: "connected", serverID: current.id, message: "Connected")
        let items = CommandPaletteIndex.build(
            servers: [current, other],
            snippets: [],
            sessionEvents: [event],
            transfers: [],
            forwards: [],
            currentServerID: current.id
        )

        XCTAssertEqual(items.filter { $0.category == .server }.map(\.title), ["Prod"])
        XCTAssertEqual(items.first { $0.category == .sessionEvent }?.subtitle, "Session event · connected")
    }

    func testCommandPaletteRanksKeywordAndSubtitleMatches() {
        let items = [
            CommandPaletteItem(id: "a", title: "Unrelated", subtitle: "", category: .server, keywords: []),
            CommandPaletteItem(id: "b", title: "My host", subtitle: "", category: .server, keywords: []),
            CommandPaletteItem(id: "c", title: "Open", subtitle: "Hosts", category: .forward, keywords: []),
            CommandPaletteItem(id: "d", title: "Edit", subtitle: "", category: .setting, keywords: ["höst"]),
        ]
        let ranked = CommandPaletteRanker.rankedItems(query: " HOST ", items: items)
        XCTAssertEqual(ranked.map(\.id), ["d", "c", "b"])
    }

    func testCommandPaletteDropsDuplicateIDs() {
        let item = CommandPaletteItem(id: "x", title: "Same", subtitle: "", category: .setting, keywords: [])
        XCTAssertEqual(CommandPaletteRanker.rankedItems(query: "same", items: [item, item]).count, 1)
    }

    func testCommandPaletteKeepsTheFirstRecordOfEachIDForEveryQuery() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let serverID = UUID()
        let snippetID = UUID()
        let firstServer = ServerProfile(name: "Prod", hostname: "prod.example.com", username: "deploy")
        let secondServer = ServerProfile(name: "Prod copy", hostname: "copy.example.com", username: "deploy")
        firstServer.id = serverID
        secondServer.id = serverID
        // The second copy is newer, so sorting before removing duplicates would put it on top.
        let snippets = [
            Snippet(id: snippetID, name: "Restart", command: "make restart", createdAt: now.addingTimeInterval(-86_400 * 6)),
            Snippet(id: snippetID, name: "Remove", command: "make clean", createdAt: now),
        ]
        let items = CommandPaletteIndex.build(
            servers: [firstServer, secondServer],
            snippets: snippets,
            sessionEvents: [],
            transfers: [],
            forwards: [],
            currentServerID: serverID
        )

        // The last blank query stands for a search that was cleared again.
        for query in ["", "  \n\t", "make", "prod", ""] {
            let ranked = CommandPaletteRanker.rankedItems(query: query, items: items, now: now)
            XCTAssertEqual(Set(ranked.map(\.id)).count, ranked.count, "query \(query.debugDescription)")
            if query != "make" {
                XCTAssertEqual(ranked.filter { $0.category == .server }.map(\.title), ["Prod"])
            }
            if query != "prod" {
                let row = try XCTUnwrap(ranked.first { $0.category == .snippet })
                // The sheet runs the first snippet that has the ID of the row.
                let selected = try XCTUnwrap(snippets.first { "snippet:\($0.id.uuidString)" == row.id })
                XCTAssertEqual(row.title, "Restart")
                XCTAssertEqual(row.subtitle, selected.command)
            }
        }
        XCTAssertTrue(CommandPaletteRanker.rankedItems(query: "clean", items: items, now: now).isEmpty)
        XCTAssertEqual(snippets.map(\.command), ["make restart", "make clean"])
    }

    func testCommandPaletteKeepsDifferentRecordsThatTieForABlankQuery() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let snippets = (0..<3).map { _ in Snippet(name: "Same", command: "uptime", createdAt: date) }
        let items = CommandPaletteIndex.build(
            servers: [],
            snippets: snippets,
            sessionEvents: [],
            transfers: [],
            forwards: []
        )

        let ranked = CommandPaletteRanker.rankedItems(query: " ", items: items, now: date)

        XCTAssertEqual(
            ranked.filter { $0.category == .snippet }.map(\.id),
            snippets.map { "snippet:\($0.id.uuidString)" }
        )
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

    func testEnvironmentLinesWithWindowsLineEndingsStaySeparate() {
        let variables = StartupCommandPlan.parseEnvironmentLines("A_MODE=prod\r\nB_MODE=test\r\n")

        XCTAssertEqual(variables.map { "\($0.key)=\($0.value)" }, ["A_MODE=prod", "B_MODE=test"])
    }

    func testEnvironmentEditorPreservesTrailingWhitespaceInValues() {
        let text = "A=value  \r\n  #B=disabled\t  \r\n  \r\nC=  "
        XCTAssertNil(StartupCommandPlan.environmentProblem(in: text))
        let variables = StartupCommandPlan.parseEnvironmentLines(text)
        XCTAssertEqual(variables.map(\.key), ["A", "B", "C"])
        XCTAssertEqual(variables.map(\.value), ["value  ", "disabled\t  ", "  "])
        XCTAssertEqual(variables.map(\.enabled), [true, false, true])

        let rendered = StartupCommandPlan.environmentText(from: variables)
        XCTAssertEqual(rendered, "A=value  \n#B=disabled\t  \nC=  ")
        let restored = StartupCommandPlan.parseEnvironmentLines(rendered)
        XCTAssertEqual(restored.map(\.value), variables.map(\.value))
        XCTAssertEqual(StartupCommandPlan.environmentDictionary(from: restored), ["A": "value  ", "C": "  "])
    }

    func testEnvironmentTextNamesTheFirstLineThatCannotBeSaved() {
        XCTAssertNil(StartupCommandPlan.environmentProblem(in: "A=1\n\n# a note\n_B = x=y\n"))
        XCTAssertEqual(
            StartupCommandPlan.environmentProblem(in: "A=1\n\nexport B=2\nC"),
            "Startup Environment, line 3: \"export B\" is not a valid name. Use only letters, digits and underscores, and do not start with a digit."
        )
        XCTAssertEqual(
            StartupCommandPlan.environmentProblem(in: "A=1\nC"),
            "Startup Environment, line 2: write each variable as NAME=value."
        )
    }

    func testDisabledEnvironmentVariablesSurviveAnEdit() {
        let stored = [
            ServerEnvironmentVariable(key: "A", value: "1"),
            ServerEnvironmentVariable(key: "B", value: "x=y z", enabled: false),
        ]

        let edited = StartupCommandPlan.parseEnvironmentLines(StartupCommandPlan.environmentText(from: stored) + "\n# a note")

        XCTAssertEqual(edited.map(\.key), ["A", "B"])
        XCTAssertEqual(edited.map(\.value), ["1", "x=y z"])
        XCTAssertEqual(edited.map(\.enabled), [true, false])
    }

    @MainActor
    func testKnownHostsImportMergesAndExportsOpenSSHLines() throws {
        let container = try ModelContainer(
            for: KnownHostRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let publicBlob = hostKey("public-key").base64EncodedString()
        let text = """
        prod.example.com ssh-ed25519 \(publicBlob) prod
        [jump.example.com]:2200 ssh-ed25519 \(publicBlob)
        """

        let first = try KnownHostsImportExport.importKnownHosts(text: text, context: context)
        let second = try KnownHostsImportExport.importKnownHosts(text: text, context: context)
        let records = try context.fetch(FetchDescriptor<KnownHostRecord>())
        let exported = KnownHostsImportExport.exportKnownHosts(records)

        XCTAssertEqual(first.imported, 2)
        XCTAssertEqual(second, KnownHostsImportExport.Summary(imported: 0, unchanged: 2))
        XCTAssertTrue(exported.contains("prod.example.com ssh-ed25519 \(publicBlob) prod"))
        XCTAssertTrue(exported.contains("[jump.example.com]:2200 ssh-ed25519 \(publicBlob)"))
    }

    @MainActor
    func testKnownHostsImportReadsEveryLineOfAFileWithWindowsLineEndings() throws {
        let container = try ModelContainer(
            for: KnownHostRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let key = hostKey("public-key").base64EncodedString()
        let text = [
            "# lab hosts",
            "a.example.com ssh-ed25519 \(key)",
            "b.example.com ssh-ed25519 \(key)",
            "c.example.com ssh-ed25519 \(key)",
        ].joined(separator: "\r\n")

        let summary = try KnownHostsImportExport.importKnownHosts(text: text, context: context)
        let records = try context.fetch(FetchDescriptor<KnownHostRecord>())

        XCTAssertEqual(summary, KnownHostsImportExport.Summary(imported: 3, unchanged: 0))
        XCTAssertEqual(Set(records.map(\.hostname)), ["a.example.com", "b.example.com", "c.example.com"])
        XCTAssertEqual(Set(records.map(\.publicKeyLine)), ["ssh-ed25519 \(key)"])
    }

    /// Issue #25: a pasted known_hosts file never replaces a trusted key. The endpoint match is
    /// case-insensitive (as the archive path and KnownHostsStore are), a differing key is a
    /// conflict, an identical key is a no-op and a new endpoint is added in the store's format.
    @MainActor
    func testKnownHostsImportNeverReplacesTrustedKeyAndReportsConflicts() throws {
        let container = try ModelContainer(
            for: KnownHostRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        // KnownHostsStore.fingerprintDetails format: padded base64 of the SHA-256 of the key blob.
        func storeFingerprint(_ blob: Data) -> String {
            "SHA256:\(Data(SHA256.hash(data: blob)).base64EncodedString())"
        }
        let prodTrusted = hostKey("prod-trusted")
        let otherTrusted = hostKey("other-trusted")
        let jumpKey = hostKey("jump-key")
        let newKey = hostKey("new-key")
        context.insert(KnownHostRecord(hostname: "Prod.Example.com", port: 22, keyFingerprint: storeFingerprint(prodTrusted), keyType: "ssh-ed25519"))
        context.insert(KnownHostRecord(hostname: "other.example.com", port: 22, keyFingerprint: storeFingerprint(otherTrusted), keyType: "ssh-ed25519"))
        context.insert(KnownHostRecord(hostname: "jump.example.com", port: 2200, keyFingerprint: storeFingerprint(jumpKey), keyType: "ssh-ed25519"))
        try context.save()

        let text = """
        prod.example.com ssh-ed25519 \(hostKey("prod-rotated").base64EncodedString())
        other.example.com ssh-ed25519 \(hostKey("other-rotated").base64EncodedString())
        [JUMP.example.com]:2200 ssh-ed25519 \(jumpKey.base64EncodedString())
        new.example.com ssh-ed25519 \(newKey.base64EncodedString())
        """
        let summary = try KnownHostsImportExport.importKnownHosts(text: text, context: context)
        let records = try context.fetch(FetchDescriptor<KnownHostRecord>())
        func record(_ host: String, _ port: Int) -> [KnownHostRecord] {
            records.filter { $0.endpointKey == KnownHostRecord.endpointKey(hostname: host, port: port) }
        }

        XCTAssertEqual(records.count, 4)
        XCTAssertEqual(record("prod.example.com", 22).map(\.keyFingerprint), [storeFingerprint(prodTrusted)])
        XCTAssertEqual(record("other.example.com", 22).map(\.keyFingerprint), [storeFingerprint(otherTrusted)])
        XCTAssertEqual(record("jump.example.com", 2200).map(\.keyFingerprint), [storeFingerprint(jumpKey)])
        XCTAssertEqual(record("new.example.com", 22).map(\.keyFingerprint), [storeFingerprint(newKey)])
        XCTAssertEqual(
            summary,
            KnownHostsImportExport.Summary(
                imported: 1,
                unchanged: 1,
                conflicts: ["prod.example.com:22", "other.example.com:22"]
            )
        )
        XCTAssertTrue(summary.message.contains("2 conflicts not applied"))
        XCTAssertTrue(summary.message.contains("prod.example.com:22, other.example.com:22"))
        XCTAssertFalse(summary.message.contains("updated"))

        // Re-importing the same text changes nothing and reports the same conflicts.
        let again = try KnownHostsImportExport.importKnownHosts(text: text, context: context)
        XCTAssertEqual(again.unchanged, 2)
        XCTAssertEqual(again.conflicts, ["prod.example.com:22", "other.example.com:22"])
        XCTAssertEqual(try context.fetch(FetchDescriptor<KnownHostRecord>()).count, 4)
    }

    /// Two pasted lines for one new endpoint with different keys of one type: the first is trusted,
    /// the second is a conflict, never a silent overwrite. Another key type for a pinned endpoint is
    /// a conflict too (review F7). Patterns and certificate authorities are skipped.
    @MainActor
    func testKnownHostsImportTreatsSecondDifferentKeyInPasteAsConflict() throws {
        let container = try ModelContainer(
            for: KnownHostRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let first = hostKey("first")
        context.insert(KnownHostRecord(hostname: "old.example.com", port: 22, keyFingerprint: "SHA256:old", keyType: "ssh-ed25519"))
        try context.save()
        let text = """
        fresh.example.com ssh-ed25519 \(first.base64EncodedString())
        FRESH.example.com ssh-ed25519 \(hostKey("second").base64EncodedString())
        fresh.example.com ssh-rsa \(hostKey("rsa", type: "ssh-rsa").base64EncodedString())
        old.example.com ssh-rsa \(hostKey("old-rsa", type: "ssh-rsa").base64EncodedString())
        *.example.com ssh-ed25519 \(first.base64EncodedString())
        @cert-authority *.example.com ssh-ed25519 \(first.base64EncodedString())
        """

        let summary = try KnownHostsImportExport.importKnownHosts(text: text, context: context)
        let records = try context.fetch(FetchDescriptor<KnownHostRecord>())

        XCTAssertEqual(
            summary,
            KnownHostsImportExport.Summary(
                imported: 1,
                unchanged: 0,
                skipped: [.pattern: 1, .marker: 1],
                conflicts: ["FRESH.example.com:22", "fresh.example.com:22", "old.example.com:22"]
            )
        )
        XCTAssertTrue(summary.message.contains("3 conflicts not applied"))
        XCTAssertTrue(summary.message.contains("FRESH.example.com:22, old.example.com:22."))
        XCTAssertEqual(
            Set(records.map(\.keyFingerprint)),
            ["SHA256:old", "SHA256:\(Data(SHA256.hash(data: first)).base64EncodedString())"]
        )
    }

    /// A key that the file marks as revoked is not imported for any host, wherever the marker
    /// stands, and a pin that already holds it (here in the legacy unpadded form) is reported, not removed.
    @MainActor
    func testKnownHostsImportRefusesAndReportsRevokedKeys() throws {
        let container = try ModelContainer(
            for: KnownHostRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let revoked = hostKey("revoked-key")
        let good = hostKey("good-key")
        func fingerprint(_ blob: Data) -> String {
            "SHA256:\(Data(SHA256.hash(data: blob)).base64EncodedString())"
        }
        let legacyPin = fingerprint(revoked).trimmingCharacters(in: CharacterSet(charactersIn: "="))
        context.insert(KnownHostRecord(hostname: "old.example.com", port: 22, keyFingerprint: legacyPin, keyType: "ssh-ed25519"))
        try context.save()
        let text = """
        fresh.example.com ssh-ed25519 \(revoked.base64EncodedString())
        fresh.example.com ssh-ed25519 \(good.base64EncodedString())
        @revoked * ssh-ed25519 \(revoked.base64EncodedString()) replaced
        """

        let summary = try KnownHostsImportExport.importKnownHosts(text: text, context: context)
        let records = try context.fetch(FetchDescriptor<KnownHostRecord>())

        XCTAssertEqual(
            summary,
            KnownHostsImportExport.Summary(
                imported: 1,
                unchanged: 0,
                skipped: [.marker: 1],
                revoked: ["fresh.example.com:22"],
                trustedRevoked: ["old.example.com:22"]
            )
        )
        XCTAssertTrue(summary.message.contains("1 entry refused, the file marks the key as revoked: fresh.example.com:22."))
        XCTAssertTrue(summary.message.contains("The file marks a key you already trust as revoked: old.example.com:22."))
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: records.map { ($0.hostname, $0.keyFingerprint) }),
            ["fresh.example.com": fingerprint(good), "old.example.com": legacyPin]
        )
    }

    /// Review F2: a malformed bracketed endpoint is refused and reported, never pinned to port 22.
    @MainActor
    func testKnownHostsImportRefusesMalformedEndpoints() throws {
        let container = try ModelContainer(
            for: KnownHostRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let key = hostKey("db-key").base64EncodedString()
        let text = """
        [db.example.com]:oops ssh-ed25519 \(key)
        [db.example.com] ssh-ed25519 \(key)
        [db.example.com]:70000 ssh-ed25519 \(key)
        [db.example.com:2222 ssh-ed25519 \(key)
        []:2222 ssh-ed25519 \(key)
        db.example.com:2222 ssh-ed25519 \(key)
        [db.example.com]:2222 ssh-ed25519 \(key)
        ::1 ssh-ed25519 \(key)
        """

        let summary = try KnownHostsImportExport.importKnownHosts(text: text, context: context)
        let records = try context.fetch(FetchDescriptor<KnownHostRecord>())

        XCTAssertEqual(summary.imported, 2)
        XCTAssertEqual(summary.refused, [
            "[db.example.com]:oops",
            "[db.example.com]",
            "[db.example.com]:70000",
            "[db.example.com:2222",
            "[]:2222",
            "db.example.com:2222",
        ])
        XCTAssertTrue(summary.message.contains("6 entries refused, malformed host or port: [db.example.com]:oops"))
        XCTAssertEqual(
            Set(records.map { "\($0.hostname):\($0.port)" }),
            ["db.example.com:2222", "::1:22"]
        )
        XCTAssertFalse(records.contains { $0.hostname == "db.example.com" && $0.port == 22 })
    }

    /// Review F6: a legacy pin stored as unpadded SHA-256 (the old pasted importer's format) and a
    /// pasted identical key are the same key: a no-op, not a conflict, and the stored pin is moved
    /// to the padded form KnownHostsStore compares at connect.
    @MainActor
    func testKnownHostsImportTreatsUnpaddedLegacyPinAsUnchangedAndMigratesIt() throws {
        let container = try ModelContainer(
            for: KnownHostRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let blob = hostKey("legacy-key")
        let padded = "SHA256:\(Data(SHA256.hash(data: blob)).base64EncodedString())"
        let unpadded = padded.trimmingCharacters(in: CharacterSet(charactersIn: "="))
        XCTAssertNotEqual(padded, unpadded)
        context.insert(KnownHostRecord(hostname: "legacy.example.com", port: 22, keyFingerprint: unpadded, keyType: "ssh-ed25519"))
        try context.save()

        let summary = try KnownHostsImportExport.importKnownHosts(
            text: "Legacy.example.com ssh-ed25519 \(blob.base64EncodedString())",
            context: context
        )
        let records = try context.fetch(FetchDescriptor<KnownHostRecord>())

        XCTAssertEqual(summary, KnownHostsImportExport.Summary(imported: 0, unchanged: 1))
        XCTAssertEqual(records.map(\.keyFingerprint), [padded])
        XCTAssertEqual(ImportPlan.hostKeyAction(trustedFingerprint: unpadded, incomingFingerprint: padded), .unchanged)
        XCTAssertNotEqual(
            ImportPlan.hostKeyAction(trustedFingerprint: unpadded, incomingFingerprint: "SHA256:other"),
            .unchanged
        )
    }

    /// Review F8: when the save fails, nothing of the import stays pending: a later save commits
    /// neither the new pin nor the legacy-pin migration, and a retry imports cleanly.
    @MainActor
    func testKnownHostsImportFailedSaveLeavesNothingPending() throws {
        struct SaveFailed: Error {}
        let container = try ModelContainer(
            for: KnownHostRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let legacyBlob = hostKey("legacy-key")
        let padded = "SHA256:\(Data(SHA256.hash(data: legacyBlob)).base64EncodedString())"
        let unpadded = padded.trimmingCharacters(in: CharacterSet(charactersIn: "="))
        context.insert(KnownHostRecord(hostname: "legacy.example.com", port: 22, keyFingerprint: unpadded, keyType: "ssh-ed25519"))
        try context.save()
        let text = """
        legacy.example.com ssh-ed25519 \(legacyBlob.base64EncodedString())
        new.example.com ssh-ed25519 \(hostKey("new-key").base64EncodedString())
        """

        XCTAssertThrowsError(
            try KnownHostsImportExport.importKnownHosts(text: text, context: context, save: { _ in throw SaveFailed() })
        ) { error in
            XCTAssertTrue(error is SaveFailed)
        }
        try context.save()
        var records = try context.fetch(FetchDescriptor<KnownHostRecord>())
        XCTAssertEqual(records.map(\.hostname), ["legacy.example.com"])
        XCTAssertEqual(records.map(\.keyFingerprint), [unpadded])

        let retry = try KnownHostsImportExport.importKnownHosts(text: text, context: context)
        records = try context.fetch(FetchDescriptor<KnownHostRecord>())
        XCTAssertEqual(retry, KnownHostsImportExport.Summary(imported: 1, unchanged: 1))
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.first { $0.hostname == "legacy.example.com" }?.keyFingerprint, padded)
    }

    /// A line can list several names for one key. Each name is pinned under the same rules.
    @MainActor
    func testKnownHostsImportPinsEveryNameOfALine() throws {
        let container = try ModelContainer(
            for: KnownHostRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        context.insert(KnownHostRecord(hostname: "other.example.com", port: 22, keyFingerprint: "SHA256:other", keyType: "ssh-ed25519"))
        try context.save()
        let key = hostKey("db").base64EncodedString()

        let summary = try KnownHostsImportExport.importKnownHosts(
            text: "db.example.com,192.0.2.4,[db.example.com]:2222,other.example.com,*.example.com,[db ssh-ed25519 \(key)",
            context: context
        )
        let records = try context.fetch(FetchDescriptor<KnownHostRecord>())

        XCTAssertEqual(
            summary,
            KnownHostsImportExport.Summary(
                imported: 3,
                skipped: [.pattern: 1],
                conflicts: ["other.example.com:22"],
                refused: ["[db"]
            )
        )
        XCTAssertEqual(
            Set(records.filter { $0.keyFingerprint != "SHA256:other" }.map { "\($0.hostname):\($0.port)" }),
            ["db.example.com:22", "192.0.2.4:22", "db.example.com:2222"]
        )
    }

    @MainActor
    func testKnownHostsImportSaysWhyEntriesWereSkipped() throws {
        let container = try ModelContainer(
            for: KnownHostRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let key = hostKey("db").base64EncodedString()
        let text = """
        |1|c2FsdA==|aGFzaA== ssh-ed25519 \(key)
        |1|c2FsdA==|b3RoZXI= ssh-ed25519 \(key)
        db.example.com ssh-dss \(key)
        db.example.com ssh-ed25519
        """

        let summary = try KnownHostsImportExport.importKnownHosts(text: text, context: container.mainContext)

        XCTAssertEqual(
            summary,
            KnownHostsImportExport.Summary(skipped: [.hashedName: 2, .unsupportedKeyType: 1, .incomplete: 1])
        )
        XCTAssertTrue(summary.message.hasPrefix("Imported 0, unchanged 0, skipped 4. Skipped entries: 2 with a hashed host name, 1 with a key type"))
    }

    /// Pinning such a key would report the real server as changed at the next connection.
    @MainActor
    func testKnownHostsImportRefusesDamagedAndMislabelledKeys() throws {
        let container = try ModelContainer(
            for: KnownHostRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let key = hostKey("db").base64EncodedString()
        let text = """
        cut.example.com ssh-ed25519 \(key.prefix(48))
        mislabelled.example.com ssh-rsa \(key)
        text.example.com ssh-ed25519 \(Data("not a key".utf8).base64EncodedString())
        """

        let summary = try KnownHostsImportExport.importKnownHosts(text: text, context: context)

        XCTAssertEqual(
            summary,
            KnownHostsImportExport.Summary(damaged: ["cut.example.com:22", "mislabelled.example.com:22", "text.example.com:22"])
        )
        XCTAssertTrue(summary.message.contains("3 entries refused, the key is damaged"))
        XCTAssertTrue(try context.fetch(FetchDescriptor<KnownHostRecord>()).isEmpty)
    }

    @MainActor
    func testKnownHostsExportSaysHowManyHostsItLeavesOut() {
        let complete = KnownHostRecord(
            hostname: "a.example.com", port: 22, keyFingerprint: "SHA256:a", keyType: "ssh-ed25519", publicKeyLine: "ssh-ed25519 AAAA"
        )
        let restored = KnownHostRecord(hostname: "b.example.com", port: 22, keyFingerprint: "SHA256:b", keyType: "ssh-ed25519")

        XCTAssertNil(KnownHostsImportExport.exportNotice(for: [complete]))
        XCTAssertTrue(KnownHostsImportExport.exportNotice(for: [complete, restored])?.hasPrefix("1 host is not in") == true)
        XCTAssertTrue(KnownHostsImportExport.exportNotice(for: [restored, restored])?.hasPrefix("2 hosts are not in") == true)
    }

    func testOfflineRemoteFileCacheUsesStableSafeNames() {
        let key = OfflineRemoteFileCacheKey(
            serverID: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            remotePath: "/var/log/app/current.log"
        )

        XCTAssertEqual(
            key.relativePath,
            "22222222-2222-2222-2222-222222222222/fa0d6f50cf06499389b582dd1997f9e400c0a5c05a5bcedc6da18ee7b6415e46"
        )
    }

    func testOfflineRemoteFileCacheKeepsFoldersWithSimilarPathsApart() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TermexOfflineCache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = OfflineRemoteFileCache(rootURL: root)
        let serverID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        func snapshot(_ path: String) -> OfflineRemoteDirectorySnapshot {
            OfflineRemoteDirectorySnapshot(
                serverID: serverID, remotePath: path, capturedAt: Date(timeIntervalSince1970: 10), entries: []
            )
        }

        try cache.save(snapshot("/srv/app/data"))
        XCTAssertNil(try cache.loadDirectory(serverID: serverID, remotePath: "/srv/app_data"))

        let longPath = "/srv" + String(repeating: "/folder", count: 60)
        try cache.save(snapshot("/srv/app_data"))
        try cache.save(snapshot(longPath))
        for path in ["/srv/app/data", "/srv/app_data", longPath] {
            XCTAssertEqual(try cache.loadDirectory(serverID: serverID, remotePath: path), snapshot(path))
        }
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
        // The cached state is persistent, not a dismissible alert.
        XCTAssertNil(viewModel.errorMessage)
        guard case .cached(let capturedAt, _) = viewModel.listingState else {
            return XCTFail("Expected a cached listing, got \(viewModel.listingState)")
        }
        XCTAssertEqual(capturedAt, Date(timeIntervalSince1970: 10))
        XCTAssertFalse(viewModel.hasConfirmedMetadata)
        XCTAssertNil(viewModel.entries[0].attrs.permissions)
        XCTAssertNil(viewModel.entries[0].attrs.size)
    }

    @MainActor
    func testRemoteBrowserDownloadWithoutTransferEngineShowsError() async throws {
        let backend = StaticRemoteFileBrowserBackend(entries: [
            .init(filename: "app.log", path: "/srv/app/app.log", longname: "app.log", attrs: .init(size: 128), kind: .file),
        ])
        let viewModel = RemoteFileBrowserViewModel(
            serverID: UUID(uuidString: "99999999-9999-9999-9999-999999999999")!,
            initialPath: "/srv/app",
            backend: backend
        )

        await viewModel.load()
        viewModel.enqueueDownload(backend.entries[0])

        XCTAssertEqual(
            viewModel.errorMessage,
            "Download is available after SSH authentication is complete."
        )
    }

    @MainActor
    func testRemoteBrowserUploadImportFailureShowsError() async throws {
        struct ImportFailure: LocalizedError {
            var errorDescription: String? { "picker failed" }
        }

        let backend = StaticRemoteFileBrowserBackend(entries: [])
        let viewModel = RemoteFileBrowserViewModel(
            serverID: UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")!,
            initialPath: "/srv/app",
            backend: backend
        )

        viewModel.handleUploadImportResult(.failure(ImportFailure()))

        XCTAssertEqual(viewModel.errorMessage, "Upload selection failed: picker failed")
    }

    @MainActor
    func testRemoteBrowserBatchDeleteRemovesFilesAndFolders() async throws {
        let backend = RecordingRemoteFileBrowserBackend(entries: [
            .init(filename: "logs", path: "/srv/app/logs", longname: "logs", attrs: .init(permissions: 0o040755), kind: .directory),
            .init(filename: "app.log", path: "/srv/app/app.log", longname: "app.log", attrs: .init(size: 128), kind: .file),
        ])
        let viewModel = RemoteFileBrowserViewModel(
            serverID: UUID(uuidString: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")!,
            initialPath: "/srv/app",
            backend: backend
        )

        await viewModel.load()
        let result = await viewModel.deleteEntries(matching: [
            "/srv/app/logs",
            "/srv/app/app.log"
        ])
        let removedDirectories = await backend.removedDirectoryPathsSnapshot()
        let removedFiles = await backend.removedFilePathsSnapshot()

        XCTAssertEqual(result.deletedPaths, ["/srv/app/logs", "/srv/app/app.log"])
        XCTAssertTrue(result.failedPaths.isEmpty)
        XCTAssertEqual(result.deletedCount, 2)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertTrue(viewModel.entries.isEmpty)
        XCTAssertEqual(removedDirectories, ["/srv/app/logs"])
        XCTAssertEqual(removedFiles, ["/srv/app/app.log"])
        XCTAssertNil(viewModel.errorMessage)
    }

    @MainActor
    func testRemoteBrowserBatchDeleteReportsPartialFailure() async throws {
        let backend = RecordingRemoteFileBrowserBackend(
            entries: [
                .init(filename: "logs", path: "/srv/app/logs", longname: "logs", attrs: .init(permissions: 0o040755), kind: .directory),
                .init(filename: "app.log", path: "/srv/app/app.log", longname: "app.log", attrs: .init(size: 128), kind: .file),
            ],
            failingPaths: ["/srv/app/logs"]
        )
        let viewModel = RemoteFileBrowserViewModel(
            serverID: UUID(uuidString: "cccccccc-cccc-cccc-cccc-cccccccccccc")!,
            initialPath: "/srv/app",
            backend: backend
        )

        await viewModel.load()
        let result = await viewModel.deleteEntries(matching: [
            "/srv/app/logs",
            "/srv/app/app.log"
        ])
        let removedFiles = await backend.removedFilePathsSnapshot()
        let removedDirectories = await backend.removedDirectoryPathsSnapshot()

        XCTAssertEqual(result.deletedPaths, ["/srv/app/app.log"])
        XCTAssertEqual(result.failedPaths, ["/srv/app/logs"])
        XCTAssertEqual(result.deletedCount, 1)
        XCTAssertEqual(result.failedCount, 1)
        XCTAssertEqual(viewModel.entries.map(\.path), ["/srv/app/logs"])
        XCTAssertEqual(removedFiles, ["/srv/app/app.log"])
        XCTAssertEqual(removedDirectories, [])
        XCTAssertEqual(
            viewModel.errorMessage,
            "Deleted 1 item. Failed to delete 1 item. First failure: logs: boom"
        )
    }

    @MainActor
    func testRemoteBrowserBatchChmodUpdatesFilesAndFolders() async throws {
        let backend = RecordingRemoteFileBrowserBackend(entries: [
            .init(filename: "logs", path: "/srv/app/logs", longname: "logs", attrs: .init(permissions: 0o040700), kind: .directory),
            .init(filename: "app.log", path: "/srv/app/app.log", longname: "app.log", attrs: .init(size: 128, permissions: 0o100644), kind: .file),
        ])
        let viewModel = RemoteFileBrowserViewModel(
            serverID: UUID(uuidString: "dddddddd-dddd-dddd-dddd-dddddddddddd")!,
            initialPath: "/srv/app",
            backend: backend
        )

        await viewModel.load()
        let result = await viewModel.chmodEntries(
            matching: ["/srv/app/logs", "/srv/app/app.log"],
            permissionsText: "755"
        )
        let chmodRequests = await backend.chmodRequestsSnapshot()
        let modes = Dictionary(uniqueKeysWithValues: viewModel.entries.map { ($0.path, $0.attrs.permissions) })

        XCTAssertEqual(result.updatedPaths, ["/srv/app/logs", "/srv/app/app.log"])
        XCTAssertTrue(result.failedPaths.isEmpty)
        XCTAssertEqual(result.updatedCount, 2)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(chmodRequests, [
            .init(path: "/srv/app/logs", permissions: 0o755),
            .init(path: "/srv/app/app.log", permissions: 0o755),
        ])
        XCTAssertEqual(modes, ["/srv/app/logs": 0o040755, "/srv/app/app.log": 0o100755])
        XCTAssertNil(viewModel.errorMessage)
    }

    @MainActor
    func testRemoteBrowserBatchChmodReportsPartialFailure() async throws {
        let backend = RecordingRemoteFileBrowserBackend(
            entries: [
                .init(filename: "logs", path: "/srv/app/logs", longname: "logs", attrs: .init(permissions: 0o040700), kind: .directory),
                .init(filename: "app.log", path: "/srv/app/app.log", longname: "app.log", attrs: .init(size: 128, permissions: 0o100644), kind: .file),
            ],
            failingPaths: ["/srv/app/logs"]
        )
        let viewModel = RemoteFileBrowserViewModel(
            serverID: UUID(uuidString: "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee")!,
            initialPath: "/srv/app",
            backend: backend
        )

        await viewModel.load()
        let result = await viewModel.chmodEntries(
            matching: ["/srv/app/logs", "/srv/app/app.log"],
            permissionsText: "755"
        )
        let chmodRequests = await backend.chmodRequestsSnapshot()
        let modes = Dictionary(uniqueKeysWithValues: viewModel.entries.map { ($0.path, $0.attrs.permissions) })

        XCTAssertEqual(result.updatedPaths, ["/srv/app/app.log"])
        XCTAssertEqual(result.failedPaths, ["/srv/app/logs"])
        XCTAssertEqual(result.updatedCount, 1)
        XCTAssertEqual(result.failedCount, 1)
        XCTAssertEqual(chmodRequests, [.init(path: "/srv/app/app.log", permissions: 0o755)])
        XCTAssertEqual(modes, ["/srv/app/logs": 0o040700, "/srv/app/app.log": 0o100755])
        XCTAssertEqual(
            viewModel.errorMessage,
            "Updated mode for 1 item. Failed for 1 item. First failure: logs: boom"
        )
    }

    func testAuthorizedKeysInstallPlanEscapesKey() {
        let publicKey = "ssh-ed25519 AAAA'test user@example"
        let command = AuthorizedKeysInstallPlan.command(publicKey: publicKey)

        XCTAssertTrue(command.contains("mkdir -p ~/.ssh"))
        XCTAssertTrue(command.contains("'ssh-ed25519 AAAA'\"'\"'test user@example'"))
        XCTAssertTrue(command.contains("chmod 600 ~/.ssh/authorized_keys"))
    }

    /// Runs the command against real files: a last line without a line end stays apart from the
    /// new key, a second run adds nothing, and a new file starts with the key itself.
    func testAuthorizedKeysInstallCommandWritesTheKeyOnItsOwnLine() throws {
        let command = AuthorizedKeysInstallPlan.command(publicKey: "ssh-ed25519 AAAAnew it's mine")
        for (existing, expected) in [
            ("ssh-ed25519 AAAAold", "ssh-ed25519 AAAAold\nssh-ed25519 AAAAnew it's mine\n"),
            ("ssh-ed25519 AAAAold\n", "ssh-ed25519 AAAAold\nssh-ed25519 AAAAnew it's mine\n"),
            (nil, "ssh-ed25519 AAAAnew it's mine\n"),
        ] as [(String?, String)] {
            let home = FileManager.default.temporaryDirectory
                .appendingPathComponent("authorized-keys-\(UUID().uuidString)", isDirectory: true)
            let folder = home.appendingPathComponent(".ssh", isDirectory: true)
            let file = folder.appendingPathComponent("authorized_keys")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: home) }
            if let existing {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try existing.write(to: file, atomically: true, encoding: .utf8)
            }

            for _ in 0..<2 {
                let status = try runShell(command, home: home)
                XCTAssertEqual(status, 0)
                XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), expected)
            }
        }
    }

    /// A renamed key, or one that another tool installed with its own comment or options, is still
    /// the same key. One that is commented out is not installed.
    func testAuthorizedKeysInstallCommandAddsEachKeyOnce() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("authorized-keys-\(UUID().uuidString)", isDirectory: true)
        let folder = home.appendingPathComponent(".ssh", isDirectory: true)
        let file = folder.appendingPathComponent("authorized_keys")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let existing = "#ssh-ed25519 AAAA+new= off\nfrom=\"192.0.2.0/24\" ssh-rsa AAAAold= laptop\n"
        try existing.write(to: file, atomically: true, encoding: .utf8)

        for line in ["ssh-ed25519 AAAA+new= first", "ssh-ed25519 AAAA+new= renamed", "ssh-ed25519 AAAA+new=", "ssh-rsa AAAAold= phone"] {
            let status = try runShell(AuthorizedKeysInstallPlan.command(publicKey: line), home: home)
            XCTAssertEqual(status, 0)
        }

        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), existing + "ssh-ed25519 AAAA+new= first\n")
    }

    /// A shell that a signal ended must not read as exit 0. The first call skips where no shell can be spawned.
    func testShellHelperKeepsExitsAndRejectsSignals() throws {
        let home = FileManager.default.temporaryDirectory
        for expected: Int32 in [0, 2, 3] {
            let status = try runShell("exit \(expected)", home: home)
            XCTAssertEqual(status, expected)
        }
        XCTAssertThrowsError(try runShell("kill -KILL $$", home: home)) {
            XCTAssertEqual($0 as? ChildExitFailure, .signalled(SIGKILL))
        }
    }

    /// Runs `command` under `/bin/sh` with its own `HOME`. Skips when the platform cannot spawn a shell.
    private func runShell(_ command: String, home: URL) throws -> Int32 {
        let arguments: [String] = ["/bin/sh", "-c", command]
        let environment: [String] = ["HOME=\(home.path)", "PATH=/usr/bin:/bin"]
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup($0) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, "/bin/sh", nil, nil, &argv, &envp)
        guard spawned == 0 else {
            throw XCTSkip("Cannot spawn /bin/sh here (errno \(spawned))")
        }
        return try childExitStatus(of: pid)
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

    func testActivitySnapshotChoosesOneTransferWithoutServerAttribution() {
        let retrying = TermexActivityTransfer(id: "a", phase: .retrying, isUpload: true, bytesTransferred: 1, bytesTotal: 10)
        let running = TermexActivityTransfer(id: "b", phase: .running, isUpload: false, bytesTransferred: 5, bytesTotal: 10)
        let snapshot = TermexActivitySnapshot(activeSessions: 2, transfers: [retrying, running])

        XCTAssertEqual(snapshot.operationID, "b")
        XCTAssertEqual(snapshot.runningTransfers, 1)
        XCTAssertEqual(snapshot.retryingTransfers, 1)
        XCTAssertEqual(snapshot.transferDirection, "down")
        XCTAssertTrue(snapshot.shouldSurface)
        XCTAssertFalse(TermexActivitySnapshot(activeSessions: 0, transfers: []).shouldSurface)
    }

    func testActivitySnapshotOfNoTransfersHasCountsOnly() {
        XCTAssertEqual(
            TermexActivitySnapshot(activeSessions: 3, transfers: []),
            TermexActivitySnapshot(activeSessions: 3, runningTransfers: 0)
        )
    }

    func testActivitySnapshotOfOneTransferCountsItsPhase() {
        let running = TermexActivityTransfer(id: "a", phase: .running, isUpload: true, bytesTransferred: 1, bytesTotal: 10)
        XCTAssertEqual(
            TermexActivitySnapshot(activeSessions: 0, transfers: [running]),
            TermexActivitySnapshot(
                activeSessions: 0, runningTransfers: 1, retryingTransfers: 0, operationID: "a", transferPhase: "running",
                transferBytesTransferred: 1, transferBytesTotal: 10, transferDirection: "up"
            )
        )
        var retrying = running
        retrying.phase = .retrying
        XCTAssertEqual(
            TermexActivitySnapshot(activeSessions: 0, transfers: [retrying]),
            TermexActivitySnapshot(
                activeSessions: 0, runningTransfers: 0, retryingTransfers: 1, operationID: "a", transferPhase: "retrying",
                transferBytesTransferred: 1, transferBytesTotal: 10, transferDirection: "up"
            )
        )
    }

    func testActivitySnapshotOfSeveralRetriesShowsTheFirst() {
        let transfers = [
            TermexActivityTransfer(id: "a", phase: .retrying, isUpload: true, bytesTransferred: 1, bytesTotal: 10),
            TermexActivityTransfer(id: "b", phase: .retrying, isUpload: false, bytesTransferred: 2, bytesTotal: 20),
            TermexActivityTransfer(id: "c", phase: .retrying, isUpload: false, bytesTransferred: 3, bytesTotal: 30),
        ]
        let snapshot = TermexActivitySnapshot(activeSessions: 1, transfers: transfers)
        XCTAssertEqual(
            snapshot,
            TermexActivitySnapshot(
                activeSessions: 1, runningTransfers: 0, retryingTransfers: 3, operationID: "a", transferPhase: "retrying",
                transferBytesTransferred: 1, transferBytesTotal: 10, transferDirection: "up"
            )
        )
        XCTAssertTrue(snapshot.shouldSurface)
    }

    func testActivitySnapshotOfMixedTransfersShowsTheFirstRunningOne() {
        let transfers = [
            TermexActivityTransfer(id: "a", phase: .retrying, isUpload: true, bytesTransferred: 1, bytesTotal: 10),
            TermexActivityTransfer(id: "b", phase: .running, isUpload: false, bytesTransferred: 2, bytesTotal: 20),
            TermexActivityTransfer(id: "c", phase: .retrying, isUpload: true, bytesTransferred: 3, bytesTotal: 30),
            TermexActivityTransfer(id: "d", phase: .running, isUpload: true, bytesTransferred: 4, bytesTotal: 40),
            TermexActivityTransfer(id: "e", phase: .running, isUpload: true, bytesTransferred: 5, bytesTotal: 50),
        ]
        XCTAssertEqual(
            TermexActivitySnapshot(activeSessions: 1, transfers: transfers),
            TermexActivitySnapshot(
                activeSessions: 1, runningTransfers: 3, retryingTransfers: 2, operationID: "b", transferPhase: "running",
                transferBytesTransferred: 2, transferBytesTotal: 20, transferDirection: "down"
            )
        )
    }

    func testActivityUpdateKeyChangesOnlyAtBucketBoundary() {
        func key(_ bytes: Int64) -> [String] {
            let transfer = TermexActivityTransfer(
                id: "a", phase: .running, isUpload: true, bytesTransferred: bytes, bytesTotal: 100_000_000
            )
            return TermexActivitySnapshot(activeSessions: 1, transfers: [transfer]).updateKey
        }
        let bucket = TermexActivitySnapshot.progressBucketBytes
        XCTAssertEqual(key(0), key(bucket - 1))
        XCTAssertNotEqual(key(bucket - 1), key(bucket))
        XCTAssertEqual(key(bucket), key(2 * bucket - 1))
    }

    func testActivityUpdateKeyChangesWhenOperationReplacedInSameBucket() {
        let a = TermexActivityTransfer(id: "a", phase: .running, isUpload: true, bytesTransferred: 100, bytesTotal: 1000)
        var b = a
        b.id = "b"
        XCTAssertNotEqual(
            TermexActivitySnapshot(activeSessions: 1, transfers: [a]).updateKey,
            TermexActivitySnapshot(activeSessions: 1, transfers: [b]).updateKey
        )
        var retry = a
        retry.phase = .retrying
        XCTAssertNotEqual(
            TermexActivitySnapshot(activeSessions: 1, transfers: [a]).updateKey,
            TermexActivitySnapshot(activeSessions: 1, transfers: [retry]).updateKey
        )
        var moved = a
        moved.bytesTransferred = 200
        XCTAssertEqual(
            TermexActivitySnapshot(activeSessions: 1, transfers: [a]).updateKey,
            TermexActivitySnapshot(activeSessions: 1, transfers: [moved]).updateKey
        )
    }

    func testActivityContentStatePresentation() {
        typealias S = TermexLiveActivityAttributes.ContentState
        let ssh = S(activeSessions: 2, runningTransfers: 0)
        XCTAssertEqual(ssh.compactText, "2 sessions")
        XCTAssertEqual(ssh.detailLine, "2 SSH sessions")

        let up = S(activeSessions: 0, runningTransfers: 1, operationID: "x", transferPhase: "running",
                   transferBytesTransferred: 45, transferBytesTotal: 100, transferDirection: "up")
        XCTAssertEqual(up.compactText, "Upload 45 %")
        XCTAssertEqual(up.headline, "Upload in progress")
        XCTAssertEqual(up.detailLine, "1 transfer")

        let retry = S(activeSessions: 1, runningTransfers: 0, retryingTransfers: 1, transferPhase: "retrying", transferDirection: "down")
        XCTAssertEqual(retry.compactText, "Retrying")
        XCTAssertEqual(retry.detailLine, "1 SSH session, 1 retrying")
    }

    func testShortcutRequestStoreRoundTripsRunSnippetRequest() {
        let defaults = UserDefaults(suiteName: "Termex.AdvancedFeatureFoundationTests")!
        defaults.removePersistentDomain(forName: "Termex.AdvancedFeatureFoundationTests")
        let store = TermexShortcutRequestStore(defaults: defaults)
        let serverID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let snippetID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!

        store.request(.runSnippet(serverID: serverID, snippetID: snippetID))

        guard case .request(let envelope) = store.consumePending() else {
            return XCTFail("expected a pending request")
        }
        XCTAssertEqual(envelope.request, .runSnippet(serverID: serverID, snippetID: snippetID))
        XCTAssertEqual(store.consumePending(), .none)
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
    func testRemoteFileEditorChecksOriginalUTF8Bytes() async {
        let editor = makeEditor(RecordingRemoteEditorBackend(contents: Data("é".utf8)))
        await editor.load()
        XCTAssertFalse(editor.hasUnsavedChanges)
        editor.text = "e\u{301}"
        XCTAssertTrue(editor.hasUnsavedChanges)
        editor.text = "ab"
        XCTAssertTrue(editor.canSave)
        editor.text = "é"
        XCTAssertFalse(editor.canSave)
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
        XCTAssertEqual(viewModel.state, .conflict(.changedRemotely))
        XCTAssertEqual(viewModel.text, "new")
    }

    @MainActor
    func testRemoteFileEditorSaveErrorShowsWhereTheOriginalMayBe() async {
        let backend = RecordingRemoteEditorBackend(contents: Data("old".utf8))
        let backup = "/etc/.termex-bak-1-app.conf"
        backend.saveError = SFTPError.serverFailure(
            message: "Replace interrupted (channelClosed); the original file may have been moved to \(backup)"
        )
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
        viewModel.text = "new"
        await viewModel.save()

        XCTAssertTrue(viewModel.errorMessage?.contains(backup) == true, viewModel.errorMessage ?? "nil")
    }

    // MARK: Remote editor state machine (#58)

    @MainActor
    private func makeEditor(_ backend: RecordingRemoteEditorBackend, path: String = "/etc/app.conf") -> RemoteFileEditorViewModel {
        RemoteFileEditorViewModel(
            draft: RemoteEditDraft(
                serverID: UUID(uuidString: "55555555-5555-5555-5555-555555555555")!,
                remotePath: path,
                originalHash: nil,
                contents: Data()
            ),
            backend: backend
        )
    }

    @MainActor
    func testRemoteFileEditorFailedLoadBlocksSave() async {
        let backend = RecordingRemoteEditorBackend(contents: Data("old".utf8))
        backend.loadError = NSError(domain: "T", code: 1, userInfo: [NSLocalizedDescriptionKey: "boom"])
        let viewModel = makeEditor(backend)

        await viewModel.load()
        XCTAssertEqual(viewModel.state, .failed("boom"))
        XCTAssertFalse(viewModel.isEditable)

        viewModel.text = "typed"
        let saved = await viewModel.save()
        XCTAssertFalse(saved)
        XCTAssertNil(backend.savedContents)
        XCTAssertFalse(viewModel.hasUnsavedChanges)
    }

    @MainActor
    func testRemoteFileEditorNonUTF8IsUnsupportedAndBlocksSave() async {
        let backend = RecordingRemoteEditorBackend(contents: Data([0xff, 0xfe, 0x00, 0xc3]))
        let viewModel = makeEditor(backend)

        await viewModel.load()
        XCTAssertEqual(viewModel.state, .unsupported)
        viewModel.text = "x"
        let saved = await viewModel.save()
        XCTAssertFalse(saved)
        XCTAssertNil(backend.savedContents)
    }

    @MainActor
    func testRemoteFileEditorEmptyFileLoadsAndSaves() async {
        let backend = RecordingRemoteEditorBackend(contents: Data())
        let viewModel = makeEditor(backend)

        await viewModel.load()
        XCTAssertEqual(viewModel.state, .loaded)
        XCTAssertFalse(viewModel.hasUnsavedChanges)
        viewModel.text = "hello"
        XCTAssertTrue(viewModel.canSave)
        let saved = await viewModel.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(backend.savedContents, Data("hello".utf8))
    }

    @MainActor
    func testRemoteFileEditorUnknownHashBlocksWrite() async {
        let backend = RecordingRemoteEditorBackend(contents: Data("old".utf8))
        backend.loadHashOptional = nil
        let viewModel = makeEditor(backend)

        await viewModel.load()
        guard case .failed = viewModel.state else { return XCTFail("\(viewModel.state)") }
        let saved = await viewModel.save()
        XCTAssertFalse(saved)
        XCTAssertNil(backend.savedContents)
    }

    @MainActor
    func testRemoteFileEditorMissingRemoteFileIsConflict() async {
        let backend = RecordingRemoteEditorBackend(contents: Data("old".utf8))
        let viewModel = makeEditor(backend)
        await viewModel.load()
        backend.loadError = SFTPError.noSuchFile(path: "/etc/app.conf")
        viewModel.text = "mine"
        await viewModel.save()
        XCTAssertEqual(viewModel.state, .conflict(.missingRemotely))
        XCTAssertEqual(viewModel.text, "mine")
        XCTAssertNil(backend.savedContents)
    }

    @MainActor
    func testRemoteFileEditorKeepACopyWritesNewPathNeverOriginal() async {
        let backend = RecordingRemoteEditorBackend(contents: Data("old".utf8))
        backend.existingPaths = ["/etc/app (Termex copy).conf"]
        let viewModel = makeEditor(backend)
        await viewModel.load()
        backend.loadHash = "changed"
        viewModel.text = "mine"
        await viewModel.save()
        XCTAssertEqual(viewModel.state, .conflict(.changedRemotely))

        let path = await viewModel.keepACopy()
        XCTAssertEqual(path, "/etc/app (Termex copy 2).conf")
        XCTAssertEqual(backend.allSavedPaths, ["/etc/app (Termex copy 2).conf"])
        XCTAssertEqual(viewModel.text, "mine")
        XCTAssertFalse(viewModel.hasUnsavedChanges)
    }

    @MainActor
    func testRemoteFileEditorKeepsCopiedBaselineByUTF8Bytes() async {
        let composed = "\u{00E9}"
        let decomposed = "e\u{0301}"
        for (copied, edited) in [(composed, decomposed), (decomposed, composed)] {
            let backend = RecordingRemoteEditorBackend(contents: Data("original".utf8))
            let viewModel = makeEditor(backend)
            await viewModel.load()
            backend.loadHash = "changed"
            viewModel.text = copied
            await viewModel.save()
            XCTAssertEqual(viewModel.state, .conflict(.changedRemotely))

            let path = await viewModel.keepACopy()
            XCTAssertNotNil(path)
            XCTAssertEqual(backend.savedContents, Data(copied.utf8))
            XCTAssertFalse(viewModel.hasUnsavedChanges)
            viewModel.text = edited
            XCTAssertTrue(viewModel.hasUnsavedChanges)
            viewModel.text = copied
            XCTAssertFalse(viewModel.hasUnsavedChanges)
        }
    }

    func testRemoteFileEditorCopyPathNaming() {
        XCTAssertEqual(RemoteFileEditorViewModel.copyPath(for: "/a/b.txt", index: 1), "/a/b (Termex copy).txt")
        XCTAssertEqual(RemoteFileEditorViewModel.copyPath(for: "/.bashrc", index: 1), "/.bashrc (Termex copy)")
        XCTAssertEqual(RemoteFileEditorViewModel.copyPath(for: "/a/Makefile", index: 3), "/a/Makefile (Termex copy 3)")
    }

    @MainActor
    func testRemoteFileEditorOverwriteAnywayOnlyFromConflict() async {
        let backend = RecordingRemoteEditorBackend(contents: Data("old".utf8))
        let viewModel = makeEditor(backend)
        await viewModel.load()
        viewModel.text = "mine"
        let early = await viewModel.overwriteAnyway()
        XCTAssertFalse(early)
        XCTAssertNil(backend.savedContents)

        backend.loadHash = "changed"
        await viewModel.save()
        let overwritten = await viewModel.overwriteAnyway()
        XCTAssertTrue(overwritten)
        XCTAssertEqual(backend.savedContents, Data("mine".utf8))
        XCTAssertEqual(viewModel.state, .loaded)
    }

    @MainActor
    func testRemoteFileEditorSaveFailureKeepsDraftAndBaseline() async {
        let backend = RecordingRemoteEditorBackend(contents: Data("old".utf8))
        let viewModel = makeEditor(backend)
        await viewModel.load()
        backend.saveError = NSError(domain: "T", code: 2)
        viewModel.text = "new"
        let saved = await viewModel.save()
        XCTAssertFalse(saved)
        XCTAssertEqual(viewModel.state, .loaded)
        XCTAssertEqual(viewModel.text, "new")
        XCTAssertEqual(viewModel.draft.contents, Data("old".utf8))
        XCTAssertEqual(viewModel.draft.originalHash, "old-hash")
        XCTAssertTrue(viewModel.hasUnsavedChanges)
    }

    @MainActor
    func testRemoteFileEditorSuccessfulSaveUpdatesBaseline() async {
        let backend = RecordingRemoteEditorBackend(contents: Data("old".utf8))
        let viewModel = makeEditor(backend)
        await viewModel.load()
        viewModel.text = "one"
        await viewModel.save()
        XCTAssertEqual(viewModel.draft.originalHash, "new-hash")
        XCTAssertEqual(viewModel.draft.contents, Data("one".utf8))

        // Remote still reports the old hash, so a second save must now conflict.
        viewModel.text = "two"
        await viewModel.save()
        XCTAssertEqual(viewModel.state, .conflict(.changedRemotely))
        XCTAssertEqual(backend.allSavedPaths.count, 1)
    }

    @MainActor
    func testRemoteFileEditorStaleLoadCompletionIsIgnored() async {
        let backend = RecordingRemoteEditorBackend(contents: Data("first".utf8))
        backend.loadHash = "first-hash"
        backend.gateNextLoad = true
        let viewModel = makeEditor(backend)

        let stale = Task { await viewModel.load() }
        while !backend.firstLoadStarted { await Task.yield() }
        backend.contents = Data("second".utf8)
        backend.loadHash = "second-hash"
        await viewModel.load()
        XCTAssertEqual(viewModel.text, "second")
        let baseline = viewModel.draft
        XCTAssertEqual(baseline.contents, Data("second".utf8))
        XCTAssertEqual(baseline.originalHash, "second-hash")

        backend.releaseGate()
        await stale.value
        XCTAssertEqual(viewModel.text, "second")
        XCTAssertEqual(viewModel.draft, baseline)
        XCTAssertEqual(viewModel.state, .loaded)
        XCTAssertFalse(viewModel.hasUnsavedChanges)

        // The kept baseline still matches the server, so a normal save finds no conflict.
        viewModel.text = "third"
        let saved = await viewModel.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(viewModel.state, .loaded)
        XCTAssertEqual(backend.savedContents, Data("third".utf8))
    }

    @MainActor
    func testRemoteFileEditorInvalidatedLoadDoesNotApply() async {
        let backend = RecordingRemoteEditorBackend(contents: Data("first".utf8))
        backend.gateNextLoad = true
        let viewModel = makeEditor(backend)
        let task = Task { await viewModel.load() }
        while !backend.firstLoadStarted { await Task.yield() }
        viewModel.invalidate()
        backend.releaseGate()
        await task.value
        XCTAssertEqual(viewModel.text, "")
        XCTAssertEqual(viewModel.state, .loading)
    }
}

private final class RecordingRemoteEditorBackend: RemoteFileEditorBackend, @unchecked Sendable {
    var contents: Data
    var loadHash = "old-hash"
    var loadHashOptional: String? {
        get { loadHash.isEmpty ? nil : loadHash }
        set { loadHash = newValue ?? "" }
    }
    var loadError: Error?
    var savedPath: String?
    var savedContents: Data?
    var allSavedPaths: [String] = []
    var saveError: Error?
    var existingPaths: Set<String> = []
    var gateNextLoad = false
    private(set) var firstLoadStarted = false
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false

    init(contents: Data) {
        self.contents = contents
    }

    func releaseGate() {
        released = true
        gate?.resume()
        gate = nil
    }

    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile {
        if gateNextLoad {
            gateNextLoad = false
            // Taken before the wait, as a slow server answer would be.
            let snapshot = RemoteEditDraft.LoadedFile(contents: contents, hash: loadHashOptional)
            firstLoadStarted = true
            if !released {
                await withCheckedContinuation { gate = $0 }
            }
            return snapshot
        }
        if let loadError { throw loadError }
        return RemoteEditDraft.LoadedFile(contents: contents, hash: loadHashOptional)
    }

    func saveFile(path: String, contents: Data) async throws -> String {
        if let saveError { throw saveError }
        savedPath = path
        savedContents = contents
        allSavedPaths.append(path)
        return "new-hash"
    }

    func saveNewFile(path: String, contents: Data) async throws -> String {
        if existingPaths.contains(path) { throw RemoteFileAlreadyExistsError(path: path) }
        return try await saveFile(path: path, contents: contents)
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

/// A public key blob with the layout of `type`. `seed` tells the keys apart.
private func hostKey(_ seed: String, type: String = "ssh-ed25519") -> Data {
    var blob = Data()
    blob.appendSSHString(Data(type.utf8))
    if type == "ssh-rsa" {
        blob.appendSSHString(Data([1, 0, 1]))
    }
    blob.appendSSHString(Data(SHA256.hash(data: Data(seed.utf8))))
    return blob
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

    func saveNewFile(path: String, contents: Data) async throws -> String { "" }

    func close() async {}
}

private final class StaticRemoteFileBrowserBackend: RemoteFileBrowserBackend, @unchecked Sendable {
    let entries: [SFTPClient.DirectoryEntry]

    init(entries: [SFTPClient.DirectoryEntry]) {
        self.entries = entries
    }

    func homeDirectory() async throws -> String { "/srv/app" }
    func listDirectory(_ path: String) async throws -> [SFTPClient.DirectoryEntry] { entries }
    func createDirectory(path: String) async throws {}
    func rename(oldPath: String, newPath: String) async throws {}
    func removeFile(path: String) async throws {}
    func removeDirectory(path: String) async throws {}
    func chmod(path: String, permissions: UInt32) async throws {}
    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile { .init(contents: Data(), hash: "") }
    func saveFile(path: String, contents: Data) async throws -> String { "" }
    func saveNewFile(path: String, contents: Data) async throws -> String { "" }
    func close() async {}
}

private actor RecordingRemoteFileBrowserBackend: RemoteFileBrowserBackend {
    struct ChmodRequest: Equatable, Sendable {
        let path: String
        let permissions: UInt32
    }

    private enum Error: LocalizedError {
        case boom

        var errorDescription: String? { "boom" }
    }

    private var entries: [SFTPClient.DirectoryEntry]
    private let failingPaths: Set<String>
    private(set) var removedFilePaths: [String] = []
    private(set) var removedDirectoryPaths: [String] = []
    private(set) var chmodRequests: [ChmodRequest] = []

    init(entries: [SFTPClient.DirectoryEntry], failingPaths: Set<String> = []) {
        self.entries = entries
        self.failingPaths = failingPaths
    }

    func homeDirectory() async throws -> String { "/srv/app" }

    func listDirectory(_ path: String) async throws -> [SFTPClient.DirectoryEntry] {
        entries
    }

    func createDirectory(path: String) async throws {}
    func rename(oldPath: String, newPath: String) async throws {}

    func removeFile(path: String) async throws {
        try remove(path: path, isDirectory: false)
    }

    func removeDirectory(path: String) async throws {
        try remove(path: path, isDirectory: true)
    }

    func chmod(path: String, permissions: UInt32) async throws {
        if failingPaths.contains(path) {
            throw Error.boom
        }
        chmodRequests.append(.init(path: path, permissions: permissions))
        entries = entries.map { entry in
            guard entry.path == path else { return entry }
            let mode = entry.isDirectory ? (0o040000 | permissions) : (0o100000 | permissions)
            return .init(
                filename: entry.filename,
                path: entry.path,
                longname: entry.longname,
                attrs: .init(size: entry.attrs.size, permissions: mode),
                kind: entry.kind
            )
        }
    }
    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile { .init(contents: Data(), hash: "") }
    func saveFile(path: String, contents: Data) async throws -> String { "" }
    func saveNewFile(path: String, contents: Data) async throws -> String { "" }
    func close() async {}

    func removedFilePathsSnapshot() -> [String] {
        removedFilePaths
    }

    func removedDirectoryPathsSnapshot() -> [String] {
        removedDirectoryPaths
    }

    func chmodRequestsSnapshot() -> [ChmodRequest] {
        chmodRequests
    }

    private func remove(path: String, isDirectory: Bool) throws {
        if failingPaths.contains(path) {
            throw Error.boom
        }
        entries.removeAll { $0.path == path }
        if isDirectory {
            removedDirectoryPaths.append(path)
        } else {
            removedFilePaths.append(path)
        }
    }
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
