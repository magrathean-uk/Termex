import SSHCore
import SwiftData
import XCTest
@testable import Termex

/// Covers the iOS 26 hardening pass: versioned-schema container open, the
/// shortcut-snippet expiry guard, the tmux-marker prefilter, and the
/// size-proportional integrity-verify timeout.
final class Phase0HardeningTests: XCTestCase {
    func testVersionedContainerOpensAndPersistsAcrossReopen() throws {
        let baselineID = ObjectIdentifier(TermexSchemaV1.self)
        let migrationPlanHasBaseline = TermexMigrationPlan.schemas.contains { ObjectIdentifier($0) == baselineID }
        XCTAssertTrue(migrationPlanHasBaseline, "Migration plan must declare the V1 baseline")

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let storeURL = url.appendingPathComponent("Synced.store")

        let serverID = UUID()
        do {
            let container = try ModelContainer(
                for: ServerProfile.self,
                migrationPlan: TermexMigrationPlan.self,
                configurations: ModelConfiguration(url: storeURL, cloudKitDatabase: .none)
            )
            let context = ModelContext(container)
            context.insert(
                ServerProfile(
                    id: serverID,
                    name: "Box",
                    hostname: "example.com",
                    port: 22,
                    username: "root",
                    authModeRaw: AuthMode.auto.rawValue
                )
            )
            try context.save()
        }

        // Reopen the same on-disk store with the migration plan and assert data
        // survives — guards against a future schema change bricking launch.
        let reopened = try ModelContainer(
            for: ServerProfile.self,
            migrationPlan: TermexMigrationPlan.self,
            configurations: ModelConfiguration(url: storeURL, cloudKitDatabase: .none)
        )
        let context = ModelContext(reopened)
        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        XCTAssertEqual(servers.count, 1)
        XCTAssertEqual(servers.first?.id, serverID)
    }

    private func makeShortcutStore() -> TermexShortcutRequestStore {
        TermexShortcutRequestStore(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!)
    }

    func testPendingSnippetExpiresAfterWindow() {
        let store = makeShortcutStore()
        let serverID = UUID()
        let snippetID = UUID()
        let now = Date()

        store.request(.runSnippet(serverID: serverID, snippetID: snippetID), now: now)
        guard case .request(let fresh) = store.consumePending(now: now.addingTimeInterval(5)) else {
            return XCTFail("fresh request should be delivered")
        }
        store.activate(fresh)
        guard case .pending = store.activeStatus(for: serverID, now: now.addingTimeInterval(5)) else {
            return XCTFail("active request should be pending")
        }
        let late = now.addingTimeInterval(TermexShortcutRequestStore.requestExpiry + 1)
        guard case .expired = store.activeStatus(for: serverID, now: late) else {
            return XCTFail("stale active request should report expiry")
        }
        XCTAssertNil(store.claim(requestID: fresh.id, serverID: serverID, now: late))
    }

    func testPendingServerOpenRequestExpires() {
        let store = makeShortcutStore()
        let now = Date()
        store.requestOpen(serverID: UUID(), now: now)
        guard case .expired = store.consumePending(now: now.addingTimeInterval(TermexShortcutRequestStore.requestExpiry + 1)) else {
            return XCTFail("server-open request must expire")
        }
        XCTAssertEqual(store.consumePending(), .none, "an expired request is still consumed once")
    }

    func testRequestIsConsumedAndClaimedOnce() {
        let store = makeShortcutStore()
        let serverID = UUID()
        store.request(.runSnippet(serverID: serverID, snippetID: UUID()))
        guard case .request(let envelope) = store.consumePending() else { return XCTFail("expected request") }
        XCTAssertEqual(store.consumePending(), .none)
        store.activate(envelope)
        XCTAssertNotNil(store.claim(requestID: envelope.id, serverID: serverID))
        XCTAssertNil(store.claim(requestID: envelope.id, serverID: serverID))
    }

    func testSupersededRequestCannotBeClaimed() {
        let store = makeShortcutStore()
        let serverA = UUID()
        store.request(.runSnippet(serverID: serverA, snippetID: UUID()))
        guard case .request(let first) = store.consumePending() else { return XCTFail("expected request") }
        store.activate(first)

        // A newer request supersedes the active one, even before it is consumed.
        store.request(.openServer(serverID: UUID()))
        XCTAssertNil(store.claim(requestID: first.id, serverID: serverA))
        XCTAssertEqual(store.activeStatus(for: serverA), .unavailable)
    }

    func testSnippetRequestIsNotClaimableByAnotherServersTerminal() {
        let store = makeShortcutStore()
        let target = UUID()
        store.request(.runSnippet(serverID: target, snippetID: UUID()))
        guard case .request(let envelope) = store.consumePending() else { return XCTFail("expected request") }
        store.activate(envelope)
        XCTAssertEqual(store.activeStatus(for: UUID()), .unavailable)
        XCTAssertNil(store.claim(requestID: envelope.id, serverID: UUID()))
        XCTAssertNotNil(store.claim(requestID: envelope.id, serverID: target))
    }

    func testDiscardActiveOnlyMatchesItsOwnRequestID() {
        let store = makeShortcutStore()
        let serverID = UUID()
        store.request(.runSnippet(serverID: serverID, snippetID: UUID()))
        guard case .request(let envelope) = store.consumePending() else { return XCTFail("expected request") }
        store.activate(envelope)
        XCTAssertFalse(store.discardActive(requestID: UUID()))
        XCTAssertTrue(store.discardActive(requestID: envelope.id))
        XCTAssertEqual(store.activeStatus(for: serverID), .unavailable)
    }

    func testTmuxMarkerPrefilterMatchesResolve() {
        let plain = Array("ordinary shell output\r\n".utf8)
        XCTAssertFalse(TmuxAttachMonitor.mayContainMarker(plain))

        let withMarker = Array("before \(TmuxAttachResult.attached.marker) after".utf8)
        XCTAssertTrue(TmuxAttachMonitor.mayContainMarker(withMarker))
    }

    func testIntegrityVerifyTimeoutScalesWithSize() {
        XCTAssertEqual(IntegrityVerifier.timeout(forSizeBytes: nil), 15)
        XCTAssertEqual(IntegrityVerifier.timeout(forSizeBytes: 0), 15)
        // 5 GB → 15s base + ~102s.
        let large = IntegrityVerifier.timeout(forSizeBytes: 5 * 1024 * 1024 * 1024)
        XCTAssertGreaterThan(large, 100)
    }
}
