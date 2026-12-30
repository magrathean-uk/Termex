import ConfigKit
import Foundation
import SSHCore
import SwiftData
import XCTest
@testable import Termex

@MainActor
final class SSHTrustAndConfigImportTests: XCTestCase {
    /// Their own, so that no prompt of the app is answered or dropped.
    private var prompts: KnownHostsPromptCoordinator!
    private var knownHosts: KnownHostsStore!

    override func setUp() async throws {
        try await super.setUp()
        keepLogLinesOutOfTheApp()
        let prompts = KnownHostsPromptCoordinator()
        self.prompts = prompts
        knownHosts = KnownHostsStore(promptCoordinator: prompts)
        addTeardownBlock { await prompts.resetForTesting() }
    }

    func testKnownHostsPromptCoordinatorCancelsOnlyCanceledDuplicateWaiter() async throws {
        let coordinator: KnownHostsPromptCoordinator = prompts

        let firstDecision = PromptCaller {
            await coordinator.requestDecision(
                hostname: "alpha.local",
                port: 22,
                fingerprint: "SHA256:first",
                keyType: "ssh-ed25519"
            )
        }
        defer { firstDecision.cancel() }

        try await coordinator.waitForCallers(1)
        let visibleRequest = try XCTUnwrap(coordinator.pendingRequest)

        let secondDecision = PromptCaller {
            await coordinator.requestDecision(
                hostname: "alpha.local",
                port: 22,
                fingerprint: "SHA256:first",
                keyType: "ssh-ed25519"
            )
        }
        defer { secondDecision.cancel() }

        try await coordinator.waitForCallers(2)
        secondDecision.cancel()

        let secondValue = try await secondDecision.value()
        XCTAssertFalse(secondValue)
        XCTAssertEqual(coordinator.waitingCallerCount, 1)
        XCTAssertEqual(coordinator.pendingRequest?.id, visibleRequest.id)

        coordinator.respond(to: visibleRequest, approved: true)

        let firstValue = try await firstDecision.value()
        XCTAssertTrue(firstValue)
        XCTAssertNil(coordinator.pendingRequest)
    }

    func testKnownHostsPromptCoordinatorCancellationAdvancesQueue() async throws {
        let coordinator: KnownHostsPromptCoordinator = prompts

        let firstDecision = PromptCaller {
            await coordinator.requestDecision(
                hostname: "alpha.local",
                port: 22,
                fingerprint: "SHA256:first",
                keyType: "ssh-ed25519"
            )
        }
        defer { firstDecision.cancel() }

        try await coordinator.waitForCallers(1)

        let secondDecision = PromptCaller {
            await coordinator.requestDecision(
                hostname: "beta.local",
                port: 22,
                fingerprint: "SHA256:second",
                keyType: "ssh-ed25519"
            )
        }
        defer { secondDecision.cancel() }

        try await coordinator.waitForCallers(2)
        XCTAssertEqual(coordinator.queuedRequestCount, 1)

        firstDecision.cancel()
        let firstValue = try await firstDecision.value()
        XCTAssertFalse(firstValue)

        let secondRequest = try XCTUnwrap(coordinator.pendingRequest)
        XCTAssertEqual(secondRequest.hostname, "beta.local")
        XCTAssertEqual(coordinator.queuedRequestCount, 0)

        coordinator.respond(to: secondRequest, approved: false)
        let secondValue = try await secondDecision.value()
        XCTAssertFalse(secondValue)
        XCTAssertNil(coordinator.pendingRequest)
    }

    func testResolveEndpointRecordsRejectsMatchingDuplicateWhenCanonicalFingerprintDiffers() {
        let canonical = KnownHostRecord(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            hostname: "example.com",
            port: 22,
            keyFingerprint: "SHA256:canonical",
            keyType: "ssh-ed25519",
            createdAt: Date(timeIntervalSince1970: 10)
        )
        let duplicate = KnownHostRecord(
            id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            hostname: "example.com",
            port: 22,
            keyFingerprint: "SHA256:duplicate",
            keyType: "ssh-ed25519",
            createdAt: Date(timeIntervalSince1970: 20)
        )

        let resolution = KnownHostsStore.resolveEndpointRecords(
            [duplicate, canonical],
            receivedFingerprint: "SHA256:duplicate"
        )

        XCTAssertNil(resolution.matchedRecord)
        XCTAssertEqual(resolution.canonicalRecord?.id, canonical.id)
        XCTAssertEqual(resolution.duplicateRecords.map(\.id), [duplicate.id])
    }

    func testKnownHostsStoreCleansDuplicateRecordsWhenCanonicalFingerprintMatches() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let canonicalID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let duplicateID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        context.insert(
            KnownHostRecord(
                id: canonicalID,
                hostname: "example.com",
                port: 22,
                keyFingerprint: "SHA256:canonical",
                keyType: "ssh-rsa",
                createdAt: Date(timeIntervalSince1970: 10)
            )
        )
        context.insert(
            KnownHostRecord(
                id: duplicateID,
                hostname: "example.com",
                port: 22,
                keyFingerprint: "SHA256:canonical",
                keyType: "ssh-ed25519",
                createdAt: Date(timeIntervalSince1970: 20)
            )
        )
        try context.save()

        try await knownHosts.validate(
            KnownHostTrustRequest(
                hostname: "example.com",
                port: 22,
                fingerprint: "SHA256:canonical",
                keyType: "ssh-ed25519"
            ),
            container: container
        )

        let records = try context.fetch(FetchDescriptor<KnownHostRecord>()).sorted {
            $0.createdAt < $1.createdAt
        }
        XCTAssertEqual(records.map(\.id), [canonicalID])
        XCTAssertEqual(records.first?.keyType, "ssh-ed25519")
    }

    /// Hostnames match case-insensitively; ports match exactly. A pinned key for `Example.COM`
    /// governs `example.com`, a different key under another spelling is a mismatch (never a new
    /// TOFU prompt), and removal finds the record whatever the spelling.
    func testKnownHostsStoreMatchesHostnameCaseInsensitivelyAndPortExactly() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        context.insert(
            KnownHostRecord(
                hostname: "Example.COM",
                port: 22,
                keyFingerprint: "SHA256:pinned",
                keyType: "ssh-ed25519"
            )
        )
        try context.save()

        try await knownHosts.validate(
            KnownHostTrustRequest(hostname: "example.com", port: 22, fingerprint: "SHA256:pinned", keyType: "ssh-ed25519"),
            container: container
        )
        XCTAssertNil(prompts.pendingRequest)
        XCTAssertEqual(try context.fetch(FetchDescriptor<KnownHostRecord>()).count, 1)

        do {
            try await knownHosts.validate(
                KnownHostTrustRequest(hostname: "EXAMPLE.com", port: 22, fingerprint: "SHA256:other", keyType: "ssh-ed25519"),
                container: container
            )
            XCTFail("A different key under another hostname spelling must be a mismatch")
        } catch KnownHostsError.keyMismatch {
        }
        XCTAssertNil(prompts.pendingRequest)

        // Another port is another endpoint: the pin for port 22 does not cover it.
        let otherPort = Task {
            try await knownHosts.validate(
                KnownHostTrustRequest(hostname: "example.com", port: 2222, fingerprint: "SHA256:other", keyType: "ssh-ed25519"),
                container: container
            )
        }
        defer { otherPort.cancel() }
        for _ in 0..<200 where prompts.pendingRequest == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let request = try XCTUnwrap(prompts.pendingRequest, "port 2222 must be unpinned")
        prompts.respond(to: request, approved: false)
        do {
            try await otherPort.value
            XCTFail("The prompt was declined")
        } catch KnownHostsError.trustDenied {
        }

        try await knownHosts.removeEntry(hostname: "EXAMPLE.COM", port: 22, container: container)
        XCTAssertTrue(try context.fetch(FetchDescriptor<KnownHostRecord>()).isEmpty)
    }

    func testSSHFPMismatchBlocksTrust() async throws {
        let container = try makeContainer()
        let fingerprint = "SHA256:\(Data([0xAA, 0xBB]).base64EncodedString())"
        let resolver = StaticSSHFPResolver(records: [
            SSHFPRecord(algorithm: 4, fingerprintType: 2, fingerprintHex: "ccdd")
        ])

        do {
            try await KnownHostsStore.shared.validate(
                KnownHostTrustRequest(
                    hostname: "dns.example.com",
                    port: 22,
                    fingerprint: fingerprint,
                    keyType: "ssh-ed25519"
                ),
                container: container,
                sshfpPolicy: SSHFPPolicy(resolver: resolver)
            )
            XCTFail("Expected SSHFP mismatch")
        } catch let error as SSHFPError {
            XCTAssertEqual(error, .mismatch(hostname: "dns.example.com"))
        }
        XCTAssertNil(KnownHostsPromptCoordinator.shared.pendingRequest)
    }

    func testOrderedKeyRecordsKeepsExplicitSelectionExclusive() {
        let records = makeKeyRecords(names: ["a", "b", "c", "d", "e"])

        XCTAssertEqual(
            orderedKeyRecords(
                records: records,
                identitiesOnly: true,
                preferredKeyIDs: ["b"]
            ).map(\.keychainID),
            ["b"]
        )
        XCTAssertEqual(
            orderedKeyRecords(
                records: records,
                identitiesOnly: false,
                preferredKeyIDs: ["b"]
            ).map(\.keychainID),
            ["b"]
        )
        XCTAssertEqual(
            orderedKeyRecords(
                records: records,
                identitiesOnly: false,
                preferredKeyIDs: []
            ).map(\.keychainID),
            ["a", "b", "c", "d"]
        )
        XCTAssertTrue(
            orderedKeyRecords(
                records: records,
                identitiesOnly: true,
                preferredKeyIDs: []
            ).isEmpty
        )
    }

    func testMatchedKeysKeepTheOrderOfTheConfigLines() {
        let config = ResolvedHostConfig(
            hostAlias: "prod",
            hostName: "prod.example.com",
            identityFiles: ["~/.ssh/work", "~/.ssh/personal"]
        )

        XCTAssertEqual(
            matchingImportedKeyIDs(for: config, records: makeKeyRecords(names: ["personal", "work"])),
            ["work", "personal"]
        )
    }

    func testProxyJumpTokenWithAnIPv6Address() {
        let full = parseProxyJumpToken("ops@[2001:db8::1]:2222")
        XCTAssertEqual(full.user, "ops")
        XCTAssertEqual(full.host, "2001:db8::1")
        XCTAssertEqual(full.port, 2222)

        let addressOnly = parseProxyJumpToken("[2001:db8::1]")
        XCTAssertNil(addressOnly.user)
        XCTAssertEqual(addressOnly.host, "2001:db8::1")
        XCTAssertNil(addressOnly.port)
    }

    func testImportedKeyNameWithoutExtensionMatchesItsIdentityFile() {
        let config = ResolvedHostConfig(
            hostAlias: "prod",
            hostName: "prod.example.com",
            identityFiles: ["~/.ssh/bastion.pem", "~/.ssh/id_ed25519.work", "none"]
        )
        // The import drops the extension, so id_ed25519 may be any key of that name.
        let imported = makeKeyRecords(names: ["bastion", "id_ed25519"])
        XCTAssertEqual(matchingImportedKeyIDs(for: config, records: imported), ["bastion"])
        XCTAssertEqual(
            unmatchedIdentityFilePaths(config: config, records: imported),
            ["~/.ssh/id_ed25519.work"]
        )

        let withFullName = makeKeyRecords(names: ["bastion", "bastion.pem", "id_ed25519.work"])
        XCTAssertEqual(
            matchingImportedKeyIDs(for: config, records: withFullName),
            ["bastion.pem", "id_ed25519.work"]
        )
    }

    func testConfigOnlyHopWithoutIdentityFileSelectsImportedDefaultKey() {
        let records = ["a-one", "a-two", "a-three", "a-four"].map {
            KeyRecord(name: $0, keyType: "ssh-ed25519", keychainID: "unrelated-" + $0)
        } + [KeyRecord(name: "id_ed25519", keyType: "ssh-ed25519", keychainID: "imported-id_ed25519")]
        let hop = ResolvedHostConfig(hostAlias: "bastion", hostName: "bastion.example.com")
        XCTAssertTrue(hop.identityFiles.isEmpty)
        XCTAssertFalse(hop.identityFilesForKeyMatching.isEmpty)
        XCTAssertEqual(preferredKeyIDs(from: hop, records: records), ["imported-id_ed25519"])
        XCTAssertEqual(unmatchedIdentityFilePaths(config: hop, records: records), [])
    }

    func testDefaultKeyNameNeverReplacesTheTickedKey() {
        // What the resolver returns for every host once any config is imported.
        let unrelated = ResolvedHostConfig(hostAlias: "prod", hostName: "prod.example.com")
        let records = makeKeyRecords(names: ["id_ed25519", "work", "default"])
        let server = ServerProfile(name: "prod", hostname: "prod.example.com", username: "deploy")

        XCTAssertTrue(unrelated.identityFiles.isEmpty)
        XCTAssertFalse(unrelated.identityFilesForKeyMatching.isEmpty)
        XCTAssertEqual(preferredKeyIDs(from: unrelated, records: records), ["id_ed25519"])
        XCTAssertEqual(unmatchedIdentityFilePaths(config: unrelated, records: records), [])

        server.preferredKeyIDs = ["work"]
        XCTAssertEqual(
            preferredKeyIDs(
                from: unrelated, server: ServerSnapshot(server: server), records: records, globalDefaultKeyID: "default"
            ),
            ["work"]
        )

        server.preferredKeyIDs = []
        XCTAssertEqual(
            preferredKeyIDs(
                from: unrelated, server: ServerSnapshot(server: server), records: records, globalDefaultKeyID: "default"
            ),
            ["default", "id_ed25519"]
        )
    }

    func testEffectivePreferredKeyIDsPutsTickedKeysBeforeConfigMatches() {
        let config = ResolvedHostConfig(
            hostAlias: "prod",
            hostName: "prod.example.com",
            identityFiles: ["/Users/test/.ssh/work"]
        )
        let records = makeKeyRecords(names: ["work", "other"])
        let server = ServerSnapshot(
            id: UUID(),
            name: "prod",
            hostname: "prod.example.com",
            port: 22,
            username: "root",
            passwordKeychainID: nil,
            authMode: .key,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHostID: nil
        )

        XCTAssertEqual(
            effectivePreferredKeyIDs(
                manuallySelected: [],
                config: config,
                server: server,
                records: records
            ),
            ["work"]
        )
        XCTAssertEqual(
            effectivePreferredKeyIDs(
                manuallySelected: ["other"],
                config: config,
                server: server,
                records: records
            ),
            ["other", "work"]
        )
        XCTAssertEqual(
            effectivePreferredKeyIDs(
                manuallySelected: ["other", "work"],
                config: config,
                server: server,
                records: records
            ),
            ["work", "other"]
        )
    }

    func testRejectedImportKeepsTheCurrentConfigAndLeavesNoCopy() throws {
        let sshConfig = try makeSSHConfigFixture()
        try sshConfig.importConfig("Host prod\n  HostName prod.internal\n")

        let marker = "synthetic-file-body"
        let label = "OPENSSH PRIVATE KEY"
        for text in ["-----BEGIN \(label)-----\n\(marker)\n-----END \(label)-----\n", "# \(marker)\n", "User \(marker)\n"] {
            let rejected = try sshConfig.writeSource(text)
            XCTAssertThrowsError(try ConfigStore.saveBookmark(for: rejected, storage: sshConfig.storage), text)
        }

        XCTAssertEqual(try ConfigStore.resolveHost("prod", storage: sshConfig.storage)?.hostName, "prod.internal")
        let stored = sshConfig.storage.directory
        for file in try FileManager.default.contentsOfDirectory(at: stored, includingPropertiesForKeys: nil) {
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains(marker), file.lastPathComponent)
        }
    }

    func testCertificateImportRejectsInvalidOpenSSHCertificate() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        XCTAssertThrowsError(
            try CertificateImportService.importCertificate(
                name: "bad",
                certText: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBadPublicKeyOnly user@example",
                modelContext: context
            )
        ) { error in
            XCTAssertEqual(
                UserFacingMessage.certificateImport(error),
                "This file is not a valid OpenSSH certificate. Import an OpenSSH certificate ending in -cert-v01@openssh.com."
            )
        }

        let certificates = try context.fetch(FetchDescriptor<CertificateRecord>())
        XCTAssertTrue(certificates.isEmpty)
    }

    func testOnlyValidCertificatesAreOfferedNewestFirst() async throws {
        let expired = try makeCertificateRecord(serial: 1, hours: -48 ..< -24, signer: "ca")
        let older = try makeCertificateRecord(serial: 2, hours: -2 ..< 1, signer: "ca")
        let newest = try makeCertificateRecord(serial: 3, hours: -1 ..< 24, signer: "ca")
        let foreign = try makeCertificateRecord(serial: 4, hours: -3 ..< 24, signer: "other-ca")
        let all = [expired, older, newest, foreign]

        var serials = await offeredCertificateSerials(all, ticked: [])
        XCTAssertEqual(serials, [3, 2, 4, nil])
        // Renewed by the same authority, so the ticked but expired certificate has a successor.
        serials = await offeredCertificateSerials(all, ticked: [expired.id])
        XCTAssertEqual(serials, [3, 2, nil])
        serials = await offeredCertificateSerials(all, ticked: [foreign.id])
        XCTAssertEqual(serials, [4, nil])
        // The device clock may be wrong, so the newest is still tried.
        let justExpired = try makeCertificateRecord(serial: 5, hours: -24 ..< -1, signer: "ca")
        serials = await offeredCertificateSerials([expired, justExpired], ticked: [])
        XCTAssertEqual(serials, [5, nil])
    }

    func testJumpHostKnownOnlyToTheConfigIsOfferedTheKeyCertificate() async throws {
        let sshConfig = try makeSSHConfigFixture()
        try sshConfig.importConfig("""
        Host target
          HostName target.example
          ProxyJump bastion
        Host bastion
          HostName bastion.example
          IdentityFile ~/.ssh/bastion_key
        """)

        let context = ModelContext(try makeContainer())
        let certificate = try makeCertificateRecord(serial: 1, hours: -1 ..< 1, signer: "ca")
        let key = KeyRecord(name: "bastion_key", keyType: "ssh-ed25519", keychainID: "bastion_key")
        key.certificateIDs = [certificate.id]
        context.insert(certificate)
        context.insert(key)
        try context.save()

        let server = ServerSnapshot(
            server: ServerProfile(name: "target", hostname: "target.example", username: "deploy")
        )
        let outcome = try await resolveProxyHops(
            from: resolveConfig(for: server, configStorage: sshConfig.storage),
            server: server,
            context: context,
            keyResolver: KeyMaterialResolver(secureStore: makeKeyStore()) { _ in nil },
            configStorage: sshConfig.storage
        )

        guard case .keys(let materials)? = outcome.hops.first?.authentication else {
            return XCTFail("Expected key authentication.")
        }
        XCTAssertEqual(materials.map { $0.certifiedKey != nil }, [true, false])
    }

    /// Issue #41: the ProxyJump user and port narrow the match; an endpoint match beats a
    /// name-only match, which is still the fallback for a bare alias.
    func testResolveJumpHostIDPrefersEndpointMatchOverNameOnlyMatch() {
        let rootID = UUID(uuidString: "44444444-4444-4444-4444-444444444441")!
        let jumpID = UUID(uuidString: "44444444-4444-4444-4444-444444444442")!
        let aliasID = UUID(uuidString: "44444444-4444-4444-4444-444444444443")!
        let servers = [
            ServerProfile(id: aliasID, name: "bastion.example.com", hostname: "10.0.0.9", port: 22, username: "ops"),
            ServerProfile(id: rootID, name: "Bastion root", hostname: "bastion.example.com", port: 22, username: "root"),
            ServerProfile(id: jumpID, name: "Bastion jump", hostname: "Bastion.Example.com", port: 2222, username: "Jump"),
        ]

        func resolve(_ token: String, _ candidates: [ServerProfile] = servers) -> UUID? {
            SSHConfigImportSupport.resolveJumpHostID(from: [token], availableServers: candidates, configLookup: { _ in nil })
        }

        // Same hostname, user and port pick the matching profile (case-insensitive host, exact user).
        XCTAssertEqual(resolve("Jump@bastion.example.com:2222"), jumpID)
        XCTAssertEqual(resolve("Jump@BASTION.example.com:2222"), jumpID)
        XCTAssertNil(resolve("jump@bastion.example.com:2222"))
        XCTAssertEqual(resolve("root@bastion.example.com"), rootID)
        XCTAssertEqual(resolve("bastion.example.com:2222"), jumpID)
        // A bare hostname with an endpoint match beats the earlier profile that only shares the name.
        XCTAssertEqual(resolve("bastion.example.com"), rootID)
        // A bare alias still resolves by name when nothing matches the endpoint.
        XCTAssertEqual(resolve("Bastion jump"), jumpID)
        // The name fallback never links a profile whose user or port contradicts the token.
        XCTAssertNil(resolve("nobody@bastion.example.com:2022"))
        XCTAssertNil(resolve("ops@bastion.example.com:2022"))
        XCTAssertEqual(resolve("ops@bastion.example.com:22", [servers[0]]), aliasID)
        XCTAssertEqual(resolve("bastion.example.com", [servers[0]]), aliasID)
        // Equal endpoint candidates keep the first-match order.
        let twinID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
        let twins = [
            ServerProfile(id: twinID, name: "Twin A", hostname: "twin.example.com", port: 22, username: "deploy"),
            ServerProfile(name: "Twin B", hostname: "twin.example.com", port: 22, username: "deploy"),
        ]
        XCTAssertEqual(resolve("deploy@twin.example.com", twins), twinID)
        // A hostname match whose user or port differs is not linked by guess.
        let lone = [ServerProfile(name: "Lone", hostname: "lone.example.com", port: 22, username: "bob")]
        XCTAssertNil(resolve("alice@lone.example.com:2222", lone))
        XCTAssertNil(resolve("lone.example.com:2222", lone))
    }

    func testSSHConfigExportKeepsSecretsOutAndIncludesForwards() throws {
        let jumpID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let jump = ServerProfile(
            id: jumpID,
            name: "Jump",
            hostname: "jump.example.com",
            port: 2200,
            username: "jump"
        )
        let prod = ServerProfile(
            name: "Prod Host",
            hostname: "prod.example.com",
            port: 2222,
            username: "deploy",
            passwordKeychainID: "secret-id",
            identitiesOnly: true,
            jumpHostID: jumpID,
            agentForwardingOverride: true
        )
        prod.portForwards = [
            PortForwardConfig(type: .local, bindAddress: "127.0.0.1", bindPort: 8080, targetAddress: "127.0.0.1", targetPort: 80)
        ]

        let config = SSHConfigImportSupport.exportConfig(servers: [prod, jump])

        let blocks = config.components(separatedBy: "\n\n")
        let prodLines = try XCTUnwrap(blocks.first { $0.hasPrefix("Host Prod-Host\n") }).split(separator: "\n")
        let jumpLines = try XCTUnwrap(blocks.first { $0.hasPrefix("Host Jump\n") }).split(separator: "\n")
        XCTAssertTrue(prodLines.contains("  HostName prod.example.com"))
        XCTAssertTrue(jumpLines.contains("  HostName jump.example.com"))
        for option in ["  ForwardAgent yes", "  IdentitiesOnly yes"] {
            XCTAssertEqual(prodLines.filter { $0 == option }.count, 1, config)
            XCTAssertFalse(jumpLines.contains(Substring(option)), config)
        }
        XCTAssertTrue(prodLines.contains("  ProxyJump jump@jump.example.com:2200"))
        XCTAssertTrue(prodLines.contains("  LocalForward 127.0.0.1:8080 127.0.0.1:80"))
        XCTAssertFalse(config.contains("secret-id"))
    }

    private func makeKeyRecords(names: [String]) -> [KeyRecord] {
        names.map { name in
            KeyRecord(
                name: name,
                keyType: "ed25519",
                keychainID: name
            )
        }
    }

    /// The fixture certificate under another serial number. Only a server checks its signature.
    private func makeCertificateRecord(serial: UInt8, hours: Range<Double>, signer: String) throws -> CertificateRecord {
        var data = try XCTUnwrap(OpenSSHPublicKeyParser.parse(makeOpenSSHCertificateFixture().certificateText)).data
        // Three SSH strings of 32 bytes (type, nonce, public key) stand before the 8-byte serial.
        data[data.startIndex + 3 * (4 + 32) + 7] = serial
        return CertificateRecord(
            name: "certificate \(serial)",
            certType: "ssh-ed25519-cert-v01@openssh.com",
            publicKeyData: data,
            validAfter: Date(timeIntervalSinceNow: hours.lowerBound * 3600),
            validBefore: Date(timeIntervalSinceNow: hours.upperBound * 3600),
            signerKeyID: signer
        )
    }

    /// The serial numbers of the certificates offered for one key, in order; nil is the bare key.
    private func offeredCertificateSerials(_ certificates: [CertificateRecord], ticked: [UUID]) async -> [Int?] {
        let key = KeyRecord(name: "work", keyType: "ssh-ed25519", keychainID: "work")
        key.certificateIDs = certificates.map(\.id)
        let result = await KeyMaterialResolver(secureStore: makeKeyStore()) { _ in nil }.loadKeyMaterials(
            records: [key],
            certificateLookup: Dictionary(uniqueKeysWithValues: certificates.map { ($0.id, $0) }),
            identitiesOnly: false,
            preferredKeyIDs: [],
            preferredCertificateIDs: ticked
        )
        return result.materials.map { material -> Int? in
            guard let certificate = material.certifiedKey else { return nil }
            let description = String(reflecting: certificate)
            return (1...9).first { description.contains("serial: \($0),") } ?? 0
        }
    }

    /// Returns the same usable key for every id.
    private func makeKeyStore() -> SecureStoreAdapter {
        let key = KeyGenerator.generateEd25519().privateKey
        return SecureStoreAdapter(
            read: { _ in key },
            presenceStatus: { _ in .present },
            save: { _, _ in }, delete: { _ in }
        )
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

    private func makeOpenSSHCertificateFixture() -> (userPublicKey: String, certificateText: String) {
        let userPublicKey = """
        ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAID601iXLwG17idO07JY97IculkPogOTke9+IHMA1ooe/ termex-user
        """
        let certificateText = """
        ssh-ed25519-cert-v01@openssh.com AAAAIHNzaC1lZDI1NTE5LWNlcnQtdjAxQG9wZW5zc2guY29tAAAAIJGGSkOzsXqyP86iSKAz6GD3b7Le6dfMF8/rbGgRJlU7AAAAID601iXLwG17idO07JY97IculkPogOTke9+IHMA1ooe/AAAAAAAAAAAAAAABAAAAC3Rlcm1leC10ZXN0AAAAEgAAAAZkZXBsb3kAAAAEcm9vdAAAAABqOrccAAAAAGo8CN0AAAAAAAAAggAAABVwZXJtaXQtWDExLWZvcndhcmRpbmcAAAAAAAAAF3Blcm1pdC1hZ2VudC1mb3J3YXJkaW5nAAAAAAAAABZwZXJtaXQtcG9ydC1mb3J3YXJkaW5nAAAAAAAAAApwZXJtaXQtcHR5AAAAAAAAAA5wZXJtaXQtdXNlci1yYwAAAAAAAAAAAAAAMwAAAAtzc2gtZWQyNTUxOQAAACAwtrhaR6VTIPkhgLyLRwKUoUiu1t+FWfntBo6hc1FwPQAAAFMAAAALc3NoLWVkMjU1MTkAAABAlDXXxDaAW+2NNxi36t9wIcGUNEglDeGHBZmU7NO8fyZg2p2RFMVonLAnmliDMe0dhEt3WIkH/M1SdHwvgjIYCA== termex-user
        """
        return (userPublicKey, certificateText)
    }

    private func waitFor(timeout: TimeInterval = 1.0, condition: @MainActor @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }
}

private struct StaticSSHFPResolver: SSHFPResolving {
    var allRecords: [SSHFPRecord]

    init(records: [SSHFPRecord]) {
        self.allRecords = records
    }

    func records(hostname: String) async throws -> [SSHFPRecord] {
        _ = hostname
        return allRecords
    }
}

private extension KnownHostsPromptCoordinator {
    func requestDecision(hostname: String, port: Int, fingerprint: String, keyType: String) async -> Bool {
        await requestDecision(for: KnownHostTrustRequest(
            hostname: hostname, port: port, fingerprint: fingerprint, keyType: keyType
        ))
    }
}
