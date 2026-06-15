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

    func testPendingSnippetExpiresAfterWindow() {
        let defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)")!
        let store = TermexShortcutRequestStore(defaults: defaults)
        let serverID = UUID()
        let snippetID = UUID()

        store.request(.runSnippet(serverID: serverID, snippetID: snippetID))
        _ = store.consumePendingServerID() // persists the snippet handoff

        // Fresh consume within the window returns the snippet...
        store.request(.runSnippet(serverID: serverID, snippetID: snippetID))
        _ = store.consumePendingServerID()
        XCTAssertEqual(store.consumePendingSnippetID(for: serverID), snippetID)

        // ...but a stale entry (manually backdated) is discarded.
        let key = "shortcut.pendingSnippet.\(serverID.uuidString)"
        defaults.set("\(snippetID.uuidString)|\(Date().timeIntervalSince1970 - 600)", forKey: key)
        XCTAssertNil(store.consumePendingSnippetID(for: serverID))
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
