import ConfigKit
import Foundation
import SwiftData
import XCTest
@testable import Termex

@MainActor
final class SSHTrustAndConfigImportTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        KnownHostsPromptCoordinator.shared.resetForTesting()
    }

    func testKnownHostsPromptCoordinatorQueuesOneVisibleRequestAtATime() async {
        let coordinator = KnownHostsPromptCoordinator.shared

        let firstDecision = Task {
            await coordinator.requestDecision(
                hostname: "alpha.local",
                port: 22,
                fingerprint: "SHA256:first",
                keyType: "ssh-ed25519"
            )
        }

        await Task.yield()

        let firstRequest = try! XCTUnwrap(coordinator.pendingRequest)
        XCTAssertEqual(firstRequest.hostname, "alpha.local")

        let secondDecision = Task {
            await coordinator.requestDecision(
                hostname: "beta.local",
                port: 22,
                fingerprint: "SHA256:second",
                keyType: "ssh-ed25519"
            )
        }

        await Task.yield()
        XCTAssertEqual(coordinator.queuedRequestCount, 1)

        coordinator.respond(to: firstRequest, approved: true)
        let resolvedFirst = await firstDecision.value
        XCTAssertTrue(resolvedFirst)

        let secondRequest = try! XCTUnwrap(coordinator.pendingRequest)
        XCTAssertEqual(secondRequest.hostname, "beta.local")
        XCTAssertEqual(coordinator.queuedRequestCount, 0)

        coordinator.respond(to: secondRequest, approved: false)
        let resolvedSecond = await secondDecision.value
        XCTAssertFalse(resolvedSecond)
        XCTAssertNil(coordinator.pendingRequest)
    }

    func testKnownHostsPromptCoordinatorCoalescesDuplicateRequests() async {
        let coordinator = KnownHostsPromptCoordinator.shared

        let firstDecision = Task {
            await coordinator.requestDecision(
                hostname: "alpha.local",
                port: 22,
                fingerprint: "SHA256:first",
                keyType: "ssh-ed25519"
            )
        }

        await Task.yield()
        let visibleRequest = try! XCTUnwrap(coordinator.pendingRequest)

        let secondDecision = Task {
            await coordinator.requestDecision(
                hostname: "alpha.local",
                port: 22,
                fingerprint: "SHA256:first",
                keyType: "ssh-ed25519"
            )
        }

        await Task.yield()
        XCTAssertEqual(coordinator.pendingRequest?.id, visibleRequest.id)
        XCTAssertEqual(coordinator.queuedRequestCount, 0)

        coordinator.respond(to: visibleRequest, approved: true)

        let firstValue = await firstDecision.value
        let secondValue = await secondDecision.value
        XCTAssertTrue(firstValue)
        XCTAssertTrue(secondValue)
        XCTAssertNil(coordinator.pendingRequest)
    }

    func testKnownHostsPromptCoordinatorPublishesClearedSnapshotBeforeResumingDecision() async {
        let coordinator = KnownHostsPromptCoordinator.shared
        var snapshots: [KnownHostTrustSnapshot] = []
        let observer = Task { @MainActor in
            for await snapshot in coordinator.observeTrustSnapshots() {
                snapshots.append(snapshot)
                if snapshot.activePrompt == nil,
                   case .resolved = snapshot.latestEvent {
                    break
                }
            }
        }
        await Task.yield()

        let decision = Task {
            await coordinator.requestDecision(
                hostname: "jump.local",
                port: 2222,
                fingerprint: "SHA256:jump",
                keyType: "ssh-ed25519"
            )
        }

        let didShowPrompt = await waitForPrompt()
        XCTAssertTrue(didShowPrompt)
        let visibleRequest = try! XCTUnwrap(coordinator.pendingRequest)

        coordinator.respond(to: visibleRequest, approved: true)

        let decisionValue = await decision.value
        XCTAssertTrue(decisionValue)
        let didPublishClearedSnapshot = await waitFor {
            snapshots.contains { snapshot in
                guard snapshot.activePrompt == nil,
                      case .resolved = snapshot.latestEvent
                else {
                    return false
                }
                return true
            }
        }
        XCTAssertTrue(didPublishClearedSnapshot)
        observer.cancel()
    }

    func testKnownHostsPromptCoordinatorRaceUnder10ConcurrentCallers() async {
        // A6 lock-in: 10 concurrent connect-equivalent calls for the SAME
        // host must coalesce onto exactly one visible prompt; one user
        // decision must resolve all 10 callers with the same value. The
        // coordinator is `@MainActor @Observable` and its requestDecision
        // closure body is synchronous (no awaits inside the
        // `withCheckedContinuation` setup), so concurrent callers serialize
        // on main actor and the matchingRequest dedup catches duplicates.
        // This test pins that contract so a future "simplification" can't
        // open a race window between matchingRequest() and queue.append().
        let coordinator = KnownHostsPromptCoordinator.shared

        let request = KnownHostTrustRequest(
            hostname: "race.local",
            port: 22,
            fingerprint: "SHA256:racefingerprint",
            keyType: "ssh-ed25519"
        )

        var decisions: [Task<Bool, Never>] = []
        for _ in 0..<10 {
            decisions.append(Task {
                await coordinator.requestDecision(for: request)
            })
        }

        // Yield enough times for all 10 tasks to enter the coordinator and
        // either create or join the prompt request.
        for _ in 0..<10 { await Task.yield() }

        let visibleRequest = try! XCTUnwrap(coordinator.pendingRequest)
        XCTAssertEqual(coordinator.pendingRequest?.id, visibleRequest.id)
        XCTAssertEqual(
            coordinator.queuedRequestCount,
            0,
            "All 10 concurrent same-host calls must coalesce onto the visible request; observed \(coordinator.queuedRequestCount) queued."
        )

        coordinator.respond(to: visibleRequest, approved: true)

        var values: [Bool] = []
        for task in decisions {
            values.append(await task.value)
        }
        XCTAssertEqual(values.count, 10)
        XCTAssertTrue(
            values.allSatisfy { $0 },
            "All 10 callers must receive the same approved=true response; observed: \(values)"
        )
        XCTAssertNil(coordinator.pendingRequest)
    }

    func testKnownHostsPromptCoordinatorCancelsOnlyCanceledDuplicateWaiter() async {
        let coordinator = KnownHostsPromptCoordinator.shared

        let firstDecision = Task {
            await coordinator.requestDecision(
                hostname: "alpha.local",
                port: 22,
                fingerprint: "SHA256:first",
                keyType: "ssh-ed25519"
            )
        }

        await Task.yield()
        let visibleRequest = try! XCTUnwrap(coordinator.pendingRequest)

        let secondDecision = Task {
            await coordinator.requestDecision(
                hostname: "alpha.local",
                port: 22,
                fingerprint: "SHA256:first",
                keyType: "ssh-ed25519"
            )
        }

        await Task.yield()
        secondDecision.cancel()

        let secondValue = await secondDecision.value
        XCTAssertFalse(secondValue)
        XCTAssertEqual(coordinator.pendingRequest?.id, visibleRequest.id)

        coordinator.respond(to: visibleRequest, approved: true)

        let firstValue = await firstDecision.value
        XCTAssertTrue(firstValue)
        XCTAssertNil(coordinator.pendingRequest)
    }

    func testKnownHostsPromptCoordinatorCancellationAdvancesQueue() async {
        let coordinator = KnownHostsPromptCoordinator.shared

        let firstDecision = Task {
            await coordinator.requestDecision(
                hostname: "alpha.local",
                port: 22,
                fingerprint: "SHA256:first",
                keyType: "ssh-ed25519"
            )
        }

        await Task.yield()

        let secondDecision = Task {
            await coordinator.requestDecision(
                hostname: "beta.local",
                port: 22,
                fingerprint: "SHA256:second",
                keyType: "ssh-ed25519"
            )
        }

        await Task.yield()
        XCTAssertEqual(coordinator.queuedRequestCount, 1)

        firstDecision.cancel()
        let firstValue = await firstDecision.value
        XCTAssertFalse(firstValue)

        let secondRequest = try! XCTUnwrap(coordinator.pendingRequest)
        XCTAssertEqual(secondRequest.hostname, "beta.local")
        XCTAssertEqual(coordinator.queuedRequestCount, 0)

        coordinator.respond(to: secondRequest, approved: false)
        let secondValue = await secondDecision.value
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

        try await KnownHostsStore.shared.validate(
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

    func testSSHFPMatchPersistsTrustWithoutPrompt() async throws {
        let container = try makeContainer()
        let fingerprint = "SHA256:\(Data([0xAA, 0xBB]).base64EncodedString())"
        let resolver = StaticSSHFPResolver(records: [
            SSHFPRecord(algorithm: 4, fingerprintType: 2, fingerprintHex: "aabb")
        ])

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

        XCTAssertNil(KnownHostsPromptCoordinator.shared.pendingRequest)
        let records = try ModelContext(container).fetch(FetchDescriptor<KnownHostRecord>())
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.keyFingerprint, fingerprint)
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

    func testSSHFPNoRecordContinuesNormalKnownHostFlow() async throws {
        let container = try makeContainer()
        let resolver = StaticSSHFPResolver(records: [])
        let decision = Task {
            try await KnownHostsStore.shared.validate(
                KnownHostTrustRequest(
                    hostname: "plain.example.com",
                    port: 22,
                    fingerprint: "SHA256:plain",
                    keyType: "ssh-ed25519"
                ),
                container: container,
                sshfpPolicy: SSHFPPolicy(resolver: resolver)
            )
        }

        let didShowPrompt = await waitForPrompt()
        XCTAssertTrue(didShowPrompt)
        let request = try XCTUnwrap(KnownHostsPromptCoordinator.shared.pendingRequest)
        XCTAssertEqual(request.hostname, "plain.example.com")
        KnownHostsPromptCoordinator.shared.respond(to: request, approved: true)
        try await decision.value
    }

    func testKnownHostsValidatorDefaultsToLiveSSHFPResolver() throws {
        let container = try makeContainer()
        let validator = KnownHostsValidator(container: container)

        XCTAssertTrue(validator.usesLiveSSHFPResolver)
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

    func testMatchingImportedKeyIDsUsesIdentityFileBasenames() {
        let config = ResolvedHostConfig(
            hostAlias: "prod",
            hostName: "prod.example.com",
            identityFiles: ["/Users/test/.ssh/work", "~/.ssh/personal"]
        )
        let records = makeKeyRecords(names: ["work", "personal", "other"])

        XCTAssertEqual(
            matchingImportedKeyIDs(for: config, records: records),
            ["work", "personal"]
        )
    }

    func testEffectivePreferredKeyIDsUsesConfigMatchesBeforeManualSelection() {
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
            ["work"]
        )
    }

    func testSSHConfigImportSurvivesOriginalFolderRemoval() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            ConfigStore.clearBookmark()
            try? FileManager.default.removeItem(at: directory)
        }

        let included = directory.appendingPathComponent("hosts.conf")
        try """
        Host prod
          HostName prod.internal
          User deploy
          Port 2201
        """.write(to: included, atomically: true, encoding: .utf8)

        let config = directory.appendingPathComponent("config")
        try """
        Include hosts.conf
        """.write(to: config, atomically: true, encoding: .utf8)

        try ConfigStore.saveBookmark(for: directory)
        try? FileManager.default.removeItem(at: directory)

        let host = try XCTUnwrap(ConfigStore.resolveHost("prod"))
        XCTAssertEqual(host.hostName, "prod.internal")
        XCTAssertEqual(host.user, "deploy")
        XCTAssertEqual(host.port, 2201)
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
                "This file is not a valid OpenSSH certificate. Import an OpenSSH certificate ending in `-cert-v01@openssh.com`."
            )
        }

        let certificates = try context.fetch(FetchDescriptor<CertificateRecord>())
        XCTAssertTrue(certificates.isEmpty)
    }

    func testCertificateImportAcceptsRealOpenSSHCertificateAndAttachesMatchingKey() throws {
        let fixture = makeOpenSSHCertificateFixture()
        let container = try makeContainer()
        let context = ModelContext(container)

        let keyLine = try XCTUnwrap(OpenSSHPublicKeyParser.parse(fixture.userPublicKey))
        let key = KeyRecord(
            name: "user",
            keyType: keyLine.type,
            keychainID: "user-key",
            publicKeyData: keyLine.data,
            fingerprint: OpenSSHPublicKeyParser.fingerprint(for: keyLine.data)
        )
        context.insert(key)
        try context.save()

        let certificate = try CertificateImportService.importCertificate(
            name: "",
            certText: fixture.certificateText,
            modelContext: context
        )

        XCTAssertEqual(certificate.certType, "ssh-ed25519-cert-v01@openssh.com")
        XCTAssertEqual(certificate.comment, "termex-user")
        XCTAssertEqual(certificate.principals, ["deploy", "root"])
        XCTAssertNotNil(certificate.fingerprint)
        XCTAssertNotNil(certificate.signerKeyID)
        XCTAssertEqual(key.certificateIDs, [certificate.id])
    }

    func testResolveJumpHostIDMatchesProxyJumpTokenWithUserAndPort() {
        let targetID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let servers = [
            ServerProfile(
                id: targetID,
                name: "Bastion",
                hostname: "jump.example.com",
                port: 2200,
                username: "deploy"
            ),
            ServerProfile(
                name: "Other",
                hostname: "other.example.com",
                port: 22,
                username: "root"
            )
        ]

        XCTAssertEqual(
            SSHConfigImportSupport.resolveJumpHostID(
                from: ["deploy@jump.example.com:2200"],
                availableServers: servers
            ),
            targetID
        )
    }

    func testSSHConfigExportKeepsSecretsOutAndIncludesForwards() {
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

        XCTAssertTrue(config.contains("Host Prod-Host"))
        XCTAssertTrue(config.contains("  HostName prod.example.com"))
        XCTAssertTrue(config.contains("  ProxyJump jump@jump.example.com:2200"))
        XCTAssertTrue(config.contains("  LocalForward 127.0.0.1:8080 127.0.0.1:80"))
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

    private func waitForPrompt(timeout: TimeInterval = 1.0) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if KnownHostsPromptCoordinator.shared.pendingRequest != nil {
                return true
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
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
