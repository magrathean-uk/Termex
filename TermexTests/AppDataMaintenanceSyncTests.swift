import CryptoKit
import Foundation
import SSHCore
import SwiftData
import XCTest
@testable import Termex

/// #40: with iCloud sync on, the startup repair must not clear references whose
/// targets may still be arriving; with sync off it repairs at once as before.
@MainActor
final class AppDataMaintenanceSyncDeferralTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName = ""
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "AppDataMaintenanceSyncDeferralTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        try await super.tearDown()
    }

    private struct Fixture {
        let context: ModelContext
        let server: ServerProfile
        let key: KeyRecord
        let workplace: Workplace
        let missingServerID: UUID
        let missingKeyID: String
        let missingCertificateID: UUID
    }

    /// One record per reference kind, each pointing at a target not in the store.
    private func makeDanglingFixture() throws -> Fixture {
        let context = try ArchiveImportFixture.makeContext()
        let missingServerID = UUID()
        let missingKeyID = "missing-key"
        let missingCertificateID = UUID()
        let server = ServerProfile(name: "App", hostname: "app.example", username: "deploy", jumpHostID: missingServerID)
        server.preferredKeyIDs = [missingKeyID]
        server.preferredCertificateIDs = [missingCertificateID]
        let key = KeyRecord(name: "Deploy", keyType: "ed25519", keychainID: "present-key")
        key.certificateIDs = [missingCertificateID]
        let workplace = Workplace(name: "Work")
        workplace.serverIDs = [server.id, missingServerID]
        context.insert(server)
        context.insert(key)
        context.insert(workplace)
        try context.save()
        return Fixture(
            context: context, server: server, key: key, workplace: workplace,
            missingServerID: missingServerID, missingKeyID: missingKeyID, missingCertificateID: missingCertificateID
        )
    }

    /// Imports default to settled so the launch/age rules are tested on their own;
    /// the import-state tests below pass other states.
    private func policy(
        sync: Bool, launch: UUID, at now: Date, imports: CloudKitImportState = .settled
    ) -> DanglingReferencePolicy {
        DanglingReferencePolicy(
            syncEnabled: sync,
            ledger: DanglingReferenceLedger(defaults: defaults),
            launchID: launch,
            now: now,
            importState: imports
        )
    }

    private func repair(_ fixture: Fixture, _ policy: DanglingReferencePolicy) throws -> AppDataMaintenanceResult {
        try AppDataMaintenance.repairDanglingReferences(
            in: fixture.context, secureStore: ArchiveImportMemoryStore().adapter, policy: policy
        )
    }

    func testRepairPreservesOrderAndDuplicatesAcrossLargePreferenceLists() throws {
        let context = try ArchiveImportFixture.makeContext()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MaintenancePreferences-\(UUID().uuidString)", isDirectory: true)
        let server = ServerProfile(name: "App", hostname: "app.example", username: "deploy")
        let certificates = [UUID(), UUID()]
        for name in ["first", "second"] {
            context.insert(KeyRecord(name: name, keyType: "ed25519", keychainID: name))
        }
        for id in certificates {
            context.insert(CertificateRecord(id: id, name: "Cert", certType: "user", publicKeyData: Data([1])))
        }
        let keys = Array(repeating: ["second", "first", "second"], count: 256).flatMap { $0 }
        let retainedCertificates = Array(repeating: certificates.reversed(), count: 256).flatMap { $0 }
        server.preferredKeyIDs = keys + ["missing-key"]
        server.preferredCertificateIDs = retainedCertificates + [UUID()]
        context.insert(server)
        try context.save()

        let store = ArchiveImportMemoryStore()
        let startupPolicy = policy(sync: false, launch: UUID(), at: start)
        func repair() throws -> AppDataMaintenanceResult {
            try AppDataMaintenance.repairDanglingReferences(
                in: context, secureStore: store.adapter, policy: startupPolicy,
                protectedUploadPaths: { [] }, liveTransferIDs: { [] },
                uploadStagingRoot: root.appendingPathComponent("Uploads"),
                draftStore: RemoteEditorDraftStore(rootURL: root.appendingPathComponent("Drafts"))
            )
        }

        let result = try repair()
        XCTAssertEqual(result.removedKeyReferences, 1)
        XCTAssertEqual(result.removedCertificateReferences, 1)
        let readContext = ModelContext(context.container)
        let refreshed = try XCTUnwrap(readContext.fetch(FetchDescriptor<ServerProfile>()).first)
        XCTAssertEqual(refreshed.preferredKeyIDs, keys)
        XCTAssertEqual(refreshed.preferredCertificateIDs, retainedCertificates)

        let repeated = try repair()
        XCTAssertFalse(repeated.didMutate)
    }

    private func assertAllReferencesKept(_ fixture: Fixture, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(fixture.server.jumpHostID, fixture.missingServerID, file: file, line: line)
        XCTAssertEqual(fixture.server.preferredKeyIDs, [fixture.missingKeyID], file: file, line: line)
        XCTAssertEqual(fixture.server.preferredCertificateIDs, [fixture.missingCertificateID], file: file, line: line)
        XCTAssertEqual(fixture.key.certificateIDs, [fixture.missingCertificateID], file: file, line: line)
        XCTAssertEqual(fixture.workplace.serverIDs, [fixture.server.id, fixture.missingServerID], file: file, line: line)
    }

    private func assertAllDanglingReferencesRemoved(
        _ fixture: Fixture, _ result: AppDataMaintenanceResult, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(
            fixture.server.jumpHostID, fixture.missingServerID,
            "a missing jump host must not become a direct connection", file: file, line: line
        )
        XCTAssertEqual(fixture.server.preferredKeyIDs, [], file: file, line: line)
        XCTAssertEqual(fixture.server.preferredCertificateIDs, [], file: file, line: line)
        XCTAssertEqual(fixture.key.certificateIDs, [], file: file, line: line)
        XCTAssertEqual(fixture.workplace.serverIDs, [fixture.server.id], file: file, line: line)
        XCTAssertEqual(result.removedKeyReferences, 1, file: file, line: line)
        XCTAssertEqual(result.removedCertificateReferences, 1, file: file, line: line)
        XCTAssertEqual(result.removedKeyCertificateReferences, 1, file: file, line: line)
        XCTAssertEqual(result.removedWorkplaceServerReferences, 1, file: file, line: line)
    }

    func testSyncOnKeepsEveryDanglingReferenceWhileImportMayBeRunning() throws {
        let fixture = try makeDanglingFixture()

        let result = try repair(fixture, policy(sync: true, launch: UUID(), at: start))

        assertAllReferencesKept(fixture)
        XCTAssertFalse(result.didMutate)
        XCTAssertEqual(result.deferredDanglingReferences, 4)
        XCTAssertEqual(DanglingReferenceLedger(defaults: defaults).load().count, 4)
    }

    func testSyncOnKeepsReferencesAcrossReactivationsOfOneLaunch() throws {
        let fixture = try makeDanglingFixture()
        let launch = UUID()

        _ = try repair(fixture, policy(sync: true, launch: launch, at: start))
        let result = try repair(fixture, policy(sync: true, launch: launch, at: start + 3 * day))

        assertAllReferencesKept(fixture)
        XCTAssertFalse(result.didMutate)
    }

    func testSyncOnKeepsReferencesOnAQuickRelaunch() throws {
        let fixture = try makeDanglingFixture()

        _ = try repair(fixture, policy(sync: true, launch: UUID(), at: start))
        let result = try repair(fixture, policy(sync: true, launch: UUID(), at: start + 60 * 60))

        assertAllReferencesKept(fixture)
        XCTAssertFalse(result.didMutate)
    }

    func testSyncOnRemovesReferencesStillDanglingOnALaterLaunch() throws {
        let fixture = try makeDanglingFixture()

        _ = try repair(fixture, policy(sync: true, launch: UUID(), at: start))
        let result = try repair(fixture, policy(sync: true, launch: UUID(), at: start + day + 1))

        assertAllDanglingReferencesRemoved(fixture, result)
        XCTAssertEqual(result.deferredDanglingReferences, 0)
        XCTAssertTrue(DanglingReferenceLedger(defaults: defaults).load().isEmpty)
    }

    func testSyncOnKeepsEverythingWhileAnImportIsInProgressEvenAfterTheWindow() throws {
        let fixture = try makeDanglingFixture()
        _ = try repair(fixture, policy(sync: true, launch: UUID(), at: start))

        let importing = CloudKitImportState(importInProgress: true, importSucceededThisLaunch: true)
        let result = try repair(fixture, policy(sync: true, launch: UUID(), at: start + 3 * day, imports: importing))

        assertAllReferencesKept(fixture)
        XCTAssertFalse(result.didMutate)
        XCTAssertEqual(result.deferredDanglingReferences, 4)
        XCTAssertEqual(DanglingReferenceLedger(defaults: defaults).load().count, 4, "first sightings survive")
    }

    func testSyncOnKeepsEverythingWithoutASuccessfulImportThisLaunch() throws {
        let fixture = try makeDanglingFixture()
        _ = try repair(fixture, policy(sync: true, launch: UUID(), at: start))

        for state in [CloudKitImportState.unknown, CloudKitImportState(importInProgress: true)] {
            let result = try repair(fixture, policy(sync: true, launch: UUID(), at: start + 3 * day, imports: state))
            assertAllReferencesKept(fixture)
            XCTAssertFalse(result.didMutate)
        }
    }

    func testSyncOnRemovesAfterASucceededImportWhenDanglingAcrossLaunches() throws {
        let fixture = try makeDanglingFixture()
        // First sighting while the initial import is still running.
        _ = try repair(fixture, policy(sync: true, launch: UUID(), at: start, imports: .init(importInProgress: true)))

        let result = try repair(fixture, policy(sync: true, launch: UUID(), at: start + day + 1, imports: .settled))

        assertAllDanglingReferencesRemoved(fixture, result)
        XCTAssertTrue(DanglingReferenceLedger(defaults: defaults).load().isEmpty)
    }

    func testSyncOffIgnoresImportState() throws {
        let fixture = try makeDanglingFixture()

        let result = try repair(fixture, policy(sync: false, launch: UUID(), at: start, imports: .init(importInProgress: true)))

        assertAllDanglingReferencesRemoved(fixture, result)
    }

    func testSyncOnForgetsAReferenceWhoseTargetArrives() throws {
        let fixture = try makeDanglingFixture()
        _ = try repair(fixture, policy(sync: true, launch: UUID(), at: start))

        let missingKey = KeyRecord(name: "Late", keyType: "ed25519", keychainID: fixture.missingKeyID)
        fixture.context.insert(missingKey)
        try fixture.context.save()
        _ = try repair(fixture, policy(sync: true, launch: UUID(), at: start + day + 1))
        XCTAssertEqual(fixture.server.preferredKeyIDs, [fixture.missingKeyID])
        XCTAssertNil(DanglingReferenceLedger(defaults: defaults).load().keys.first { $0.hasPrefix("server-key:") })

        // The target goes away again: that is a new sighting, not the old one.
        fixture.context.delete(missingKey)
        try fixture.context.save()
        let result = try repair(fixture, policy(sync: true, launch: UUID(), at: start + 2 * day + 2))
        XCTAssertEqual(fixture.server.preferredKeyIDs, [fixture.missingKeyID])
        XCTAssertEqual(result.removedKeyReferences, 0)
    }

    func testRepairNeverTurnsAJumpHostLoopIntoADirectConnection() throws {
        let context = try ArchiveImportFixture.makeContext()
        let firstID = UUID()
        let secondID = UUID()
        let first = ServerProfile(id: firstID, name: "A", hostname: "a.example", username: "u", jumpHostID: secondID)
        let second = ServerProfile(id: secondID, name: "B", hostname: "b.example", username: "u", jumpHostID: firstID)
        // Leads into the loop without being part of it.
        let outside = ServerProfile(name: "C", hostname: "c.example", username: "u", jumpHostID: firstID)
        [outside, first, second].forEach { context.insert($0) }
        try context.save()

        let policies = [
            policy(sync: true, launch: UUID(), at: start),
            policy(sync: true, launch: UUID(), at: start + day + 1),
            policy(sync: false, launch: UUID(), at: start + day + 2)
        ]
        for policy in policies {
            let result = try AppDataMaintenance.repairDanglingReferences(
                in: context, secureStore: ArchiveImportMemoryStore().adapter, policy: policy
            )
            XCTAssertFalse(result.didMutate)
        }

        XCTAssertEqual(first.jumpHostID, secondID)
        XCTAssertEqual(second.jumpHostID, firstID)
        XCTAssertEqual(outside.jumpHostID, firstID)
    }

    func testSyncSwitchedOffBeforeAnImportSettledKeepsReferences() throws {
        let fixture = try makeDanglingFixture()
        _ = try repair(fixture, policy(sync: true, launch: UUID(), at: start, imports: .init(importInProgress: true)))

        for days in [2.0, 30.0] {
            let result = try repair(
                fixture, policy(sync: false, launch: UUID(), at: start + days * day, imports: .unknown)
            )
            assertAllReferencesKept(fixture)
            XCTAssertFalse(result.didMutate)
        }

        // Once an import has settled the store is complete, also after sync is switched off again.
        _ = try repair(fixture, policy(sync: true, launch: UUID(), at: start, imports: .settled))
        let result = try repair(fixture, policy(sync: false, launch: UUID(), at: start, imports: .unknown))
        assertAllDanglingReferencesRemoved(fixture, result)
    }

    func testSyncOffRemovesDanglingReferencesAtOnceAndClearsTheLedger() throws {
        let fixture = try makeDanglingFixture()
        DanglingReferenceLedger(defaults: defaults).store([
            "jump:stale": .init(firstSeen: start, launchID: UUID())
        ])

        let result = try repair(fixture, policy(sync: false, launch: UUID(), at: start))

        assertAllDanglingReferencesRemoved(fixture, result)
        XCTAssertEqual(result.deferredDanglingReferences, 0)
        XCTAssertNil(defaults.data(forKey: DanglingReferenceLedger.defaultsKey))
    }
}

/// #40: the monitor turns CloudKit import events into the state the repair reads.
@MainActor
final class CloudKitImportMonitorTests: XCTestCase {
    func testStartsUnknownAndSettlesOnlyAfterASuccessfulImportEnds() {
        let monitor = CloudKitImportMonitor()
        let first = UUID()
        let second = UUID()
        XCTAssertEqual(monitor.state, .unknown)
        XCTAssertFalse(monitor.state.isSettled)

        monitor.record(.init(id: first, ended: false, succeeded: false))
        XCTAssertTrue(monitor.state.importInProgress)

        monitor.record(.init(id: first, ended: true, succeeded: false))
        XCTAssertFalse(monitor.state.importInProgress)
        XCTAssertFalse(monitor.state.isSettled, "a failed import does not settle")

        monitor.record(.init(id: second, ended: false, succeeded: false))
        monitor.record(.init(id: second, ended: true, succeeded: true))
        XCTAssertTrue(monitor.state.isSettled)

        monitor.record(.init(id: UUID(), ended: false, succeeded: false))
        XCTAssertFalse(monitor.state.isSettled, "a new import unsettles the store")
    }

    func testOverlappingImportsAndAStaleStartAreHandled() {
        let monitor = CloudKitImportMonitor()
        let first = UUID()
        let second = UUID()
        monitor.record(.init(id: first, ended: false, succeeded: false))
        monitor.record(.init(id: second, ended: false, succeeded: false))
        monitor.record(.init(id: first, ended: true, succeeded: true))
        XCTAssertTrue(monitor.state.importInProgress, "second import still running")

        monitor.record(.init(id: second, ended: true, succeeded: true))
        monitor.record(.init(id: second, ended: false, succeeded: false))
        XCTAssertFalse(monitor.state.importInProgress, "a start after its own end is ignored")
        XCTAssertTrue(monitor.state.isSettled)
    }
}

/// #27 remainder: synced stores can hold several records with one id (CloudKit has
/// no unique constraints). No AppDataMaintenance path may trap on them or drop a copy.
@MainActor
final class AppDataMaintenanceDuplicateIDTests: XCTestCase {
    func testEveryMaintenancePathToleratesDuplicateSyncedIDs() throws {
        let context = try ArchiveImportFixture.makeContext()
        let serverID = UUID()
        let keyID = UUID()
        let certificateID = UUID()
        let workplaceID = UUID()
        let missingServerID = UUID()

        for name in ["Server copy A", "Server copy B"] {
            let server = ServerProfile(
                id: serverID, name: name, hostname: "dup.example", username: "deploy",
                passwordKeychainID: "password-\(name)", jumpHostID: missingServerID
            )
            server.preferredKeyIDs = ["dup-key", "missing-key"]
            server.preferredCertificateIDs = [certificateID]
            context.insert(server)
        }
        for name in ["Key copy A", "Key copy B"] {
            let key = KeyRecord(id: keyID, name: name, keyType: "ed25519", keychainID: "dup-key")
            key.certificateIDs = [certificateID, UUID()]
            context.insert(key)
        }
        for name in ["Cert copy A", "Cert copy B"] {
            context.insert(CertificateRecord(id: certificateID, name: name, certType: "user", publicKeyData: Data([1])))
        }
        for name in ["Work copy A", "Work copy B"] {
            let workplace = Workplace(id: workplaceID, name: name)
            workplace.serverIDs = [serverID, missingServerID]
            context.insert(workplace)
        }
        for index in 0..<2 {
            let transfer = TransferRecord(
                serverID: serverID.uuidString, kind: .upload,
                localPath: "/local/\(index)", remotePath: "/remote/\(index)", bytesTotal: 1
            )
            transfer.state = .running
            context.insert(transfer)
        }
        try context.save()

        XCTAssertEqual(try migrateStaleRunningTransfers(in: context), 2)

        let suites = ["dup-sync-on-\(UUID())", "dup-sync-off-\(UUID())"]
        defer { suites.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) } }
        let store = ArchiveImportMemoryStore()
        let deferred = try AppDataMaintenance.repairDanglingReferences(
            in: context, secureStore: store.adapter,
            policy: DanglingReferencePolicy(
                syncEnabled: true,
                ledger: DanglingReferenceLedger(defaults: try XCTUnwrap(UserDefaults(suiteName: suites[0])))
            )
        )
        XCTAssertFalse(deferred.didMutate)
        // Both copies share each reference: one ledger entry per distinct reference
        // (server-key, workplace, and each key copy's own missing certificate).
        XCTAssertEqual(deferred.deferredDanglingReferences, 4)

        let result = try AppDataMaintenance.repairDanglingReferences(
            in: context, secureStore: store.adapter,
            policy: DanglingReferencePolicy(
                syncEnabled: false,
                ledger: DanglingReferenceLedger(defaults: try XCTUnwrap(UserDefaults(suiteName: suites[1])))
            )
        )
        XCTAssertEqual(result.removedKeyReferences, 2)
        XCTAssertEqual(result.removedCertificateReferences, 0)
        XCTAssertEqual(result.removedKeyCertificateReferences, 2)
        XCTAssertEqual(result.removedWorkplaceServerReferences, 2)

        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        XCTAssertEqual(servers.count, 2, "no copy dropped")
        XCTAssertEqual(servers.map(\.preferredKeyIDs), [["dup-key"], ["dup-key"]])
        XCTAssertEqual(servers.map(\.preferredCertificateIDs), [[certificateID], [certificateID]])
        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        XCTAssertEqual(keys.map(\.certificateIDs), [[certificateID], [certificateID]])
        XCTAssertEqual(try context.fetch(FetchDescriptor<CertificateRecord>()).count, 2)
        let workplaces = try context.fetch(FetchDescriptor<Workplace>())
        XCTAssertEqual(workplaces.map(\.serverIDs), [[serverID], [serverID]])
        XCTAssertEqual(Set(result.missingLocalSecrets.map(\.recordName)), ["Server copy A", "Server copy B", "Key copy A", "Key copy B"])

        XCTAssertEqual(try AppDataMaintenance.deleteTransferRecords(for: serverID, in: context), 2)
    }
}

@MainActor
final class StartupMaintenanceDuringTransferTests: XCTestCase {
    func testMissingPasswordIsReportedWhileATransferRuns() throws {
        let context = try ArchiveImportFixture.makeContext()
        let server = ServerProfile(
            name: "Synced", hostname: "host.example", username: "deploy", passwordKeychainID: "other-device-password"
        )
        let record = TransferRecord(
            serverID: server.id.uuidString, kind: .upload,
            localPath: "/tmp/one.txt", remotePath: "/remote/one.txt", bytesTotal: 10
        )
        // Paused, so that the engine loads the record without starting it.
        record.state = .paused
        context.insert(server)
        context.insert(record)
        try context.save()
        let registry = TransferEngineRegistry()
        let engine = registry.engine(
            forServerID: server.id.uuidString,
            host: SSHHost(hostname: "host.example", username: "deploy"),
            auth: .none,
            modelContext: context
        )
        defer { engine.testTearDown() }
        record.state = .running

        let store = ArchiveImportMemoryStore()
        let result = try StartupMaintenance.run(in: context, transfers: registry, secureStore: store.adapter)

        XCTAssertEqual(result.missingLocalSecrets.map(\.recordName), ["Synced"])
        XCTAssertFalse(result.didMutate)
        XCTAssertEqual(record.state, .running)

        store.seed("other-device-password", "secret")
        XCTAssertFalse(
            try StartupMaintenance.run(in: context, transfers: registry, secureStore: store.adapter).hasMissingLocalSecrets
        )
    }
}

@MainActor
final class LiveTransferRepairTests: XCTestCase {
    func testRepairLeavesOnlyTheRunningTransferAlone() throws {
        let context = try ArchiveImportFixture.makeContext()
        let records = ["live", "stale"].map { name in
            TransferRecord(
                serverID: UUID().uuidString, kind: .download,
                localPath: "/local/\(name)", remotePath: "/remote/\(name)", bytesTotal: 1
            )
        }
        for record in records {
            record.state = .running
            context.insert(record)
        }
        let server = ServerProfile(name: "App", hostname: "app.example", username: "deploy")
        server.preferredKeyIDs = ["missing-key"]
        context.insert(server)
        try context.save()
        let suite = "LiveTransferRepairTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let liveID = records[0].id

        let result = try AppDataMaintenance.repairDanglingReferences(
            in: context,
            secureStore: ArchiveImportMemoryStore().adapter,
            policy: DanglingReferencePolicy(syncEnabled: false, ledger: DanglingReferenceLedger(defaults: defaults)),
            liveTransferIDs: { [liveID] }
        )

        XCTAssertEqual(records[0].state, .running)
        XCTAssertEqual(records[1].state, .failed)
        XCTAssertEqual(result.failedStaleRunningTransfers, 1)
        XCTAssertEqual(result.removedKeyReferences, 1, "the rest of the repair still runs")
    }

    /// Sync was switched on in this launch, so the store is still open without it and no import can
    /// end. Without a relaunch nothing would take the note back once sync is off again.
    func testSyncThatNeverRanLeavesNoUnfinishedImport() throws {
        let context = try ArchiveImportFixture.makeContext()
        let suite = "NeverSynced.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ledger = DanglingReferenceLedger(defaults: defaults)

        for (storeSyncs, unfinished) in [(false, false), (true, true)] {
            _ = try AppDataMaintenance.repairDanglingReferences(
                in: context,
                secureStore: ArchiveImportMemoryStore().adapter,
                policy: DanglingReferencePolicy(syncEnabled: true, ledger: ledger, storeSyncs: storeSyncs)
            )
            XCTAssertEqual(ledger.hasUnfinishedImport, unfinished)
        }
    }
}

@MainActor
final class UploadStagingRepairTests: XCTestCase {
    func testStagedFileSavedUnderAnEarlierAppContainerIsKept() throws {
        let fileManager = FileManager.default
        let serverID = UUID()
        let place = "Library/Application Support/UploadStaging/\(serverID.uuidString)/\(UUID().uuidString)/report.txt"
        let file = URL(fileURLWithPath: AppContainerPath.current(
            "/var/mobile/Containers/Data/Application/\(UUID().uuidString)/\(place)"
        ))
        try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: file.deletingLastPathComponent().deletingLastPathComponent()) }
        try Data("synthetic".utf8).write(to: file)
        let context = try ArchiveImportFixture.makeContext()
        let record = TransferRecord(
            serverID: serverID.uuidString, kind: .upload,
            localPath: "/var/mobile/Containers/Data/Application/\(UUID().uuidString)/\(place)",
            remotePath: "/report.txt", bytesTotal: 9
        )
        record.state = .paused
        context.insert(record)
        try context.save()
        let suite = "UploadStagingRepairTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        _ = try AppDataMaintenance.repairDanglingReferences(
            in: context,
            secureStore: ArchiveImportMemoryStore().adapter,
            policy: DanglingReferencePolicy(syncEnabled: false, ledger: DanglingReferenceLedger(defaults: defaults)),
            protectedUploadPaths: { [] },
            liveTransferIDs: { [] }
        )

        XCTAssertTrue(fileManager.fileExists(atPath: file.path))
    }
}

@MainActor
final class CertificateLinkTests: XCTestCase {
    private let publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAID601iXLwG17idO07JY97IculkPogOTke9+IHMA1ooe/"
    private let certificateText = "ssh-ed25519-cert-v01@openssh.com AAAAIHNzaC1lZDI1NTE5LWNlcnQtdjAxQG9wZW5zc2guY29tAAAAIJGGSkOzsXqyP86iSKAz6GD3b7Le6dfMF8/rbGgRJlU7AAAAID601iXLwG17idO07JY97IculkPogOTke9+IHMA1ooe/AAAAAAAAAAAAAAABAAAAC3Rlcm1leC10ZXN0AAAAEgAAAAZkZXBsb3kAAAAEcm9vdAAAAABqOrccAAAAAGo8CN0AAAAAAAAAggAAABVwZXJtaXQtWDExLWZvcndhcmRpbmcAAAAAAAAAF3Blcm1pdC1hZ2VudC1mb3J3YXJkaW5nAAAAAAAAABZwZXJtaXQtcG9ydC1mb3J3YXJkaW5nAAAAAAAAAApwZXJtaXQtcHR5AAAAAAAAAA5wZXJtaXQtdXNlci1yYwAAAAAAAAAAAAAAMwAAAAtzc2gtZWQyNTUxOQAAACAwtrhaR6VTIPkhgLyLRwKUoUiu1t+FWfntBo6hc1FwPQAAAFMAAAALc3NoLWVkMjU1MTkAAABAlDXXxDaAW+2NNxi36t9wIcGUNEglDeGHBZmU7NO8fyZg2p2RFMVonLAnmliDMe0dhEt3WIkH/M1SdHwvgjIYCA=="

    /// Two records for the certificate's key and one for another key.
    private func insertKeys(in context: ModelContext) throws -> (matching: [KeyRecord], other: KeyRecord) {
        let line = try XCTUnwrap(OpenSSHPublicKeyParser.parse(publicKey))
        let matching = ["First", "Second"].map { name in
            KeyRecord(name: name, keyType: line.type, keychainID: name, publicKeyData: line.data)
        }
        let other = KeyRecord(name: "Other", keyType: line.type, keychainID: "other", publicKeyData: Data([1]))
        (matching + [other]).forEach { context.insert($0) }
        try context.save()
        return (matching, other)
    }

    func testImportLinksTheCertificateToEveryMatchingKey() throws {
        let context = try ArchiveImportFixture.makeContext()
        let keys = try insertKeys(in: context)

        let certificate = try CertificateImportService.importCertificate(
            name: "Cert", certText: certificateText, modelContext: context
        )

        XCTAssertEqual(keys.matching.map(\.certificateIDs), [[certificate.id], [certificate.id]])
        XCTAssertTrue(keys.other.certificateIDs.isEmpty)
    }

    func testRepairLinksACertificateStoredBeforeItsKeyEvenWhileSyncSettles() throws {
        let context = try ArchiveImportFixture.makeContext()
        let certificate = try CertificateImportService.importCertificate(
            name: "Cert", certText: certificateText, modelContext: context
        )
        let keys = try insertKeys(in: context)
        XCTAssertEqual(keys.matching.map(\.certificateIDs), [[], []])

        let suite = "CertificateLinkTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func repair() throws -> AppDataMaintenanceResult {
            try AppDataMaintenance.repairDanglingReferences(
                in: context,
                secureStore: ArchiveImportMemoryStore().adapter,
                policy: DanglingReferencePolicy(syncEnabled: true, ledger: DanglingReferenceLedger(defaults: defaults))
            )
        }

        XCTAssertEqual(try repair().linkedKeyCertificates, 2)
        XCTAssertEqual(keys.matching.map(\.certificateIDs), [[certificate.id], [certificate.id]])
        XCTAssertTrue(keys.other.certificateIDs.isEmpty)
        XCTAssertFalse(try repair().didMutate)
    }

    func testManyCertificatesReadEachFingerprintOnceAndLinkAsBefore() throws {
        // The certificate of the fixture with another key inside. Parsing does not check the signature.
        let line = try XCTUnwrap(OpenSSHPublicKeyParser.parse(publicKey))
        let certificateLine = try XCTUnwrap(OpenSSHPublicKeyParser.parse(certificateText))
        func certificate(_ name: String, for raw: Data) throws -> CertificateRecord {
            var data = certificateLine.data
            data.replaceSubrange(try XCTUnwrap(data.range(of: line.data.suffix(32))), with: raw)
            return CertificateRecord(name: name, certType: certificateLine.type, publicKeyData: data)
        }
        let rawKeys = (0..<3).map { _ in Curve25519.Signing.PrivateKey().publicKey.rawRepresentation }
        let publicKeys = rawKeys.map { line.data.dropLast(32) + $0 }
        let firstText = "SHA256:" + OpenSSHPublicKeyParser.fingerprint(for: publicKeys[0]).dropLast()
        let earlierLink = UUID()
        let keys = [
            KeyRecord(name: "A", keyType: line.type, keychainID: "a", publicKeyData: publicKeys[0]),
            KeyRecord(name: "B", keyType: line.type, keychainID: "b", publicKeyData: publicKeys[1]),
            // A second record of the first key, known only by its fingerprint.
            KeyRecord(name: "A text", keyType: line.type, keychainID: "a-text", fingerprint: firstText),
            KeyRecord(name: "No certificate", keyType: line.type, keychainID: "c", publicKeyData: publicKeys[2]),
            KeyRecord(name: "No fingerprint", keyType: line.type, keychainID: "d"),
        ]
        keys[1].certificateIDs = [earlierLink]
        let a1 = try certificate("A1", for: rawKeys[0])
        let b = try certificate("B", for: rawKeys[1])
        let a2 = try certificate("A2", for: rawKeys[0])
        let unreadable = CertificateRecord(name: "Bad", certType: certificateLine.type, publicKeyData: Data([1]))
        let certificates = [unreadable, a2, b, a1, a2]

        var requests: [String] = []
        func attach(_ certificates: [CertificateRecord]) -> Int {
            CertificateLinks.attach(certificates, to: keys) { key in
                requests.append(key.keychainID)
                return key.comparableFingerprint
            }
        }

        XCTAssertEqual(attach([unreadable]), 0)
        XCTAssertEqual(requests, [], "a certificate that cannot be read needs no fingerprint")

        XCTAssertEqual(attach(certificates), 5)
        let expected = [[a2.id, a1.id], [earlierLink, b.id], [a2.id, a1.id], [], []]
        XCTAssertEqual(keys.map(\.certificateIDs), expected)
        XCTAssertEqual(requests, keys.map(\.keychainID))

        let stored = keys.map(\.certificateIDsData)
        XCTAssertEqual(attach(certificates), 0)
        XCTAssertEqual(keys.map(\.certificateIDsData), stored)
        XCTAssertEqual(requests.count, 2 * keys.count)
    }
}

@MainActor
final class ServerDeletionTests: XCTestCase {
    private enum FixtureError: Error { case injected }

    private func makeFixture() throws -> (ModelContext, ServerProfile, ArchiveImportMemoryStore, UserDefaults, String) {
        let context = try ArchiveImportFixture.makeContext()
        let server = ServerProfile(name: "Server", hostname: "example.test", username: "user", passwordKeychainID: "server-secret")
        let dependent = ServerProfile(name: "Dependent", hostname: "other.test", username: "user", jumpHostID: server.id)
        let workplace = Workplace(name: "Work")
        workplace.serverIDs = [server.id]
        context.insert(server)
        context.insert(dependent)
        context.insert(workplace)
        context.insert(TransferRecord(serverID: server.id.uuidString, kind: .download, localPath: "/local", remotePath: "/remote", bytesTotal: 1))
        try context.save()
        let store = ArchiveImportMemoryStore()
        store.seed("server-secret", "password")
        let suite = "ServerDeletionTests.\(UUID().uuidString)"
        return (context, server, store, try XCTUnwrap(UserDefaults(suiteName: suite)), suite)
    }

    private func assertPersistedFixture(_ container: ModelContainer, serverID: UUID, store: ArchiveImportMemoryStore) throws {
        let context = ModelContext(container)
        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        XCTAssertEqual(servers.count, 2)
        XCTAssertEqual(servers.first { $0.name == "Dependent" }?.jumpHostID, serverID)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Workplace>()).first?.serverIDs, [serverID])
        XCTAssertEqual(try context.fetch(FetchDescriptor<TransferRecord>()).count, 1)
        XCTAssertEqual(store.value("server-secret"), "password")
    }

    func testFetchAndSaveFailurePreserveServerRelationshipsTransfersAndPassword() throws {
        for failFetch in [true, false] {
            let (context, server, store, defaults, suite) = try makeFixture()
            defer { defaults.removePersistentDomain(forName: suite) }
            let serverID = server.id
            let deletionContext = ModelContext(context.container)
            XCTAssertThrowsError(try AppDataMaintenance.deleteServer(
                server.persistentModelID, in: deletionContext, secureStore: store.adapter, defaults: defaults,
                beforeFetch: { if failFetch { throw FixtureError.injected } },
                commit: { context in if !failFetch { throw FixtureError.injected }; try context.save() }
            ))
            try assertPersistedFixture(context.container, serverID: serverID, store: store)
            try AppDataMaintenance.retryDeletedServerSecretCleanup(in: ModelContext(context.container), secureStore: store.adapter, defaults: defaults)
            XCTAssertEqual(store.value("server-secret"), "password")
        }
    }

    func testSuccessfulDeletionCommitsBeforeRemovingPassword() throws {
        let (context, server, store, defaults, suite) = try makeFixture()
        defer { defaults.removePersistentDomain(forName: suite) }
        let deletedID = server.id
        XCTAssertTrue(try AppDataMaintenance.deleteServer(server.persistentModelID, in: ModelContext(context.container), secureStore: store.adapter, defaults: defaults))
        let persisted = ModelContext(context.container)
        let servers = try persisted.fetch(FetchDescriptor<ServerProfile>())
        XCTAssertEqual(servers.count, 1)
        XCTAssertEqual(servers.first?.jumpHostID, deletedID, "the dependent server must not become a direct connection")
        XCTAssertEqual(try persisted.fetch(FetchDescriptor<Workplace>()).first?.serverIDs, [])
        XCTAssertTrue(try persisted.fetch(FetchDescriptor<TransferRecord>()).isEmpty)
        XCTAssertFalse(servers.contains { $0.id == deletedID })
        XCTAssertNil(store.value("server-secret"))
    }

    func testServersBehindADeletedJumpHostAreNamedAndCannotBeSavedWithoutAChoice() throws {
        let (context, server, _, defaults, suite) = try makeFixture()
        defer { defaults.removePersistentDomain(forName: suite) }
        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        XCTAssertEqual(ServerGraphValidator.dependentNames(of: server, in: servers), ["Dependent"])
        XCTAssertNotNil(ServerGraphValidator.deletionWarning(for: server, in: servers))
        let dependent = try XCTUnwrap(servers.first { $0.name == "Dependent" })
        XCTAssertNil(ServerGraphValidator.deletionWarning(for: dependent, in: servers))

        let copy = ServerProfile(id: server.id, name: "Copy", hostname: "copy.test", username: "user")
        XCTAssertNil(ServerGraphValidator.deletionWarning(for: server, in: servers + [copy]))

        XCTAssertNil(ServerGraphValidator.validationMessage(
            serverID: dependent.id, selectedJumpHostID: server.id, in: servers
        ))
        XCTAssertEqual(
            ServerGraphValidator.validationMessage(
                serverID: dependent.id, selectedJumpHostID: server.id, in: [dependent]
            ),
            ServerGraphValidator.missingJumpHostMessage
        )
        XCTAssertNil(ServerGraphValidator.validationMessage(
            serverID: dependent.id, selectedJumpHostID: nil, in: [dependent]
        ))
    }

    func testDuplicateIDKeepsSharedRelationshipsTransfersAndPassword() throws {
        for deletesTheCopy in [false, true] {
            let (context, server, store, defaults, suite) = try makeFixture()
            defer { defaults.removePersistentDomain(forName: suite) }
            let serverID = server.id
            let copy = ServerProfile(id: serverID, name: "Copy", hostname: "copy.test", username: "user", passwordKeychainID: "server-secret")
            context.insert(copy)
            try context.save()
            let doomed = (deletesTheCopy ? copy : server).persistentModelID
            let kept = (deletesTheCopy ? server : copy).persistentModelID
            XCTAssertNotEqual(doomed, kept)

            XCTAssertFalse(try AppDataMaintenance.deleteServer(doomed, in: ModelContext(context.container), secureStore: store.adapter, defaults: defaults))

            try assertPersistedFixture(context.container, serverID: serverID, store: store)
            // Both have the same identifier, so only the record itself tells which one is left.
            let left = try ModelContext(context.container).fetch(FetchDescriptor<ServerProfile>()).filter { $0.id == serverID }
            XCTAssertEqual(left.map(\.persistentModelID), [kept])
            XCTAssertEqual(left.map(\.name), [deletesTheCopy ? "Server" : "Copy"])
        }
    }

    func testKeyOrPassphraseReferenceKeepsPasswordItem() throws {
        for sharedPassphrase in [false, true] {
            let (context, server, store, defaults, suite) = try makeFixture()
            defer { defaults.removePersistentDomain(forName: suite) }
            let key = KeyRecord(name: "Key", keyType: "ed25519", keychainID: sharedPassphrase ? "other" : "server-secret", passphraseKeychainID: sharedPassphrase ? "server-secret" : nil)
            context.insert(key)
            try context.save()
            XCTAssertTrue(try AppDataMaintenance.deleteServer(server.persistentModelID, in: ModelContext(context.container), secureStore: store.adapter, defaults: defaults))
            XCTAssertEqual(store.value("server-secret"), "password")
        }
    }

    func testRetryKeepsSecretAdoptedByAnotherServer() throws {
        let (context, server, store, defaults, suite) = try makeFixture()
        defer { defaults.removePersistentDomain(forName: suite) }
        var unavailable = store.adapter
        unavailable.delete = { _ in }
        XCTAssertTrue(try AppDataMaintenance.deleteServer(server.persistentModelID, in: ModelContext(context.container), secureStore: unavailable, defaults: defaults))
        let other = ServerProfile(name: "Other", hostname: "other.test", username: "user", passwordKeychainID: "server-secret")
        context.insert(other)
        try context.save()
        try AppDataMaintenance.retryDeletedServerSecretCleanup(in: ModelContext(context.container), secureStore: store.adapter, defaults: defaults)
        XCTAssertEqual(store.value("server-secret"), "password")
    }

    func testFailedSecretCleanupRetriesOnlyWhileUnreferenced() throws {
        let (context, server, store, defaults, suite) = try makeFixture()
        defer { defaults.removePersistentDomain(forName: suite) }
        var unavailable = store.adapter
        unavailable.delete = { _ in }
        XCTAssertTrue(try AppDataMaintenance.deleteServer(server.persistentModelID, in: ModelContext(context.container), secureStore: unavailable, defaults: defaults))
        XCTAssertEqual(store.value("server-secret"), "password")
        try AppDataMaintenance.retryDeletedServerSecretCleanup(in: ModelContext(context.container), secureStore: store.adapter, defaults: defaults)
        XCTAssertNil(store.value("server-secret"))
    }
}

/// A key's secrets must leave the Keychain, also after a crash or a Keychain failure, but
/// never while another record names them.
@MainActor
final class SecretRemovalTests: XCTestCase {
    private struct SaveFailure: Error {}

    private var defaults: UserDefaults!
    private var suiteName = ""

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "SecretRemovalTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        try await super.tearDown()
    }

    private var pending: Set<String> {
        Set(defaults.stringArray(forKey: AppDataMaintenance.pendingDeletedSecretsKey) ?? [])
    }

    private func makeKey(in context: ModelContext, store: ArchiveImportMemoryStore) throws -> KeyRecord {
        let key = KeyRecord(name: "Deploy", keyType: "ed25519", keychainID: "key-id", passphraseKeychainID: "phrase-id")
        context.insert(key)
        try context.save()
        store.seed("key-id", "private")
        store.seed("phrase-id", "phrase")
        return key
    }

    func testKeySecretsThatCannotBeDeletedAreRetried() throws {
        let context = try ArchiveImportFixture.makeContext()
        let store = ArchiveImportMemoryStore()
        let key = try makeKey(in: context, store: store)
        var locked = store.adapter
        locked.delete = { _ in }

        try CredentialRepair.deleteKeys(
            [key], servers: [], in: context, secureStore: locked, defaults: defaults, unlockCache: KeyUnlockCache()
        )
        XCTAssertEqual(store.value("key-id"), "private")
        XCTAssertEqual(pending, ["key-id", "phrase-id"])

        try AppDataMaintenance.retryDeletedServerSecretCleanup(in: context, secureStore: store.adapter, defaults: defaults)
        XCTAssertNil(store.value("key-id"))
        XCTAssertNil(store.value("phrase-id"))
        XCTAssertTrue(pending.isEmpty)
    }

    func testSecretsAreNotedBeforeTheSaveAndDroppedWhenItFails() throws {
        let context = try ArchiveImportFixture.makeContext()
        let store = ArchiveImportMemoryStore()
        let key = try makeKey(in: context, store: store)
        var notedDuringSave: Set<String> = []

        XCTAssertThrowsError(try CredentialRepair.deleteKeys(
            [key], servers: [], in: context, secureStore: store.adapter, defaults: defaults, unlockCache: KeyUnlockCache(),
            save: { _ in
                notedDuringSave = pending
                throw SaveFailure()
            }
        ))

        XCTAssertEqual(notedDuringSave, ["key-id", "phrase-id"])
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(store.value("key-id"), "private")
    }

    func testRemovedPassphraseStaysWhileAServerUsesTheSameItem() throws {
        let context = try ArchiveImportFixture.makeContext()
        let store = ArchiveImportMemoryStore()
        let key = try makeKey(in: context, store: store)
        context.insert(ServerProfile(
            name: "Shared", hostname: "shared.example", username: "deploy", passwordKeychainID: "phrase-id"
        ))
        try context.save()

        try CredentialRepair.clearPassphrase(for: key, in: context, secureStore: store.adapter, defaults: defaults)

        XCTAssertNil(key.passphraseKeychainID)
        XCTAssertEqual(store.value("phrase-id"), "phrase")
    }
}
