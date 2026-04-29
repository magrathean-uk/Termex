import ConfigKit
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

    func testEffectivePreferredKeyIDsFallsBackToConfigMatchesWhenManualSelectionIsEmpty() {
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
            ["other"]
        )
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
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
    }
}
