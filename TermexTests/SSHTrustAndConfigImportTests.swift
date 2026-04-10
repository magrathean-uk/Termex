import ConfigKit
import XCTest
@testable import Termex

final class SSHTrustAndConfigImportTests: XCTestCase {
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

    func testOrderedKeyRecordsAddsFallbackKeysWhenIdentitiesOnlyIsDisabled() {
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
            ["b", "a", "c", "d"]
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
}
