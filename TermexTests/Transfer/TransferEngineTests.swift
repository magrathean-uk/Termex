import Foundation
import NIOCore
import SwiftData
import XCTest
@testable import Termex
import SSHCore

@MainActor
final class UploadStagingMaintenanceTests: XCTestCase {
    private enum FixtureError: Error { case saveFailed }

    private let fixtureRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("UploadStagingMaintenanceTests-\(UUID().uuidString)", isDirectory: true)

    private var stagingRoot: URL { fixtureRoot.appendingPathComponent("UploadStaging", isDirectory: true) }
    private var draftStore: RemoteEditorDraftStore {
        RemoteEditorDraftStore(rootURL: fixtureRoot.appendingPathComponent("RemoteDrafts", isDirectory: true))
    }

    private func makeContext() throws -> ModelContext {
        let root = fixtureRoot
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try ArchiveImportFixture.makeContext()
    }

    private func makeStagedFile(serverID: UUID) throws -> URL {
        let directory = stagingRoot.appendingPathComponent(serverID.uuidString, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("payload.txt")
        try Data("retry payload".utf8).write(to: file)
        return file
    }

    func testStartupUsesTheSuppliedStagingFolder() throws {
        let context = try makeContext()
        let orphan = try makeStagedFile(serverID: UUID())
        let suite = "StartupTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        _ = try StartupMaintenance.run(
            in: context, transfers: TransferEngineRegistry(), secureStore: ArchiveImportMemoryStore().adapter,
            policy: DanglingReferencePolicy(syncEnabled: false, ledger: DanglingReferenceLedger(defaults: defaults)),
            uploadStagingRoot: stagingRoot, draftStore: draftStore
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    }

    func testStartupReclaimsOnlyUnreferencedUploadsAndIsIdempotent() throws {
        let context = try makeContext()
        let server = ServerProfile(name: "Fixture", hostname: "example.test", username: "user")
        context.insert(server)

        var retained: [URL] = []
        for state in [TransferRecord.State.queued, .retrying, .running, .failed] {
            let file = try makeStagedFile(serverID: server.id)
            let record = TransferRecord(serverID: server.id.uuidString, kind: .upload, localPath: file.path, remotePath: "/remote", bytesTotal: 13)
            record.state = state
            context.insert(record)
            retained.append(file)
        }
        let liveOnly = try makeStagedFile(serverID: server.id)
        let orphan = try makeStagedFile(serverID: server.id)
        try context.save()

        let suite = "UploadStagingMaintenanceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let policy = DanglingReferencePolicy(syncEnabled: false, ledger: DanglingReferenceLedger(defaults: defaults))
        let store = ArchiveImportMemoryStore()
        for _ in 0..<2 {
            try AppDataMaintenance.repairDanglingReferences(
                in: context, secureStore: store.adapter, policy: policy,
                protectedUploadPaths: { [liveOnly.path] }, liveTransferIDs: { [] },
                uploadStagingRoot: stagingRoot, draftStore: draftStore
            )
            XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
            for file in retained + [liveOnly] {
                XCTAssertEqual(try Data(contentsOf: file), Data("retry payload".utf8))
            }
        }
    }

    func testServerDeleteReclaimsStagingOnlyAfterCommit() throws {
        let context = try makeContext()
        let server = ServerProfile(name: "Fixture", hostname: "example.test", username: "user")
        context.insert(server)
        let file = try makeStagedFile(serverID: server.id)
        context.insert(TransferRecord(serverID: server.id.uuidString, kind: .upload, localPath: file.path, remotePath: "/remote", bytesTotal: 13))
        try context.save()
        let suite = "UploadStagingMaintenanceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ArchiveImportMemoryStore()

        XCTAssertThrowsError(try AppDataMaintenance.deleteServer(server.persistentModelID, in: ModelContext(context.container), secureStore: store.adapter, defaults: defaults, commit: { _ in throw FixtureError.saveFailed }, protectedUploadPaths: { [] }, uploadStagingRoot: stagingRoot, draftStore: draftStore))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(try AppDataMaintenance.deleteServer(server.persistentModelID, in: ModelContext(context.container), secureStore: store.adapter, defaults: defaults, protectedUploadPaths: { [] }, uploadStagingRoot: stagingRoot, draftStore: draftStore))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testServerDeletePreservesStagingReferencedByAnotherServer() throws {
        let context = try makeContext()
        let removed = ServerProfile(name: "Removed", hostname: "removed.test", username: "user")
        let retained = ServerProfile(name: "Retained", hostname: "retained.test", username: "user")
        context.insert(removed)
        context.insert(retained)
        let file = try makeStagedFile(serverID: removed.id)
        context.insert(TransferRecord(serverID: removed.id.uuidString, kind: .upload, localPath: file.path, remotePath: "/one", bytesTotal: 13))
        context.insert(TransferRecord(serverID: retained.id.uuidString, kind: .upload, localPath: file.path, remotePath: "/two", bytesTotal: 13))
        try context.save()
        let suite = "UploadStagingMaintenanceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ArchiveImportMemoryStore()

        XCTAssertTrue(try AppDataMaintenance.deleteServer(removed.persistentModelID, in: ModelContext(context.container), secureStore: store.adapter, defaults: defaults, protectedUploadPaths: { [] }, uploadStagingRoot: stagingRoot, draftStore: draftStore))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testStartupKeepsUnexpectedDirectoriesAndSymlinkTargets() throws {
        let context = try makeContext()
        let server = ServerProfile(name: "Fixture", hostname: "example.test", username: "user")
        context.insert(server)
        let orphan = try makeStagedFile(serverID: server.id)
        let serverDirectory = orphan.deletingLastPathComponent().deletingLastPathComponent()
        let unexpected = serverDirectory.appendingPathComponent("other-data", isDirectory: true)
        try FileManager.default.createDirectory(at: unexpected, withIntermediateDirectories: true)
        let unexpectedFile = unexpected.appendingPathComponent("payload")
        try Data("keep".utf8).write(to: unexpectedFile)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let outsideFile = outside.appendingPathComponent("payload")
        try Data("keep".utf8).write(to: outsideFile)
        let link = serverDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        try context.save()
        let suite = "UploadStagingMaintenanceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let policy = DanglingReferencePolicy(syncEnabled: false, ledger: DanglingReferenceLedger(defaults: defaults))
        let store = ArchiveImportMemoryStore()

        try AppDataMaintenance.repairDanglingReferences(in: context, secureStore: store.adapter, policy: policy, protectedUploadPaths: { [] }, liveTransferIDs: { [] }, uploadStagingRoot: stagingRoot, draftStore: draftStore)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unexpectedFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), outside.path)
    }

    func testStartupRetriesWhenStagingParentIsUnwritable() throws {
        let context = try makeContext()
        let server = ServerProfile(name: "Fixture", hostname: "example.test", username: "user")
        context.insert(server)
        let orphan = try makeStagedFile(serverID: server.id)
        let directory = orphan.deletingLastPathComponent().deletingLastPathComponent()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
        try context.save()
        let suite = "UploadStagingMaintenanceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let policy = DanglingReferencePolicy(syncEnabled: false, ledger: DanglingReferenceLedger(defaults: defaults))
        let store = ArchiveImportMemoryStore()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)

        try AppDataMaintenance.repairDanglingReferences(in: context, secureStore: store.adapter, policy: policy, protectedUploadPaths: { [] }, liveTransferIDs: { [] }, uploadStagingRoot: stagingRoot, draftStore: draftStore)
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try AppDataMaintenance.repairDanglingReferences(in: context, secureStore: store.adapter, policy: policy, protectedUploadPaths: { [] }, liveTransferIDs: { [] }, uploadStagingRoot: stagingRoot, draftStore: draftStore)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    }

    func testStartupCleansLocalStagingDuringUnsettledCloudImport() throws {
        let context = try makeContext()
        let server = ServerProfile(name: "Fixture", hostname: "example.test", username: "user")
        context.insert(server)
        let orphan = try makeStagedFile(serverID: server.id)
        let retained = try makeStagedFile(serverID: server.id)
        context.insert(TransferRecord(serverID: server.id.uuidString, kind: .upload, localPath: retained.path, remotePath: "/remote", bytesTotal: 13))
        try context.save()
        let suite = "UploadStagingMaintenanceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ledger = DanglingReferenceLedger(defaults: defaults)
        let store = ArchiveImportMemoryStore()
        let pending = DanglingReferencePolicy(syncEnabled: true, ledger: ledger, importState: .unknown)
        try AppDataMaintenance.repairDanglingReferences(in: context, secureStore: store.adapter, policy: pending, protectedUploadPaths: { [] }, liveTransferIDs: { [] }, uploadStagingRoot: stagingRoot, draftStore: draftStore)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: retained.path))
    }

    func testServerDeletionKeepsSuspendedUploadUntilBackendUnwinds() async throws {
        for cancel in [false, true] {
            let context = try makeContext()
            let server = ServerProfile(name: "Fixture", hostname: "example.test", username: "user")
            context.insert(server)
            try context.save()
            let serverID = server.id
            let sourceDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: sourceDirectory) }
            let source = sourceDirectory.appendingPathComponent("held.txt")
            try Data("upload".utf8).write(to: source)
            let backend = MockTransferBackend()
            backend.hold("upload:/remote/held.txt")
            let engine = TransferEngine(serverID: serverID.uuidString, host: SSHHost(hostname: "example.test", username: "user"), auth: .none, modelContext: context, backendFactory: { _ in backend }, livenessGuard: LivenessGuard(), uploadStagingRoot: stagingRoot)
            // When the test fails early, the worker still has the file.
            addTeardownBlock {
                backend.releaseAll()
                await engine.testTearDownAndWait()
            }
            engine.enqueueUpload(localFiles: [source], to: "/remote")
            let record = try XCTUnwrap(engine.active.first)
            let recordID = record.id
            let staged = record.localPath
            try await backend.waitUntilReached("upload:/remote/held.txt")
            let suite = "UploadStagingMaintenanceTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = ArchiveImportMemoryStore()
            XCTAssertTrue(try AppDataMaintenance.deleteServer(server.persistentModelID, in: ModelContext(context.container), secureStore: store.adapter, defaults: defaults, protectedUploadPaths: { engine.protectedUploadPaths }, uploadStagingRoot: stagingRoot, draftStore: draftStore))
            XCTAssertTrue(FileManager.default.fileExists(atPath: staged))
            if cancel { engine.cancel(recordID: recordID) }
            let policy = DanglingReferencePolicy(syncEnabled: false, ledger: DanglingReferenceLedger(defaults: defaults))
            try AppDataMaintenance.repairDanglingReferences(in: ModelContext(context.container), secureStore: store.adapter, policy: policy, protectedUploadPaths: { engine.protectedUploadPaths }, liveTransferIDs: { [] }, uploadStagingRoot: stagingRoot, draftStore: draftStore)
            XCTAssertTrue(FileManager.default.fileExists(atPath: staged))
            backend.release("upload:/remote/held.txt")
            let deadline = Date().addingTimeInterval(2)
            while engine.isWorkerRunning && Date() < deadline {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertFalse(engine.isWorkerRunning)
            try AppDataMaintenance.repairDanglingReferences(in: ModelContext(context.container), secureStore: store.adapter, policy: policy, protectedUploadPaths: { engine.protectedUploadPaths }, liveTransferIDs: { [] }, uploadStagingRoot: stagingRoot, draftStore: draftStore)
            XCTAssertFalse(FileManager.default.fileExists(atPath: staged))
        }
    }

    func testStartupKeepsFileForUncommittedTransferDeletion() throws {
        let context = try makeContext()
        let server = ServerProfile(name: "Fixture", hostname: "example.test", username: "user")
        context.insert(server)
        let file = try makeStagedFile(serverID: server.id)
        let record = TransferRecord(serverID: server.id.uuidString, kind: .upload, localPath: file.path, remotePath: "/remote", bytesTotal: 13)
        context.insert(record)
        try context.save()
        context.delete(record)
        let suite = "UploadStagingMaintenanceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let policy = DanglingReferencePolicy(syncEnabled: false, ledger: DanglingReferenceLedger(defaults: defaults))
        let store = ArchiveImportMemoryStore()

        try AppDataMaintenance.repairDanglingReferences(in: context, secureStore: store.adapter, policy: policy, protectedUploadPaths: { [] }, liveTransferIDs: { [] }, uploadStagingRoot: stagingRoot, draftStore: draftStore)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }
}

@MainActor
final class TransferEngineTests: XCTestCase {
    private func makeHarness(
        auth: SSHAuthentication = .none,
        autoStart: Bool = true,
        downloadsFolder: String? = nil,
        backgroundRetryDelay: TimeInterval = 15,
        isNetworkAvailable: @escaping @MainActor () -> Bool = { true },
        notificationsEnabled: @escaping @MainActor () -> Bool = { false }
    ) throws -> EngineHarness {
        let harness = try EngineHarness(
            auth: auth,
            autoStart: autoStart,
            downloadsFolder: downloadsFolder,
            backgroundRetryDelay: backgroundRetryDelay,
            isNetworkAvailable: isNetworkAvailable,
            notificationsEnabled: notificationsEnabled
        )
        addTeardownBlock { await harness.tearDown() }
        return harness
    }

    func testLivenessCountsTheWholeBatchAndExcludesPausedRows() throws {
        let harness = try makeHarness(autoStart: false)
        let first = harness.directory.appendingPathComponent("first")
        harness.engine.enqueueDownload(remotePath: "/first", to: first)
        XCTAssertEqual(harness.guarder.activeTransferCount, 1)
        harness.engine.active.first?.state = .resumable

        harness.engine.enqueueDownloads(["second", "third"].map { name in
            (remotePath: "/" + name, localFinal: harness.directory.appendingPathComponent(name))
        })
        XCTAssertEqual(harness.guarder.activeTransferCount, 2)
        harness.engine.enqueueDownloads([])
        XCTAssertEqual(harness.guarder.activeTransferCount, 2)
        harness.engine.cancelAll()
        XCTAssertEqual(harness.guarder.activeTransferCount, 0)
    }

    func testUploadMovesThroughQueuedRunningCompletedVerified() async throws {
        let harness = try makeHarness()
        harness.backend.exists = false
        harness.backend.uploadHash = "abc123"
        harness.backend.verifyOutcome = .verified
        let local = try harness.makeLocalFile(named: "a.txt", contents: "hello")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedVerified)
        XCTAssertEqual(record.sha256Local, "abc123")
        XCTAssertEqual(record.remotePath, "/remote/a.txt")
        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/a.txt"])
    }

    func testUploadUsesBackendVerificationWithoutSecondRemoteVerify() async throws {
        let harness = try makeHarness()
        harness.backend.uploadHash = "abc123"
        harness.backend.verifyOutcome = .verified
        let local = try harness.makeLocalFile(named: "verified.txt", contents: "hello")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedVerified)
        XCTAssertEqual(harness.backend.verifyCalls, 0)
    }

    func testFailedRecordSaveDoesNotReportTransferAsCompleted() async throws {
        let harness = try makeHarness()
        harness.saveSwitch.fails = true
        harness.backend.exists = false
        harness.backend.uploadHash = "abc123"
        harness.backend.verifyOutcome = .verified
        let local = try harness.makeLocalFile(named: "a.txt", contents: "hello")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .failed)
        XCTAssertEqual(record.failureReason, "recordNotSaved")
        XCTAssertGreaterThan(harness.saveSwitch.attempts, 0)
    }

    func testTearDownEndsATransferThatAFailedTestLeftHeld() async throws {
        let harness = try makeHarness()
        func failEarly() async throws {
            harness.backend.hold("upload:/remote/held.txt")
            let local = try harness.makeLocalFile(named: "held.txt", contents: "abcdef")
            harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
            try await harness.backend.waitUntilReached("upload:/remote/held.txt")
            harness.engine.cancelAll()
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertEqual(harness.backend.waiterCount, 1, "a cancel must not end the hold")
            XCTAssertEqual(harness.backend.closeCount, 0)
            throw TestTransferError.boom
        }
        do {
            try await failEarly()
            XCTFail("The error did not get out")
        } catch TestTransferError.boom {}

        await harness.tearDown()

        XCTAssertEqual(harness.backend.waiterCount, 0)
        try await harness.waitUntil { harness.backend.closeCount == 1 }
    }

    func testBackendFailureMarksFailed() async throws {
        let harness = try makeHarness()
        harness.backend.uploadError = TestTransferError.boom
        let local = try harness.makeLocalFile(named: "bad.txt", contents: "bad")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .failed)
        XCTAssertTrue(record.failureReason?.contains("boom") == true)
    }

    func testFailedUploadStaysListedAfterMoreThanFiftySuccesses() async throws {
        let harness = try makeHarness()
        harness.backend.uploadError = TestTransferError.boom
        let first = try harness.makeLocalFile(named: "upload-fail.txt", contents: "bad")

        harness.engine.enqueueUpload(localFiles: [first], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()
        let stagedPath = try XCTUnwrap(harness.engine.recent.first).localPath

        harness.backend.uploadError = nil
        let later = try (1...51).map { try harness.makeLocalFile(named: "later-\($0).txt", contents: "\($0)") }
        harness.engine.enqueueUpload(localFiles: later, to: "/remote")
        try await harness.waitForRecentCount(51)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.count, 51)
        XCTAssertEqual(harness.engine.recent.filter { $0.state == .failed }.map(\.localPath), [stagedPath])
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagedPath), "Retry needs the staged copy")
    }

    func testRetryIgnoresUploadWhoseStagedCopyIsGone() async throws {
        let harness = try makeHarness()
        harness.backend.verifyOutcome = .toolUnavailable
        let local = try harness.makeLocalFile(named: "arrived.txt", contents: "arrived")
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()
        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedUnverified)
        XCTAssertFalse(record.canRetry)

        harness.engine.retry(record)
        try await harness.waitForIdle()

        XCTAssertEqual(record.state, .completedUnverified)
        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/arrived.txt"])
    }

    func testRemovingPausedUploadDeletesItsFilesHereAndOnTheServer() async throws {
        let harness = try makeHarness(auth: .password("synthetic"), backgroundRetryDelay: -1)
        harness.backend.stallUploadCount = 1
        let local = try harness.makeLocalFile(named: "remove.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForActiveRecord { $0.state == .running && $0.bytesTransferred > 0 }
        let recordID: UUID
        let stagedPath: String
        do {
            let record = try XCTUnwrap(harness.engine.active.first)
            recordID = record.id
            stagedPath = record.localPath
        }

        harness.engine.remove(recordID: recordID)
        XCTAssertEqual(harness.engine.active.map(\.id), [recordID], "a running transfer has to be cancelled first")

        harness.engine.pauseForBackgroundExpiration()
        try await harness.waitForWorkerToStop()
        XCTAssertEqual(harness.backend.removeRemoteTemporaryCount, 0)
        harness.engine.remove(recordID: recordID)

        XCTAssertTrue(harness.engine.active.isEmpty)
        XCTAssertTrue(harness.engine.recent.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedPath))
        XCTAssertTrue(try harness.container.mainContext.fetch(FetchDescriptor<TransferRecord>()).isEmpty)
        try await harness.waitUntil { harness.backend.removeRemoteTemporaryCount == 1 }
    }

    func testStagedUploadsStayOutOfDeviceBackups() throws {
        let harness = try makeHarness(autoStart: false)
        let local = try harness.makeLocalFile(named: "backup.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")

        let staged = URL(fileURLWithPath: try XCTUnwrap(harness.engine.active.first).localPath)
        // <root>/<server>/<uuid>/<file>
        let root = staged.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        XCTAssertEqual(root.lastPathComponent, "UploadStaging")
        XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func testCancelledDownloadRemovesPartialFile() async throws {
        let harness = try makeHarness()
        harness.backend.hold("verify:/remote/cancelled.bin")
        defer { harness.backend.release("verify:/remote/cancelled.bin") }
        let destination = harness.directory.appendingPathComponent("cancelled.bin")
        harness.engine.enqueueDownload(remotePath: "/remote/cancelled.bin", to: destination)
        try await harness.backend.waitUntilReached("verify:/remote/cancelled.bin")
        let recordID: UUID
        let temporaryPath: String
        do {
            let record = try XCTUnwrap(harness.engine.active.first)
            recordID = record.id
            temporaryPath = try XCTUnwrap(record.temporaryPath)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: temporaryPath))

        harness.engine.cancel(recordID: recordID)
        harness.backend.release("verify:/remote/cancelled.bin")
        try await harness.waitForWorkerToStop()

        XCTAssertEqual(harness.engine.recent.first?.state, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporaryPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testAbandonedPartialDownloadsAreRemovedAndNeededOnesKept() async throws {
        let harness = try makeHarness(autoStart: false)
        let failed = TransferRecord(
            serverID: "another-server", kind: .download,
            localPath: "/an/old/container/kept.bin", remotePath: "/remote/kept.bin", bytesTotal: 10
        )
        failed.state = .failed
        failed.isResumable = true
        harness.container.mainContext.insert(failed)
        // The folder of an earlier version, which kept partial files beside the finished ones.
        let earlier = harness.directory.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: earlier, withIntermediateDirectories: true)
        let usersOwn = try harness.makeLocalFile(named: ".termex-tmp-\(UUID().uuidString)-mine.bin", contents: "abc")
        let needed = try harness.makeLocalFile(named: "downloads/.termex-tmp-\(failed.id.uuidString)-kept.bin", contents: "abc")
        let unrelated = try harness.makeLocalFile(named: "downloads/.termex-tmp-notes", contents: "mine")
        let abandoned = try harness.makeLocalFile(named: "downloads/.termex-tmp-\(UUID().uuidString)-gone.bin", contents: "abc")
        let folder = earlier
            .appendingPathComponent(".termex-tmp-\(failed.id.uuidString)-folder.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        harness.engine.removeAbandonedPartialDownloads()
        try await harness.waitUntil {
            !FileManager.default.fileExists(atPath: abandoned.path) && !FileManager.default.fileExists(atPath: folder.path)
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: needed.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: usersOwn.path))
    }

    func testPartialDownloadStaysWhileTheDeletionOfItsRecordIsNotSaved() async throws {
        let harness = try makeHarness(autoStart: false)
        let context = harness.container.mainContext
        context.autosaveEnabled = false
        let record = TransferRecord(
            serverID: "elsewhere", kind: .download, localPath: "/a", remotePath: "/a", bytesTotal: 9
        )
        record.state = .resumable
        let id = record.id
        context.insert(record)
        try context.save()
        context.delete(record)
        try FileManager.default.createDirectory(at: harness.stagingRoot, withIntermediateDirectories: true)
        let needed = harness.stagingRoot.appendingPathComponent(".termex-tmp-\(id.uuidString)")
        let abandoned = harness.stagingRoot.appendingPathComponent(".termex-tmp-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: needed)
        try Data("abc".utf8).write(to: abandoned)

        harness.engine.removeAbandonedPartialDownloads()
        try await harness.waitUntil { !FileManager.default.fileExists(atPath: abandoned.path) }
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertTrue(FileManager.default.fileExists(atPath: needed.path))
    }

    func testProgressBeyondInt64DoesNotTrap() async throws {
        let harness = try makeHarness()
        harness.backend.reportedUploadSize = UInt64.max
        let local = try harness.makeLocalFile(named: "absurd.txt", contents: "abc")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
        XCTAssertEqual(harness.engine.recent.first?.bytesTotal, Int64.max)
    }

    func testNonResumableFailedDownloadRemovesTemporaryFile() async throws {
        let harness = try makeHarness()
        harness.backend.createLocalTempBeforeDownloadError = true
        harness.backend.downloadError = TestTransferError.boom
        let local = harness.directory.appendingPathComponent("download-fail.bin")

        harness.engine.enqueueDownload(remotePath: "/remote/download-fail.bin", to: local)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        let temporaryPath = try XCTUnwrap(record.temporaryPath)
        XCTAssertEqual(record.state, .failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporaryPath))
    }

    func testCancelBeforeRunMarksCancelled() async throws {
        let harness = try makeHarness(autoStart: false)
        let local = try harness.makeLocalFile(named: "later.txt", contents: "later")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        let id = try XCTUnwrap(harness.engine.active.first?.id)
        harness.engine.cancel(recordID: id)
        harness.engine.startQueuedTransfers()
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let snapshot = try {
            let record = try XCTUnwrap(harness.engine.recent.first)
            return (state: record.state, reason: record.failureReason)
        }()
        XCTAssertEqual(snapshot.state, .cancelled)
        XCTAssertEqual(snapshot.reason, "userCancelled")
        XCTAssertTrue(harness.backend.uploadedPaths.isEmpty)
    }

    func testCancellingRunningTransferContinuesQueuedWork() async throws {
        let harness = try makeHarness()
        harness.backend.stallUploadCount = 1
        let first = try harness.makeLocalFile(named: "running.txt", contents: "abcdef")
        let second = try harness.makeLocalFile(named: "queued.txt", contents: "ghijkl")

        harness.engine.enqueueUpload(localFiles: [first, second], to: "/remote")
        try await harness.waitForActiveRecord { record in
            record.remotePath == "/remote/running.txt"
                && record.state == .running
                && record.bytesTransferred > 0
        }

        let runningID = try XCTUnwrap(
            harness.engine.active.first(where: { $0.remotePath == "/remote/running.txt" })?.id
        )
        harness.engine.cancel(recordID: runningID)
        try await harness.waitForRecentCount(2)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.count, 2)
        XCTAssertEqual(harness.engine.recent.first?.remotePath, "/remote/queued.txt")
        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
        XCTAssertTrue(
            harness.engine.recent.contains(where: {
                $0.remotePath == "/remote/running.txt"
                    && $0.state == .cancelled
            })
        )
        XCTAssertTrue(harness.engine.active.isEmpty)
    }

    func testCancelAllCancelsRunningTransferAndQueuedWork() async throws {
        let harness = try makeHarness()
        harness.backend.stallUploadCount = 1
        harness.backend.stallDurationNanoseconds = 300_000_000
        let first = try harness.makeLocalFile(named: "cancel-all-running.txt", contents: "abcdef")
        let second = try harness.makeLocalFile(named: "cancel-all-queued.txt", contents: "ghijkl")

        harness.engine.enqueueUpload(localFiles: [first, second], to: "/remote")
        try await harness.waitForActiveRecord { record in
            record.remotePath == "/remote/cancel-all-running.txt"
                && record.state == .running
                && record.bytesTransferred > 0
        }

        harness.engine.cancelAll()
        try await harness.waitForRecentCount(2)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.count, 2)
        XCTAssertEqual(
            Set(harness.engine.recent.map(\.state)),
            Set([.cancelled])
        )
        XCTAssertEqual(
            Set(harness.engine.recent.map(\.remotePath)),
            Set(["/remote/cancel-all-running.txt", "/remote/cancel-all-queued.txt"])
        )
        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/cancel-all-running.txt"])
        XCTAssertTrue(harness.engine.active.isEmpty)
    }

    func testExistingRemoteUsesOverwritePolicyOnceForApplyToAllBatch() async throws {
        let harness = try makeHarness()
        harness.backend.exists = true
        let batchID = UUID()
        var prompts = 0
        harness.policy.uiPresenter = { _, _, _ in
            prompts += 1
            return .overwrite(applyToAll: true)
        }
        let first = try harness.makeLocalFile(named: "one.txt", contents: "1")
        let second = try harness.makeLocalFile(named: "two.txt", contents: "2")

        harness.engine.enqueueUpload(localFiles: [first, second], to: "/remote", batchID: batchID)
        try await harness.waitForRecentCount(2)
        try await harness.waitForIdle()

        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(harness.engine.recent.map(\.state), [.completedVerified, .completedVerified])
    }

    func testUploadWithoutConflictFinalisesWithoutOverwrite() async throws {
        let harness = try makeHarness()
        let local = try harness.makeLocalFile(named: "fresh.txt", contents: "1")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.uploadOverwriteFlags, [false], "no consent was given, so nothing may be replaced")
    }

    func testUploadOverwriteDecisionCarriesConsentToFinalisation() async throws {
        let harness = try makeHarness()
        harness.backend.exists = true
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        let local = try harness.makeLocalFile(named: "report.txt", contents: "1")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.uploadOverwriteFlags, [true])
    }

    func testUploadOverALinkIsStagedBesideTheFileThatItReplaces() async throws {
        let harness = try makeHarness()
        harness.backend.existingRemotePaths = ["/enabled/site"]
        harness.backend.replacementPaths = ["/enabled/site": "/available/site", "/enabled/new": "/wrong/new"]
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        let site = try harness.makeLocalFile(named: "site", contents: "1")
        let new = try harness.makeLocalFile(named: "new", contents: "1")

        harness.engine.enqueueUpload(localFiles: [site, new], to: "/enabled")
        try await harness.waitForRecentCount(2)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.uploadedPaths, ["/enabled/site", "/enabled/new"])
        XCTAssertEqual(
            harness.backend.uploadStagingPaths.map { ($0 as NSString).deletingLastPathComponent },
            ["/available", "/enabled"],
            "without consent to replace, the link is not followed"
        )
    }

    func testRetryWithAnotherChoiceStagesBesideTheNewTarget() async throws {
        let harness = try makeHarness()
        harness.backend.existingRemotePaths = ["/enabled/site"]
        harness.backend.replacementPaths = ["/enabled/site": "/available/site"]
        harness.backend.uploadError = TestTransferError.boom
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        let site = try harness.makeLocalFile(named: "site", contents: "1")
        harness.engine.enqueueUpload(localFiles: [site], to: "/enabled")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        harness.backend.uploadError = nil
        harness.policy.uiPresenter = { _, _, _ in .rename(applyToAll: false) }
        harness.engine.retry(try XCTUnwrap(harness.engine.recent.first))
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
        XCTAssertEqual(
            harness.backend.uploadStagingPaths.map { ($0 as NSString).deletingLastPathComponent },
            ["/available", "/enabled"]
        )
    }

    func testRetryAfterReplaceAllAsksAgainBeforeAnUploadReplacesAnything() async throws {
        for (answer, flags) in [
            (OverwritePolicy.UIDecision.cancel, [true, true]),
            (.rename(applyToAll: false), [true, true, false])
        ] {
            let harness = try makeHarness()
            harness.backend.existingRemotePaths = ["/remote/one.txt", "/remote/two.txt"]
            harness.backend.transientUploadErrors = [TestTransferError.boom]
            var asked: [String] = []
            harness.policy.uiPresenter = { path, _, _ in
                asked.append(path)
                return .overwrite(applyToAll: true)
            }
            let files = try ["one.txt", "two.txt"].map { try harness.makeLocalFile(named: $0, contents: "1") }
            harness.engine.enqueueUpload(localFiles: files, to: "/remote")
            try await harness.waitForRecentCount(2)
            try await harness.waitForIdle()
            XCTAssertEqual(asked, ["/remote/one.txt"], "the other pending upload uses the same answer")
            XCTAssertEqual(harness.backend.uploadOverwriteFlags, [true, true])

            harness.policy.uiPresenter = { path, _, _ in
                asked.append(path)
                return answer
            }
            harness.engine.retry(try XCTUnwrap(harness.engine.recent.first { $0.state == .failed }))
            try await harness.waitForIdle()

            XCTAssertEqual(asked, ["/remote/one.txt", "/remote/one.txt"])
            XCTAssertEqual(harness.backend.uploadOverwriteFlags, flags)
        }
    }

    func testRetryAfterReplaceAllLeavesTheExistingDownloadUntilTheUserAnswers() async throws {
        for (answer, state) in [
            (OverwritePolicy.UIDecision.cancel, TransferRecord.State.cancelled),
            (.rename(applyToAll: false), .completedVerified)
        ] {
            let harness = try makeHarness()
            let destinations = ["one.bin", "two.bin"].map { harness.directory.appendingPathComponent($0) }
            for destination in destinations {
                try Data("original".utf8).write(to: destination)
            }
            harness.backend.downloadError = TestTransferError.boom
            var prompts = 0
            harness.policy.uiPresenter = { _, _, _ in
                prompts += 1
                return .overwrite(applyToAll: true)
            }
            harness.engine.enqueueDownloads(destinations.map { ("/remote/\($0.lastPathComponent)", $0) })
            try await harness.waitForRecentCount(2)
            try await harness.waitForIdle()
            XCTAssertEqual(prompts, 1)

            harness.backend.downloadError = nil
            harness.policy.uiPresenter = { _, _, _ in
                prompts += 1
                return answer
            }
            let failed = try XCTUnwrap(harness.engine.recent.first)
            harness.engine.retry(failed)
            try await harness.waitForIdle()

            XCTAssertEqual(prompts, 2)
            XCTAssertEqual(failed.state, state)
            for destination in destinations {
                XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
            }
            if state == .completedVerified {
                XCTAssertEqual(try Data(contentsOf: XCTUnwrap(failed.downloadedFileURL())), Data("done".utf8))
            }
        }
    }

    func testUploadRenameDecisionFinalisesWithoutOverwrite() async throws {
        let harness = try makeHarness()
        harness.policy.uiPresenter = { _, _, _ in .rename(applyToAll: false) }
        harness.backend.existingRemotePaths = ["/remote/report.txt"]
        let local = try harness.makeLocalFile(named: "report.txt", contents: "1")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.uploadOverwriteFlags, [false], "the renamed target must not be replaced either")
    }

    func testUploadLateCollisionFailsWithClearReason() async throws {
        let harness = try makeHarness()
        harness.backend.uploadError = SFTPTargetExistsError(path: "/remote/late.txt")
        let local = try harness.makeLocalFile(named: "late.txt", contents: "1")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .failed)
        XCTAssertEqual(record.failureReason, SFTPTargetExistsError(path: "/remote/late.txt").description)
    }

    func testDownloadRenameAvoidsExistingNumberedLocalFile() async throws {
        let harness = try makeHarness()
        harness.policy.uiPresenter = { _, _, _ in .rename(applyToAll: false) }
        let destination = harness.directory.appendingPathComponent("report.txt")
        let numbered = harness.directory.appendingPathComponent("report (1).txt")
        try Data("old".utf8).write(to: destination)
        try Data("keep".utf8).write(to: numbered)

        harness.engine.enqueueDownload(remotePath: "/remote/report.txt", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedVerified)
        XCTAssertEqual(record.localPath, harness.directory.appendingPathComponent("report (2).txt").path)
        XCTAssertEqual(try String(contentsOf: numbered, encoding: .utf8), "keep")
        XCTAssertEqual(
            try String(
                contentsOf: harness.directory.appendingPathComponent("report (2).txt"),
                encoding: .utf8
            ),
            "done"
        )
    }

    func testUploadRenameAvoidsExistingNumberedRemotePath() async throws {
        let harness = try makeHarness()
        harness.policy.uiPresenter = { _, _, _ in .rename(applyToAll: false) }
        harness.backend.existingRemotePaths = [
            "/remote/report.txt",
            "/remote/report (1).txt"
        ]
        let local = try harness.makeLocalFile(named: "report.txt", contents: "done")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedVerified)
        XCTAssertEqual(record.remotePath, "/remote/report (2).txt")
        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/report (2).txt"])
    }

    func testExistingLocalFilesUseRenameOnceForApplyToAllDownloadBatch() async throws {
        let harness = try makeHarness(autoStart: false)
        let batchID = UUID()
        var prompts = 0
        harness.policy.uiPresenter = { _, _, _ in
            prompts += 1
            return .rename(applyToAll: true)
        }
        let first = harness.directory.appendingPathComponent("one.txt")
        let second = harness.directory.appendingPathComponent("two.txt")
        try Data("keep-one".utf8).write(to: first)
        try Data("keep-two".utf8).write(to: second)

        harness.engine.enqueueDownloads(
            [
                (remotePath: "/remote/one.txt", localFinal: first),
                (remotePath: "/remote/two.txt", localFinal: second)
            ],
            batchID: batchID
        )
        harness.engine.startQueuedTransfers()
        try await harness.waitForRecentCount(2)
        try await harness.waitForIdle()

        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "keep-one")
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "keep-two")
        XCTAssertEqual(
            try String(
                contentsOf: harness.directory.appendingPathComponent("one (1).txt"),
                encoding: .utf8
            ),
            "done"
        )
        XCTAssertEqual(
            try String(
                contentsOf: harness.directory.appendingPathComponent("two (1).txt"),
                encoding: .utf8
            ),
            "done"
        )
    }

    func testRemoteBrowserBatchDownloadsShareOneTransferBatch() throws {
        let harness = try makeHarness(autoStart: false)
        let downloadsRoot = harness.directory.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsRoot, withIntermediateDirectories: true)
        let viewModel = RemoteFileBrowserViewModel(
            serverID: UUID(uuidString: "66666666-6666-6666-6666-666666666666")!,
            initialPath: "/srv/app",
            backend: FailingRemoteFileBrowserBackendForTransfers(),
            transferEngine: harness.engine,
            defaultLocalDir: downloadsRoot
        )

        viewModel.enqueueDownloads([
            .init(filename: "app.log", path: "/srv/app/app.log", longname: "app.log", attrs: .init(size: 12), kind: .file),
            .init(filename: "db.log", path: "/srv/app/db.log", longname: "db.log", attrs: .init(size: 24), kind: .file)
        ])

        XCTAssertEqual(harness.engine.active.count, 2)
        XCTAssertEqual(Set(harness.engine.active.map(\.batchID)).count, 1)
        XCTAssertEqual(
            Set(harness.engine.active.map(\.localPath)),
            Set([
                downloadsRoot.appendingPathComponent("app.log").path,
                downloadsRoot.appendingPathComponent("db.log").path
            ])
        )
    }

    func testRecentCapKeepsTheNewestFiftyAndSavesTheRemoval() async throws {
        let harness = try makeHarness(autoStart: false)
        // Otherwise this could store what the engine forgot to save.
        harness.container.mainContext.autosaveEnabled = false
        let urls = try (0..<55).map { try harness.makeLocalFile(named: "\($0).txt", contents: "\($0)") }

        harness.engine.enqueueUpload(localFiles: urls, to: "/remote")
        let newest = harness.engine.active.map(\.id).suffix(50)
        try await harness.startInQueueOrder()
        try await harness.waitForIdle()

        XCTAssertEqual(newest.count, 50)
        XCTAssertEqual(harness.engine.recent.map(\.id), newest.reversed())
        // A context of its own sees only what was saved.
        let persisted = try ModelContext(harness.container).fetch(FetchDescriptor<TransferRecord>())
        XCTAssertEqual(persisted.count, 50)
        XCTAssertEqual(Set(persisted.map(\.id)), Set(newest))
    }

    func testReloadPrunesOverflowRecentRecordsAndStagedArtifacts() throws {
        let harness = try makeHarness(autoStart: false)
        let context = harness.container.mainContext
        let serverID = UUID().uuidString
        let oldestStagedPath = try makeReloadSeededUploads(
            count: 51,
            state: .completedUnverified,
            serverID: serverID,
            stagingRoot: harness.uploadStagingRoot,
            context: context
        )
        let backend = MockTransferBackend()

        let engine = TransferEngine(
            serverID: serverID,
            host: SSHHost(hostname: "example.com", username: "user"),
            auth: .none,
            modelContext: context,
            backendFactory: { _ in backend },
            livenessGuard: LivenessGuard(),
            autoStart: false,
            uploadStagingRoot: harness.uploadStagingRoot,
            defaults: harness.defaults
        )
        harness.adopt(engine)

        XCTAssertEqual(engine.recent.count, 50)
        let persisted = try context.fetch(FetchDescriptor<TransferRecord>())
        XCTAssertEqual(persisted.count, 50)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldestStagedPath))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: URL(fileURLWithPath: oldestStagedPath).deletingLastPathComponent().path
            )
        )
    }

    func testTearDownWaitsForLateWritersAndRemovesOnlyItsOwnFolder() async throws {
        let unrelated = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-transfer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: unrelated) }

        for isCancelledBefore in [false, true] {
            let harness = try makeHarness()
            // This download ignores the cancellation. Some time after it was
            // released it makes its folder, with every folder above it.
            harness.backend.isSlowAfterRelease = true
            harness.backend.directories.insert("/remote/dir")
            harness.backend.hold("directory:/remote/dir")
            harness.engine.enqueueDownload(
                remotePath: "/remote/dir", to: harness.directory.appendingPathComponent("dir")
            )
            try await harness.backend.waitUntilReached("directory:/remote/dir")
            let local = try harness.makeLocalFile(named: "staged.txt", contents: "abcdef")
            harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
            let staged = try XCTUnwrap(harness.engine.active.last).localPath
            XCTAssertTrue(staged.hasPrefix(harness.directory.path + "/"), staged)

            // Some tests stop their engine themselves.
            if isCancelledBefore { harness.engine.testTearDown() }
            await harness.tearDown()

            XCTAssertFalse(FileManager.default.fileExists(atPath: harness.directory.path))
            // Long enough for a writer that nobody waited for.
            try await Task.sleep(nanoseconds: 200_000_000)
            XCTAssertFalse(FileManager.default.fileExists(atPath: harness.directory.path), "a late writer made it again")
            XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        }
    }

    func testTildeUploadUsesResolvedHomeDirectory() async throws {
        let harness = try makeHarness()
        harness.backend.home = "/home/user"
        let local = try harness.makeLocalFile(named: "home.txt", contents: "home")

        harness.engine.enqueueUpload(localFiles: [local], to: "~")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.uploadedPaths, ["/home/user/home.txt"])
    }

    func testUploadUsesStagedCopyAfterSourceDisappears() async throws {
        let harness = try makeHarness(autoStart: false)
        let local = try harness.makeLocalFile(named: "picked.txt", contents: "picked")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        let stagedPath = try XCTUnwrap(harness.engine.active.first).localPath
        try await harness.waitUntil { FileManager.default.fileExists(atPath: stagedPath) }
        try FileManager.default.removeItem(at: local)
        harness.engine.startQueuedTransfers()
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedVerified)
        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/picked.txt"])
        XCTAssertEqual(harness.backend.uploadedFileNames, ["picked.txt"])
    }

    func testDirectoryDownloadCompletesUnverified() async throws {
        let harness = try makeHarness()
        harness.backend.directories.insert("/remote/dir")
        let destination = harness.directory.appendingPathComponent("dir")

        harness.engine.enqueueDownload(remotePath: "/remote/dir", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedUnverified)
        XCTAssertEqual(record.bytesTransferred, 4)
        XCTAssertEqual(record.bytesTotal, 4)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
    }

    func testDirectoryOverwriteMergesExistingDirectory() async throws {
        let harness = try makeHarness()
        harness.backend.directories.insert("/remote/dir")
        let destination = harness.directory.appendingPathComponent("dir")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: destination.appendingPathComponent("keep"))
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }

        harness.engine.enqueueDownload(remotePath: "/remote/dir", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.first?.state, .completedUnverified)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("keep")), Data("original".utf8))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("new")), Data("done".utf8))
    }

    func testInterruptedDirectoryOverwriteLeavesTheExistingFolderAsItWas() async throws {
        let harness = try makeHarness()
        harness.backend.directories.insert("/remote/dir")
        harness.backend.folderError = TestTransferError.boom
        let destination = harness.directory.appendingPathComponent("dir")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: destination.appendingPathComponent("new"))
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }

        harness.engine.enqueueDownload(remotePath: "/remote/dir", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.first?.state, .failed)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("new")), Data("original".utf8))
    }

    func testDirectoryOverwriteThatMeetsAFolderInPlaceOfAFileChangesNothing() async throws {
        let harness = try makeHarness()
        harness.backend.directories.insert("/remote/dir")
        let destination = harness.directory.appendingPathComponent("dir")
        try FileManager.default.createDirectory(
            at: destination.appendingPathComponent("new"), withIntermediateDirectories: true
        )
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }

        harness.engine.enqueueDownload(remotePath: "/remote/dir", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .failed)
        XCTAssertTrue(record.failureReason?.contains("“new”") == true, record.failureReason ?? "")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["new"])
    }

    func testDirectoryOverwriteThatFailsHalfWayPutsTheFirstFilesBack() async throws {
        let harness = try makeHarness()
        let files = FileManager.default
        harness.backend.directories.insert("/remote/dir")
        let destination = harness.directory.appendingPathComponent("dir")
        let locked = destination.appendingPathComponent("locked")
        try files.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: locked.appendingPathComponent("file"))
        // Enough files that some come before the locked folder in any order.
        let changed = (1...8).map { "changed-\($0)" }
        for name in changed {
            try Data("old".utf8).write(to: destination.appendingPathComponent(name))
        }
        let arriving = changed + ["added", "locked/file"]
        harness.backend.folderFiles = Dictionary(uniqueKeysWithValues: arriving.map { ($0, "new") })
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }

        harness.engine.enqueueDownload(remotePath: "/remote/dir", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .failed)
        XCTAssertTrue(record.isResumable)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: destination.path).sorted(), changed + ["locked"])
        for path in changed + ["locked/file"] {
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(path)), Data("old".utf8), path)
        }
        let staging = URL(fileURLWithPath: try XCTUnwrap(record.temporaryPath), isDirectory: true)
        for path in arriving {
            XCTAssertEqual(files.contents(atPath: staging.appendingPathComponent(path).path), Data("new".utf8), path)
        }

        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        harness.engine.retry(record)
        try await harness.waitUntil { record.state == .completedUnverified }
        for path in arriving {
            XCTAssertEqual(files.contents(atPath: destination.appendingPathComponent(path).path), Data("new".utf8), path)
        }
    }

    func testFolderThatLeftSomethingOutSaysWhatAndAnEmptyOneFails() async throws {
        let failure = SFTPFolderTransferResult.FailedItem(path: "/remote/dir/x", message: "Permission denied.")
        for (count, expected) in [(1, TransferRecord.State.completedUnverified), (0, .failed)] {
            let harness = try makeHarness()
            harness.backend.directories.insert("/remote/dir")
            let result = SFTPFolderTransferResult(
                manifestHash: "abc", filesTransferred: count, bytesTransferred: 4, failed: [failure]
            )
            harness.backend.folderResult = result

            harness.engine.enqueueDownload(
                remotePath: "/remote/dir", to: harness.directory.appendingPathComponent("dir")
            )
            try await harness.waitForRecentCount(1)
            try await harness.waitForIdle()

            let record = try XCTUnwrap(harness.engine.recent.first)
            XCTAssertEqual(record.state, expected)
            XCTAssertEqual(record.failureReason, result.leftOutSummary)
            XCTAssertEqual(record.isIncompleteCopy, count > 0)
        }
    }

    func testDirectoryLateCollisionPreservesDestination() async throws {
        let harness = try makeHarness()
        harness.backend.directories.insert("/remote/dir")
        let destination = harness.directory.appendingPathComponent("dir")
        harness.backend.hold("directory:/remote/dir")
        harness.engine.enqueueDownload(remotePath: "/remote/dir", to: destination)
        try await harness.backend.waitUntilReached("directory:/remote/dir")
        try Data("arrived late".utf8).write(to: destination)
        harness.backend.release("directory:/remote/dir")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedUnverified)
        XCTAssertEqual(record.localPath, harness.directory.appendingPathComponent("dir (1)").path)
        XCTAssertEqual(try Data(contentsOf: destination), Data("arrived late".utf8))
        XCTAssertEqual(
            try Data(contentsOf: URL(fileURLWithPath: record.localPath).appendingPathComponent("new")),
            Data("done".utf8)
        )
    }

    func testFailedUploadKeepsItsTemporaryPathAndRetriesFromTheAcknowledgedOffset() async throws {
        let harness = try makeHarness()
        harness.backend.uploadErrorAfterProgress = (sent: 2, total: 6, error: TestTransferError.boom)
        harness.backend.hold("sent:/remote/retry.bin")
        let local = try harness.makeLocalFile(named: "retry.bin", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForActiveRecord { $0.bytesTransferred == 2 }
        harness.backend.release("sent:/remote/retry.bin")
        try await harness.waitForRecentCount(1)

        harness.backend.uploadErrorAfterProgress = nil
        let temporaryPath: String
        do {
            let failed = try XCTUnwrap(harness.engine.recent.first)
            XCTAssertEqual(failed.state, .failed)
            XCTAssertTrue(failed.isResumable)
            XCTAssertEqual(failed.resumeOffset, 2)
            temporaryPath = try XCTUnwrap(failed.temporaryPath)
            // More than was acknowledged, so the offset has to come from the record.
            harness.backend.remoteSizes[temporaryPath] = 5
            harness.engine.retry(failed)
        }
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let completed = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(completed.state, .completedVerified)
        XCTAssertEqual(completed.temporaryPath, temporaryPath)
        XCTAssertEqual(harness.backend.uploadStagingPaths, [temporaryPath, temporaryPath])
        XCTAssertEqual(harness.backend.uploadResumeOffsets, [0, 2])
    }

    func testResumedUploadStartsAtTheAcknowledgedOffset() async throws {
        let harness = try makeHarness(autoStart: false)
        let local = try harness.makeLocalFile(named: "gap.bin", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        // The server's file is longer than what was acknowledged, so it can
        // hold a gap between the two.
        harness.backend.remoteSizes["/remote/.termex-tmp-gap.bin"] = 5
        do {
            let record = try XCTUnwrap(harness.engine.active.first)
            record.temporaryPath = "/remote/.termex-tmp-gap.bin"
            record.state = .resumable
            record.isResumable = true
            record.resumeOffset = 2
            record.bytesTransferred = 2
            record.bytesTotal = 6
            harness.engine.retry(record)
        }
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.uploadResumeOffsets, [2])
        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
    }

    func testRetryAfterMismatchUploadsFromTheStart() async throws {
        let harness = try makeHarness()
        harness.backend.verifyOutcome = .mismatch(local: "abc123", remote: "different")
        let local = try harness.makeLocalFile(named: "bad-copy.bin", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        harness.backend.verifyOutcome = .verified
        do {
            let failed = try XCTUnwrap(harness.engine.recent.first)
            XCTAssertEqual(failed.failureReason, "integrityMismatch")
            // The bad copy is still on the server with its full length.
            let temporaryPath = try XCTUnwrap(failed.temporaryPath)
            harness.backend.remoteSizes[temporaryPath] = 6
            harness.engine.retry(failed)
        }
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.uploadResumeOffsets, [0, 0])
        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
    }

    // MARK: - Resume checks the remote file is unchanged

    /// Runs a download that fails at once, then leaves a 3-byte partial of a
    /// 10-byte file in its temporary path, tagged as the backend tags it from
    /// FSTAT of the opened file, as an interrupted transfer would.
    private func failedDownloadWithPartial(
        _ harness: EngineHarness,
        name: String,
        remoteAtStart: RemoteFileMetadata?
    ) async throws -> (record: TransferRecord, temporaryPath: String) {
        let remotePath = "/remote/\(name)"
        harness.backend.remoteMetadata[remotePath] = remoteAtStart
        harness.backend.downloadError = TestTransferError.boom
        harness.engine.enqueueDownload(remotePath: remotePath, to: harness.directory.appendingPathComponent(name))
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        let temporaryPath = try XCTUnwrap(record.temporaryPath)
        // The engine never tags a partial from its own STAT.
        XCTAssertNil(harness.backend.downloadAttempts.first?.fingerprint, "engine tagged the partial from its STAT")
        try appendPartial("abc", to: temporaryPath)
        PartialDownloadFingerprint.tag(
            URL(fileURLWithPath: temporaryPath),
            size: remoteAtStart?.size,
            modifiedTime: remoteAtStart?.modifiedTime
        )
        record.isResumable = true
        record.resumeOffset = 3
        record.bytesTransferred = 3
        record.bytesTotal = 10
        harness.backend.downloadError = nil
        harness.backend.downloadAttempts = []
        return (record, temporaryPath)
    }

    /// Appends in place so an extended attribute on the file survives.
    private func appendPartial(_ text: String, to path: String) throws {
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: path))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    func testDownloadRetryUsesStableTempFileAndLocalTempSize() async throws {
        let harness = try makeHarness()
        let remote = RemoteFileMetadata(size: 10, modifiedTime: 100)
        let (failed, temporaryPath) = try await failedDownloadWithPartial(
            harness, name: "download.bin", remoteAtStart: remote
        )

        harness.engine.retry(failed)
        try await harness.waitForIdle()

        let completed = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(completed.state, .completedVerified)
        XCTAssertEqual(completed.temporaryPath, temporaryPath)
        XCTAssertEqual(harness.backend.downloadAttempts.map(\.offset), [3])
        XCTAssertEqual(harness.backend.downloadAttempts.first?.partial, Data("abc".utf8))
        XCTAssertNil(PartialDownloadFingerprint.read(at: URL(fileURLWithPath: completed.localPath)))
    }

    func testDownloadResumeRestartsFromZeroWhenRemoteChanged() async throws {
        let cases: [(name: String, now: RemoteFileMetadata?)] = [
            ("grown.bin", RemoteFileMetadata(size: 12, modifiedTime: 100)),
            ("truncated.bin", RemoteFileMetadata(size: 2, modifiedTime: 100)),
            ("touched.bin", RemoteFileMetadata(size: 10, modifiedTime: 200)),
            ("missing.bin", nil),
        ]
        for testCase in cases {
            let harness = try makeHarness()
            let (failed, _) = try await failedDownloadWithPartial(
                harness, name: testCase.name, remoteAtStart: RemoteFileMetadata(size: 10, modifiedTime: 100)
            )
            harness.backend.remoteMetadata["/remote/\(testCase.name)"] = testCase.now

            harness.engine.retry(failed)
            try await harness.waitForIdle()

            let attempt = try XCTUnwrap(harness.backend.downloadAttempts.first, testCase.name)
            XCTAssertEqual(attempt.offset, 0, testCase.name)
            XCTAssertNotEqual(attempt.partial, Data("abc".utf8), "\(testCase.name) appended to a stale partial")
            // The stale tag went with the partial; only FSTAT of the file the
            // backend opens may tag the new one.
            XCTAssertNil(attempt.fingerprint, testCase.name)
        }
    }

    /// The engine's STAT saw A but the backend may open B: a fresh download
    /// must not carry A's tag into the partial.
    func testFreshDownloadIsNotTaggedFromEngineStat() async throws {
        let harness = try makeHarness()
        harness.backend.remoteMetadata["/remote/fresh.bin"] = RemoteFileMetadata(size: 10, modifiedTime: 100)

        harness.engine.enqueueDownload(remotePath: "/remote/fresh.bin", to: harness.directory.appendingPathComponent("fresh.bin"))
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.downloadAttempts.count, 1)
        XCTAssertNil(harness.backend.downloadAttempts.first?.fingerprint)
    }

    func testFreshDownloadsAskOnceForEachRemotePath() async throws {
        let harness = try makeHarness()
        harness.backend.directories = ["/remote/folder"]
        harness.backend.remoteMetadata = [
            "/remote/one.bin": RemoteFileMetadata(size: 10, modifiedTime: 100),
            "/remote/two.bin": RemoteFileMetadata(size: 10, modifiedTime: 100),
            "/remote/empty.bin": RemoteFileMetadata(size: 0, modifiedTime: 100),
        ]
        let names = ["one.bin", "two.bin", "empty.bin", "folder"]

        harness.engine.enqueueDownloads(names.map { ("/remote/\($0)", harness.directory.appendingPathComponent($0)) })
        try await harness.waitForRecentCount(names.count)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.pathRequests, names.map { "type /remote/\($0)" })
        XCTAssertEqual(harness.backend.downloadAttempts.map(\.offset), [0, 0, 0, 0])
        XCTAssertTrue(harness.engine.recent.allSatisfy { $0.state == .completedVerified || $0.remotePath == "/remote/folder" })
    }

    func testFreshDownloadStopsWhenTheRemoteTypeIsUnknown() async throws {
        let harness = try makeHarness()
        harness.backend.transientDirectoryErrors = [TestTransferError.boom]

        harness.engine.enqueueDownload(remotePath: "/remote/a.bin", to: harness.directory.appendingPathComponent("a.bin"))
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.pathRequests, ["type /remote/a.bin"])
        XCTAssertTrue(harness.backend.downloadAttempts.isEmpty)
        XCTAssertEqual(harness.engine.recent.first?.state, .failed)
    }

    func testFreshDownloadCancelledDuringTheFirstQuestionAsksNothingElse() async throws {
        let harness = try makeHarness()
        harness.backend.hold("type:/remote/a.bin")
        harness.engine.enqueueDownload(remotePath: "/remote/a.bin", to: harness.directory.appendingPathComponent("a.bin"))
        try await harness.backend.waitUntilReached("type:/remote/a.bin")
        let record = try XCTUnwrap(harness.engine.active.first)

        harness.engine.cancel(recordID: record.id)
        harness.backend.release("type:/remote/a.bin")
        try await harness.waitUntil { !harness.engine.isWorkerRunning }

        XCTAssertEqual(record.state, .cancelled)
        XCTAssertEqual(harness.backend.pathRequests, ["type /remote/a.bin"])
        XCTAssertTrue(harness.backend.downloadAttempts.isEmpty)
    }

    func testEmptyLeftoverIsReplacedWithoutAnotherQuestion() async throws {
        let harness = try makeHarness()
        let (failed, temporaryPath) = try await failedDownloadWithPartial(
            harness, name: "leftover.bin", remoteAtStart: RemoteFileMetadata(size: 10, modifiedTime: 100)
        )
        // Tagged when the file was opened, but no byte arrived.
        try FileHandle(forWritingTo: URL(fileURLWithPath: temporaryPath)).truncate(atOffset: 0)
        harness.backend.pathRequests = []

        harness.engine.retry(failed)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.pathRequests, ["type /remote/leftover.bin"])
        let attempt = try XCTUnwrap(harness.backend.downloadAttempts.first)
        XCTAssertEqual(attempt.offset, 0)
        XCTAssertNil(attempt.partial, "the stale file must be gone")
        XCTAssertNil(attempt.fingerprint)
    }

    /// Bytes that may not be resumed also start at 0, but they are on disk.
    func testPartialThatMayNotBeResumedIsKeptWhenTheServerDoesNotAnswer() async throws {
        let harness = try makeHarness()
        let (failed, temporaryPath) = try await failedDownloadWithPartial(
            harness, name: "kept.bin", remoteAtStart: RemoteFileMetadata(size: 10, modifiedTime: 100)
        )
        harness.backend.pathRequests = []
        harness.backend.metadataError = SSHCoreError.connectionLost
        harness.backend.hold("metadata:/remote/kept.bin")
        failed.isResumable = false

        harness.engine.retry(failed)
        try await harness.backend.waitUntilReached("metadata:/remote/kept.bin")
        harness.backend.release("metadata:/remote/kept.bin")
        try await harness.waitForActiveRecord { $0.retryCount == 1 }

        XCTAssertEqual(harness.backend.pathRequests, ["type /remote/kept.bin", "metadata /remote/kept.bin"])
        XCTAssertTrue(harness.backend.downloadAttempts.isEmpty)
        XCTAssertEqual(FileManager.default.contents(atPath: temporaryPath), Data("abc".utf8))
        harness.engine.cancelAll()
    }

    /// The tag the live backend writes from FSTAT of the opened handle.
    func testOpenedFileTagNeedsSizeAndModificationTime() throws {
        let harness = try makeHarness(autoStart: false)
        let partial = harness.directory.appendingPathComponent(".partial")
        FileManager.default.createFile(atPath: partial.path, contents: nil)

        PartialDownloadFingerprint.tag(partial, size: 8, modifiedTime: 200)
        XCTAssertEqual(PartialDownloadFingerprint.read(at: partial), RemoteFileMetadata(size: 8, modifiedTime: 200))
        PartialDownloadFingerprint.tag(partial, size: nil, modifiedTime: 300)
        XCTAssertNil(PartialDownloadFingerprint.read(at: partial), "an untaggable opened file must clear the old tag")
        PartialDownloadFingerprint.tag(partial, size: 8, modifiedTime: 200)
        PartialDownloadFingerprint.tag(partial, size: 8, modifiedTime: nil)
        XCTAssertNil(PartialDownloadFingerprint.read(at: partial))
    }

    func testDownloadResumeWithoutRemoteModificationTimeRestartsFromZero() async throws {
        let harness = try makeHarness()
        let sizeOnly = RemoteFileMetadata(size: 10, modifiedTime: nil)
        let (failed, _) = try await failedDownloadWithPartial(harness, name: "no-mtime.bin", remoteAtStart: sizeOnly)

        harness.engine.retry(failed)
        try await harness.waitForIdle()

        // Same size, no time on either side: the change cannot be ruled out.
        XCTAssertEqual(harness.backend.downloadAttempts.map(\.offset), [0])
        XCTAssertNotEqual(harness.backend.downloadAttempts.first?.partial, Data("abc".utf8))
    }

    func testDownloadResumeWithoutRecordedFingerprintRestartsFromZero() async throws {
        let harness = try makeHarness()
        let remote = RemoteFileMetadata(size: 10, modifiedTime: 100)
        let (failed, temporaryPath) = try await failedDownloadWithPartial(
            harness, name: "legacy.bin", remoteAtStart: remote
        )
        // A partial written before fingerprints existed carries none.
        PartialDownloadFingerprint.remove(from: URL(fileURLWithPath: temporaryPath))

        harness.engine.retry(failed)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.downloadAttempts.map(\.offset), [0])
    }

    func testDownloadResumeKeepsPartialWhenRemoteStatFails() async throws {
        let harness = try makeHarness()
        let (failed, temporaryPath) = try await failedDownloadWithPartial(
            harness, name: "stat-fails.bin", remoteAtStart: RemoteFileMetadata(size: 10, modifiedTime: 100)
        )
        harness.backend.metadataError = TestTransferError.boom

        harness.engine.retry(failed)
        try await harness.waitForIdle()

        XCTAssertTrue(harness.backend.downloadAttempts.isEmpty)
        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .failed)
        XCTAssertTrue(record.isResumable)
        XCTAssertEqual(FileManager.default.contents(atPath: temporaryPath), Data("abc".utf8))
    }

    // MARK: - Persisted unsafe download destinations (#34 follow-up)

    func testRestoredUnsafeDownloadDestinationsFailInsteadOfQueueing() throws {
        let unsafePaths = [
            "/dl/../../evil.bin",
            "/dl/ok/..",
            "/dl/.",
            "/dl/x/../\u{301}y",
            "",
            // A pre-#34 listing name "sub/x" stored as a nested destination.
            "/dl/sub/x",
            "/elsewhere/x",
            "/dl/other.bin",
            "/dl/x.zzzzzz",
        ]
        for (index, unsafePath) in unsafePaths.enumerated() {
            let container = try ModelContainer(
                for: TransferRecord.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            )
            let context = container.mainContext
            let safe = TransferRecord(
                serverID: "server-unsafe", kind: .download,
                localPath: "/dl/safe..bin", remotePath: "/remote/safe..bin", bytesTotal: 0,
                createdAt: Date(timeIntervalSince1970: 1)
            )
            // Keep Both renames the leaf; that stays a valid destination.
            let renamed = TransferRecord(
                serverID: "server-unsafe", kind: .download,
                localPath: "/dl/report (2).txt", remotePath: "~/report.txt", bytesTotal: 0,
                createdAt: Date(timeIntervalSince1970: 1.5)
            )
            let unsafe = TransferRecord(
                serverID: "server-unsafe", kind: .download,
                localPath: unsafePath, remotePath: "/remote/x", bytesTotal: 10,
                createdAt: Date(timeIntervalSince1970: 2)
            )
            if index.isMultiple(of: 2) {
                unsafe.state = .resumable
                unsafe.isResumable = true
                unsafe.bytesTransferred = 3
            }
            // A typed `~` download whose remote path was resolved on its first run.
            let home = TransferRecord(
                serverID: "server-unsafe", kind: .download,
                localPath: "/dl/~", remotePath: "/home/user", bytesTotal: 0,
                createdAt: Date(timeIntervalSince1970: 1.7)
            )
            context.insert(safe)
            context.insert(renamed)
            context.insert(home)
            context.insert(unsafe)
            try context.save()
            let unsafeID = unsafe.id

            let engine = TransferEngine(
                serverID: "server-unsafe",
                host: SSHHost(hostname: "example.com", username: "user"),
                auth: .none,
                modelContext: context,
                backendFactory: { _ in MockTransferBackend() },
                livenessGuard: LivenessGuard(),
                autoStart: false,
                downloadRoots: [URL(fileURLWithPath: "/dl", isDirectory: true)]
            )
            defer { engine.testTearDown() }

            XCTAssertEqual(
                engine.active.map(\.localPath),
                ["/dl/safe..bin", "/dl/report (2).txt", "/dl/~"],
                "\(unsafePath.debugDescription) stayed queued"
            )
            let rejected = try XCTUnwrap(engine.recent.first { $0.id == unsafeID }, unsafePath.debugDescription)
            XCTAssertEqual(rejected.state, .failed)
            XCTAssertEqual(rejected.failureReason, "unsafeDestination")
            XCTAssertFalse(rejected.isResumable)
        }
    }

    /// A remote extension of six hex digits must not be mistaken for the
    /// Keep Both fallback suffix: `archive (1).abcdef` of `archive.abcdef`.
    func testKeepBothNameWithHexExtensionSurvivesRestoreAndRetry() async throws {
        let container = try ModelContainer(
            for: TransferRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let restored = TransferRecord(
            serverID: "server-hex", kind: .download,
            localPath: "/dl/archive (1).abcdef", remotePath: "/remote/archive.abcdef", bytesTotal: 10
        )
        restored.state = .resumable
        restored.isResumable = true
        restored.bytesTransferred = 3
        container.mainContext.insert(restored)
        try container.mainContext.save()
        let engine = TransferEngine(
            serverID: "server-hex",
            host: SSHHost(hostname: "example.com", username: "user"),
            auth: .none,
            modelContext: container.mainContext,
            backendFactory: { _ in MockTransferBackend() },
            livenessGuard: LivenessGuard(),
            autoStart: false,
            downloadRoots: [URL(fileURLWithPath: "/dl", isDirectory: true)]
        )
        defer { engine.testTearDown() }
        XCTAssertEqual(engine.active.map(\.localPath), ["/dl/archive (1).abcdef"])

        // Retry: a failed run of the same Keep Both name is retried, not rejected.
        let harness = try makeHarness()
        harness.backend.downloadError = TestTransferError.boom
        harness.engine.enqueueDownload(
            remotePath: "/remote/archive.abcdef",
            to: harness.directory.appendingPathComponent("archive (1).abcdef")
        )
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()
        let failed = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(failed.failureReason, "boom")
        harness.backend.downloadError = nil
        harness.engine.retry(failed)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
        XCTAssertEqual(harness.backend.downloadAttempts.count, 2)
    }

    func testNewDownloadOutsideRootOrNestedFailsWithoutTransfer() async throws {
        let harness = try makeHarness()
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString).txt")
        harness.engine.enqueueDownloads([
            (remotePath: "/remote/x.txt", localFinal: harness.directory.appendingPathComponent("sub/x.txt")),
            (remotePath: "/remote/\(outside.lastPathComponent)", localFinal: outside),
            (remotePath: "/remote/y.txt", localFinal: harness.directory.appendingPathComponent("z.txt")),
        ])
        try await harness.waitForRecentCount(3)
        try await harness.waitForIdle()

        XCTAssertTrue(harness.backend.downloadAttempts.isEmpty)
        XCTAssertEqual(Set(harness.engine.recent.map(\.failureReason)), ["unsafeDestination"])
    }

    func testUnsafeDownloadDestinationFailsWithoutTransferIncludingRetry() async throws {
        let harness = try makeHarness()
        let destination = harness.directory.appendingPathComponent("..")

        harness.engine.enqueueDownload(remotePath: "/remote/x", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()
        let failed = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(failed.failureReason, "unsafeDestination")

        harness.engine.retry(failed)
        try await harness.waitForIdle()

        XCTAssertTrue(harness.backend.downloadAttempts.isEmpty)
        XCTAssertEqual(harness.engine.recent.first?.state, .failed)
        XCTAssertEqual(harness.engine.recent.first?.failureReason, "unsafeDestination")
    }

    // MARK: - #39 pause and cancel stop the worker

    func testPauseStopsWorkerBeforeNextQueuedTransfer() async throws {
        let harness = try makeHarness(backgroundRetryDelay: -1)
        harness.backend.stallUploadCount = 1
        let first = try harness.makeLocalFile(named: "pause-first.txt", contents: "abcdef")
        let second = try harness.makeLocalFile(named: "pause-second.txt", contents: "ghijkl")

        harness.engine.enqueueUpload(localFiles: [first, second], to: "/remote")
        try await harness.waitForActiveRecord { record in
            record.remotePath == "/remote/pause-first.txt" && record.state == .running && record.bytesTransferred > 0
        }

        harness.engine.pauseForBackgroundExpiration()
        try await harness.waitForWorkerToStop()

        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/pause-first.txt"])
        let states = Dictionary(uniqueKeysWithValues: harness.engine.active.map { ($0.remotePath, $0.state) })
        XCTAssertEqual(states["/remote/pause-first.txt"], .resumable)
        XCTAssertEqual(states["/remote/pause-second.txt"], .queued)
        XCTAssertTrue(harness.engine.recent.isEmpty)
    }

    func testPauseDuringPreTransferCheckDoesNotStartTransfer() async throws {
        let harness = try makeHarness(backgroundRetryDelay: -1)
        harness.backend.hold("exists:/remote/held.txt")
        let local = try harness.makeLocalFile(named: "held.txt", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.backend.waitUntilReached("exists:/remote/held.txt")
        harness.engine.pauseForBackgroundExpiration()
        harness.backend.release("exists:/remote/held.txt")
        try await harness.waitForWorkerToStop()

        XCTAssertTrue(harness.backend.uploadedPaths.isEmpty)
        let record = try XCTUnwrap(harness.engine.active.first)
        XCTAssertEqual(record.state, .queued)
        XCTAssertEqual(record.failureReason, "backgroundExpired")
    }

    func testPauseMidTransferWithConnectionErrorStaysPaused() async throws {
        let harness = try makeHarness(backgroundRetryDelay: -1)
        harness.backend.stallUploadCount = 1
        harness.backend.errorWhenStallCancelled = SFTPError.connectionLost
        let local = try harness.makeLocalFile(named: "pause-drop.txt", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForActiveRecord { $0.state == .running && $0.bytesTransferred > 0 }

        harness.engine.pauseForBackgroundExpiration()
        try await harness.waitForWorkerToStop()

        let record = try XCTUnwrap(harness.engine.active.first)
        XCTAssertEqual(record.state, .resumable)
        XCTAssertEqual(record.failureReason, "backgroundExpired")
        XCTAssertEqual(record.retryCount, 0)
        XCTAssertTrue(harness.engine.recent.isEmpty)
    }

    func testCancellingRunningTransferWithConnectionErrorStaysCancelled() async throws {
        let harness = try makeHarness()
        harness.backend.stallUploadCount = 1
        harness.backend.errorWhenStallCancelled = SFTPError.connectionLost
        let first = try harness.makeLocalFile(named: "cancel-drop.txt", contents: "abcdef")
        let second = try harness.makeLocalFile(named: "after-drop.txt", contents: "ghijkl")

        harness.engine.enqueueUpload(localFiles: [first, second], to: "/remote")
        try await harness.waitForActiveRecord { $0.remotePath == "/remote/cancel-drop.txt" && $0.bytesTransferred > 0 }
        let runningID = try XCTUnwrap(harness.engine.active.first { $0.remotePath == "/remote/cancel-drop.txt" }?.id)

        harness.engine.cancel(recordID: runningID)
        try await harness.waitForRecentCount(2)
        try await harness.waitForIdle()

        let states = Dictionary(uniqueKeysWithValues: harness.engine.recent.map { ($0.remotePath, $0.state) })
        XCTAssertEqual(states["/remote/cancel-drop.txt"], .cancelled)
        XCTAssertEqual(states["/remote/after-drop.txt"], .completedVerified)
    }

    func testResumeOnPausedRowRestartsIt() async throws {
        let harness = try makeHarness(backgroundRetryDelay: -1)
        harness.backend.stallUploadCount = 1
        let local = try harness.makeLocalFile(named: "resume-row.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForActiveRecord { $0.state == .running && $0.bytesTransferred > 0 }
        harness.engine.pauseForBackgroundExpiration()
        try await harness.waitForWorkerToStop()
        let paused = try XCTUnwrap(harness.engine.active.first)
        XCTAssertEqual(paused.state, .resumable)

        // The row's Resume button calls retry.
        harness.engine.retry(paused)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
        XCTAssertEqual(harness.backend.uploadedPaths.count, 2)
    }

    func testCancellingRetriedRunningTransferStopsIt() async throws {
        let harness = try makeHarness()
        harness.backend.uploadError = TestTransferError.boom
        let first = try harness.makeLocalFile(named: "retried.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [first], to: "/remote")
        try await harness.waitForRecentCount(1)
        harness.backend.uploadError = nil
        harness.backend.stallUploadCount = 1
        let failed = try XCTUnwrap(harness.engine.recent.first)
        harness.engine.retry(failed)
        try await harness.waitForActiveRecord { $0.state == .running && $0.bytesTransferred > 0 }

        harness.engine.cancel(recordID: failed.id)
        try await harness.waitForWorkerToStop()

        XCTAssertEqual(harness.engine.recent.first?.state, .cancelled)
        XCTAssertTrue(harness.engine.active.isEmpty)
    }

    func testRestartAfterPauseWaitsForOldWorkerAndKeepsNewWorker() async throws {
        let harness = try makeHarness(backgroundRetryDelay: -1)
        harness.backend.hold("upload:/remote/stale-a.txt")
        let first = try harness.makeLocalFile(named: "stale-a.txt", contents: "abcdef")
        let second = try harness.makeLocalFile(named: "stale-b.txt", contents: "ghijkl")

        harness.engine.enqueueUpload(localFiles: [first, second], to: "/remote")
        try await harness.backend.waitUntilReached("upload:/remote/stale-a.txt")

        // The old worker is cancelled but stays stuck in the backend while the
        // background retry re-arms the paused record and starts a newer worker.
        harness.engine.pauseForBackgroundExpiration()
        harness.engine.retryResumableTransfersIfNetworkAvailable()
        XCTAssertTrue(harness.engine.isWorkerRunning)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/stale-a.txt"], "two workers ran at once")

        harness.backend.release("upload:/remote/stale-a.txt")
        try await harness.waitForRecentCount(2)
        try await harness.waitForIdle()

        // The old worker's unwind must not cancel the re-armed record.
        XCTAssertEqual(
            harness.backend.uploadedPaths,
            ["/remote/stale-a.txt", "/remote/stale-a.txt", "/remote/stale-b.txt"]
        )
        XCTAssertEqual(Set(harness.engine.recent.map(\.state)), [.completedVerified])
        XCTAssertFalse(harness.engine.isWorkerRunning)
    }

    func testHandoverDoesNotWaitForBackendCloseThatNeverReturns() async throws {
        let harness = try makeHarness(backgroundRetryDelay: -1)
        harness.backend.stallUploadCount = 1
        harness.backend.hold("close")
        let local = try harness.makeLocalFile(named: "close-hangs.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForActiveRecord { $0.state == .running && $0.bytesTransferred > 0 }

        harness.engine.pauseForBackgroundExpiration()
        // The stopped worker unwinds, then its backend close never returns.
        try await harness.backend.waitUntilReached("close")
        harness.engine.retryResumableTransfersIfNetworkAvailable()
        try await harness.waitForRecentCount(1)

        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
        harness.backend.release("close")
    }

    func testEnqueueAfterCancelAllWaitsForOldWorkerAndKeepsNewWorker() async throws {
        let harness = try makeHarness()
        harness.backend.hold("upload:/remote/old.txt")
        let old = try harness.makeLocalFile(named: "old.txt", contents: "abcdef")
        let new = try harness.makeLocalFile(named: "new.txt", contents: "ghijkl")

        harness.engine.enqueueUpload(localFiles: [old], to: "/remote")
        try await harness.backend.waitUntilReached("upload:/remote/old.txt")
        harness.engine.cancelAll()
        harness.engine.enqueueUpload(localFiles: [new], to: "/remote")
        XCTAssertTrue(harness.engine.isWorkerRunning)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/old.txt"], "two workers ran at once")

        harness.backend.release("upload:/remote/old.txt")
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/old.txt", "/remote/new.txt"])
        XCTAssertEqual(harness.engine.recent.first { $0.remotePath == "/remote/old.txt" }?.state, .cancelled)
        XCTAssertEqual(harness.engine.recent.first { $0.remotePath == "/remote/new.txt" }?.state, .completedVerified)
        XCTAssertFalse(harness.engine.isWorkerRunning)
    }

    func testRetryingSameFailedTransferTwiceDoesNotDuplicateQueueEntry() async throws {
        let harness = try makeHarness()
        harness.backend.uploadError = TestTransferError.boom
        let local = try harness.makeLocalFile(named: "retry-once.txt", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)

        harness.backend.uploadError = nil
        let failedID: UUID
        do {
            let failed = try XCTUnwrap(harness.engine.recent.first)
            failedID = failed.id
            harness.engine.retry(failed)
        }
        let active = try XCTUnwrap(harness.engine.active.first(where: { $0.id == failedID }))
        harness.engine.retry(active)

        XCTAssertEqual(harness.engine.active.count, 1)
        XCTAssertEqual(harness.engine.active.first?.id, failedID)
        XCTAssertEqual(harness.engine.active.first?.state, .queued)
        XCTAssertTrue(harness.engine.recent.isEmpty)
    }

    func testBackgroundPauseKeepsTransferResumable() async throws {
        let harness = try makeHarness(autoStart: false)
        let local = try harness.makeLocalFile(named: "pause.bin", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        let snapshot: (state: TransferRecord.State, reason: String?, id: UUID)
        do {
            let record = try XCTUnwrap(harness.engine.active.first)
            record.state = .running
            record.bytesTotal = 6
            record.bytesTransferred = 3
            record.resumeOffset = 3
            record.isResumable = true

            harness.guarder.pauseAllActive()
            snapshot = (state: record.state, reason: record.failureReason, id: record.id)
        }

        XCTAssertEqual(snapshot.state, .resumable)
        XCTAssertEqual(snapshot.reason, "backgroundExpired")
        XCTAssertTrue(harness.engine.active.contains { $0.id == snapshot.id })
        XCTAssertTrue(harness.engine.recent.isEmpty)
    }

    func testBackgroundPauseDoesNotBecomeCancelledWhenWorkerUnwinds() async throws {
        let harness = try makeHarness(backgroundRetryDelay: -1)
        harness.backend.stallUploadAfterProgress = true
        harness.backend.hold("stopped:/remote/pause-running.bin")
        let local = try harness.makeLocalFile(named: "pause-running.bin", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForActiveRecord { record in
            record.state == .running && record.bytesTransferred > 0
        }
        let recordID = try XCTUnwrap(harness.engine.active.first?.id)

        harness.guarder.pauseAllActive()
        // The upload ends only some time after the pause.
        try await harness.backend.waitUntilReached("stopped:/remote/pause-running.bin")
        XCTAssertEqual(harness.engine.active.map(\.state), [.resumable])
        harness.backend.release("stopped:/remote/pause-running.bin")
        // The worker closes its backend last, when it no longer changes the record.
        try await harness.backend.waitUntilReached("close")

        let snapshot = try {
            let record = try XCTUnwrap(
                harness.engine.active.first(where: { $0.id == recordID })
                    ?? harness.engine.recent.first(where: { $0.id == recordID })
            )
            return (
                state: record.state,
                reason: record.failureReason,
                resumable: record.isResumable,
                resumeOffset: record.resumeOffset,
                bytesTransferred: record.bytesTransferred
            )
        }()
        XCTAssertEqual(snapshot.state, .resumable)
        XCTAssertEqual(snapshot.reason, "backgroundExpired")
        XCTAssertTrue(snapshot.resumable)
        XCTAssertEqual(snapshot.resumeOffset, snapshot.bytesTransferred)
        XCTAssertTrue(harness.engine.recent.isEmpty)
    }

    func testBackgroundPauseWithoutProgressStillRetriesQueuedTransfers() async throws {
        let harness = try makeHarness(
            autoStart: false,
            backgroundRetryDelay: -1,
            notificationsEnabled: { true }
        )
        let first = try harness.makeLocalFile(named: "queued-pause-1.bin", contents: "abcdef")
        let second = try harness.makeLocalFile(named: "queued-pause-2.bin", contents: "ghijkl")

        harness.engine.enqueueUpload(localFiles: [first, second], to: "/remote")
        do {
            let running = try XCTUnwrap(harness.engine.active.first)
            running.state = .running
            running.failureReason = nil
        }

        harness.guarder.pauseAllActive()
        harness.engine.retryResumableTransfersIfNetworkAvailable()
        try await harness.waitForRecentCount(2)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.count, 2)
        XCTAssertEqual(harness.backgroundRetryNotificationCount, 2)
        XCTAssertEqual(
            Set(harness.engine.recent.map(\.state)),
            Set([.completedVerified])
        )
    }

    func testBackgroundRetryRequiresNetwork() async throws {
        let harness = try makeHarness(
            autoStart: false,
            backgroundRetryDelay: -1,
            isNetworkAvailable: { false }
        )
        let local = try harness.makeLocalFile(named: "offline.bin", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        let recordID: UUID
        do {
            let record = try XCTUnwrap(harness.engine.active.first)
            recordID = record.id
            record.state = .running
            record.bytesTotal = 6
            record.bytesTransferred = 3
            record.resumeOffset = 3
            record.isResumable = true
        }

        harness.guarder.pauseAllActive()
        harness.engine.retryResumableTransfersIfNetworkAvailable()

        let state = try XCTUnwrap(harness.engine.active.first(where: { $0.id == recordID })?.state)
        XCTAssertEqual(state, .resumable)
        XCTAssertTrue(harness.backend.uploadResumeOffsets.isEmpty)
        XCTAssertEqual(harness.backgroundRetryNotificationCount, 0)
    }

    func testBackgroundRetryResumesAndNotifiesOnlyWhenEnabled() async throws {
        for isEnabled in [false, true] {
            let setting = Counter()
            setting.value = isEnabled ? 0 : 1
            let harness = try makeHarness(
                autoStart: false,
                backgroundRetryDelay: -1,
                isNetworkAvailable: { true },
                notificationsEnabled: { setting.value == 1 }
            )
            // Changed in Settings while the engine exists.
            setting.value = isEnabled ? 1 : 0
            let local = try harness.makeLocalFile(named: "resume.bin", contents: "abcdef")

            harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
            do {
                let record = try XCTUnwrap(harness.engine.active.first)
                record.state = .running
                record.temporaryPath = "/remote/.termex-tmp-resume.bin"
                record.bytesTotal = 6
                record.bytesTransferred = 3
                record.resumeOffset = 3
                record.isResumable = true
            }
            harness.backend.remoteSizes["/remote/.termex-tmp-resume.bin"] = 3

            harness.guarder.pauseAllActive()
            harness.engine.retryResumableTransfersIfNetworkAvailable()
            try await harness.waitForRecentCount(1)
            try await harness.waitForIdle()

            let completed = try XCTUnwrap(harness.engine.recent.first)
            XCTAssertEqual(completed.state, .completedVerified)
            XCTAssertEqual(harness.backend.uploadResumeOffsets, [3])
            XCTAssertEqual(harness.backgroundRetryNotificationCount, isEnabled ? 1 : 0, "enabled: \(isEnabled)")
        }
    }

    func testConnectionErrorMidQueueDoesNotCascadeToRemainingTransfers() async throws {
        try await assertReconnectReplacesTheBackend(after: SFTPError.channelClosed)
    }

    /// What a request on a session with a dead TCP connection really throws.
    func testClosedChannelErrorMidQueueDoesNotCascadeToRemainingTransfers() async throws {
        try await assertReconnectReplacesTheBackend(after: ChannelError.ioOnClosedChannel)
    }

    /// The first upload fails once with a connection error. The engine has to
    /// close that backend and go on with a new one, rather than fail the whole
    /// queue on a dead session.
    private func assertReconnectReplacesTheBackend(
        after error: any Error, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let harness = try makeHarness(autoStart: false)
        let replacement = MockTransferBackend()
        harness.backends.replacement = replacement
        let journal = BackendJournal()
        harness.backend.journal = (name: "failed", entries: journal)
        replacement.journal = (name: "new", entries: journal)
        harness.backend.transientUploadErrors = [error]
        let files = try ["first.bin", "second.bin"].map { try harness.makeLocalFile(named: $0, contents: $0) }

        harness.engine.enqueueUpload(localFiles: files, to: "/remote")
        try await harness.startInQueueOrder()
        try await harness.waitForRecentCount(2)
        try await harness.waitForIdle()
        try await harness.waitUntil { journal.entries.last?.hasSuffix("close") == true }

        XCTAssertEqual(
            journal.entries,
            ["failed: upload /remote/first.bin", "failed: close",
             "new: upload /remote/first.bin", "new: upload /remote/second.bin", "new: close"],
            file: file, line: line
        )
        XCTAssertEqual(
            harness.engine.recent.map(\.state), [.completedVerified, .completedVerified], file: file, line: line
        )
    }

    func testReconnectedTransferShowsRunningOnceDataFlows() async throws {
        let harness = try makeHarness()
        harness.backend.transientUploadErrors = [SFTPError.channelClosed]
        harness.backend.stallUploadCount = 1
        let local = try harness.makeLocalFile(named: "reconnected.bin", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForActiveRecord { $0.state == .retrying }
        try await harness.waitForActiveRecord { $0.state == .running && $0.bytesTransferred > 0 }

        XCTAssertEqual(harness.engine.active.first?.retryCount, 1)

        // The stalled upload has to end before the store of this test goes away.
        harness.engine.cancelAll()
        try await harness.waitForWorkerToStop()
    }

    func testPausesDoNotUseUpTheReconnectAttempts() async throws {
        let harness = try makeHarness(backgroundRetryDelay: -1)
        harness.backend.stallUploadAfterProgress = true
        let local = try harness.makeLocalFile(named: "paused-often.bin", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        for round in 1...3 {
            try await harness.waitForActiveRecord {
                $0.state == .running && $0.bytesTransferred > 0 && harness.backend.uploadedPaths.count == round
            }
            harness.engine.pauseForBackgroundExpiration()
            let paused = try XCTUnwrap(harness.engine.active.first)
            XCTAssertEqual(paused.state, .resumable)
            if round == 3 {
                harness.backend.stallUploadAfterProgress = false
                harness.backend.transientUploadErrors = [SFTPError.channelClosed]
            }
            harness.engine.retry(paused)
        }
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
        XCTAssertTrue(harness.backend.transientUploadErrors.isEmpty)
    }

    func testReconnectWaitsWhileThereIsNoNetwork() async throws {
        let network = Counter()
        let harness = try makeHarness(isNetworkAvailable: { network.value > 0 })
        harness.backend.transientUploadErrors = [SFTPError.channelClosed]
        let local = try harness.makeLocalFile(named: "offline-wait.bin", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")

        // The first attempt follows after one second when there is a network.
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(harness.engine.active.map(\.state), [.retrying])
        XCTAssertTrue(harness.backend.uploadedPaths.isEmpty)

        network.value = 1
        try await harness.waitForRecentCount(1)
        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
    }

    func testOverwriteChoiceSurvivesAReconnect() async throws {
        let harness = try makeHarness()
        harness.backend.exists = true
        harness.backend.transientUploadErrors = [SFTPError.channelClosed]
        var prompts = 0
        harness.policy.uiPresenter = { _, _, _ in
            prompts += 1
            return .overwrite(applyToAll: false)
        }
        let local = try harness.makeLocalFile(named: "ask-once.bin", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(harness.backend.uploadOverwriteFlags, [true, true])
        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
    }

    func testDownloadMismatchPreservesExistingFile() async throws {
        let harness = try makeHarness()
        let destination = harness.directory.appendingPathComponent("mismatch.bin")
        try Data("original".utf8).write(to: destination)
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        harness.backend.verifyOutcome = .mismatch(local: "abc123", remote: "different")

        harness.engine.enqueueDownload(remotePath: "/remote/mismatch.bin", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.first?.state, .failed)
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
    }

    func testResumedDownloadMismatchPreservesExistingFileWithSameMetadata() async throws {
        let harness = try makeHarness()
        // The size of what arrives, so that the file has not simply grown.
        let metadata = RemoteFileMetadata(size: 4, modifiedTime: 100)
        let (failed, _) = try await failedDownloadWithPartial(harness, name: "changed.bin", remoteAtStart: metadata)
        let destination = harness.directory.appendingPathComponent("changed.bin")
        try Data("original".utf8).write(to: destination)
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        harness.backend.verifyOutcome = .mismatch(local: "abc123", remote: "different")

        harness.engine.retry(failed)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.downloadAttempts.map(\.offset), [3])
        XCTAssertEqual(harness.engine.recent.first?.state, .failed)
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
    }

    func testDownloadOfAFileThatGrewIsComparedUpToItsDownloadedLength() async throws {
        let harness = try makeHarness()
        let destination = harness.directory.appendingPathComponent("live.log")
        harness.backend.remoteMetadata["/remote/live.log"] = RemoteFileMetadata(size: 10, modifiedTime: 100)
        harness.backend.verifyOutcome = .mismatch(local: "abc123", remote: "different")
        harness.backend.verifyStartOutcome = .verified

        harness.engine.enqueueDownload(remotePath: "/remote/live.log", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.verifiedStartLengths, [4])
        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
        XCTAssertEqual(try Data(contentsOf: destination), Data("done".utf8))
    }

    func testReplacingKeepsBothFilesWhereTheCheckIsKnownNotToWork() async throws {
        let harness = try makeHarness()
        harness.backend.canVerifyFiles = false
        harness.backend.verifyError = SSHCoreError.timeout
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        let destination = harness.directory.appendingPathComponent("files-only.bin")
        try Data("original".utf8).write(to: destination)

        harness.engine.enqueueDownload(remotePath: "/remote/files-only.bin", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedUnverified)
        XCTAssertEqual(record.failureReason, TransferRecord.keptBothReason)
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(record.downloadedFileURL())), Data("done".utf8))
    }

    /// The answer of the server before the question can be wrong, for example when it is slow. The
    /// question then says that the existing file stays, so a check that works later changes nothing.
    func testReplacingKeepsTheFileThatTheQuestionPromisedToKeep() async throws {
        let harness = try makeHarness()
        harness.backend.canVerifyFiles = false
        harness.backend.verifyOutcome = .verified
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        let destination = harness.directory.appendingPathComponent("promised.bin")
        try Data("original".utf8).write(to: destination)

        harness.engine.enqueueDownload(remotePath: "/remote/promised.bin", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedVerified)
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(record.downloadedFileURL())), Data("done".utf8))
    }

    /// A folder needs no check, so the question about a file did not cover it.
    func testReplaceAllThatKeepsAFileDoesNotReplaceFilesInAFolder() async throws {
        let harness = try makeHarness()
        harness.backend.canVerifyFiles = false
        harness.backend.directories = ["/remote/folder"]
        let file = harness.directory.appendingPathComponent("file.bin")
        try Data("original".utf8).write(to: file)
        let folder = harness.directory.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: folder.appendingPathComponent("new"))
        var answers: [Bool] = []
        harness.policy.uiPresenter = { _, _, canReplace in
            answers.append(canReplace)
            return canReplace ? .cancel : .overwrite(applyToAll: true)
        }

        harness.engine.enqueueDownloads([("/remote/file.bin", file), ("/remote/folder", folder)])
        try await harness.waitForRecentCount(2)
        try await harness.waitForIdle()

        XCTAssertEqual(answers, [false, true])
        XCTAssertEqual(try Data(contentsOf: file), Data("original".utf8))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("new")), Data("original".utf8))
    }

    func testPromiseToKeepTheFileIsNoConsentAfterARetryOrARelaunch() async throws {
        let harness = try makeHarness()
        harness.backend.canVerifyFiles = false
        harness.backend.downloadError = TestTransferError.boom
        let destination = harness.directory.appendingPathComponent("promised.bin")
        try Data("original".utf8).write(to: destination)
        var answers: [Bool] = []
        harness.policy.uiPresenter = { _, _, canReplace in
            answers.append(canReplace)
            return .overwrite(applyToAll: true)
        }
        harness.backend.hold("stage:/remote/promised.bin")
        harness.engine.enqueueDownloads([
            ("/remote/promised.bin", destination),
            ("/remote/other.bin", harness.directory.appendingPathComponent("other.bin"))
        ])
        try await harness.backend.waitUntilReached("stage:/remote/promised.bin")
        let record = try XCTUnwrap(harness.engine.active.first)
        XCTAssertFalse(
            TransferMemos(defaults: harness.defaults).hasOverwriteConsent(for: record.id),
            "after a relaunch the answer would have lost its condition"
        )
        harness.backend.release("stage:/remote/promised.bin")
        try await harness.waitForRecentCount(2)
        try await harness.waitForIdle()

        // The next server can check downloads, so Replace now really replaces.
        harness.updateHost("other.example.com")
        harness.backend.canVerifyFiles = true
        harness.backend.downloadError = nil
        harness.policy.uiPresenter = { _, _, canReplace in
            answers.append(canReplace)
            return .cancel
        }
        harness.engine.retry(record)
        try await harness.waitForIdle()

        XCTAssertEqual(answers, [false, true])
        XCTAssertEqual(record.state, .cancelled)
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
    }

    func testCancelledDownloadPreservesExistingFile() async throws {
        let harness = try makeHarness()
        let destination = harness.directory.appendingPathComponent("cancel.bin")
        try Data("original".utf8).write(to: destination)
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        harness.backend.hold("verify:/remote/cancel.bin")
        harness.engine.enqueueDownload(remotePath: "/remote/cancel.bin", to: destination)
        try await harness.backend.waitUntilReached("verify:/remote/cancel.bin")
        harness.engine.cancelAll()
        harness.backend.release("verify:/remote/cancel.bin")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.first?.state, .cancelled)
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
    }

    func testVerifyTransportFailurePreservesExistingFile() async throws {
        let harness = try makeHarness()
        let destination = harness.directory.appendingPathComponent("verify-dl.bin")
        try Data("original".utf8).write(to: destination)
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        harness.backend.verifyError = TestTransferError.boom

        harness.engine.enqueueDownload(remotePath: "/remote/verify-dl.bin", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.first?.state, .failed)
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
    }

    func testVerificationTransportFailureKeepsExistingFileDuringRetry() async throws {
        let harness = try makeHarness()
        let destination = harness.directory.appendingPathComponent("timeout.bin")
        try Data("original".utf8).write(to: destination)
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        harness.backend.verifyError = SSHCoreError.timeout
        harness.engine.enqueueDownload(remotePath: "/remote/timeout.bin", to: destination)
        try await harness.waitForActiveRecord { $0.state == .retrying }
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
        harness.engine.cancelAll()
        try await harness.waitForIdle()
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
    }

    func testCheckThatCannotRunKeepsNewDownloadAsUnverified() async throws {
        let harness = try makeHarness()
        harness.backend.verifyError = SSHCoreError.timeout
        let destination = harness.directory.appendingPathComponent("slow-server.bin")

        harness.engine.enqueueDownload(remotePath: "/remote/slow-server.bin", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.first?.state, .completedUnverified)
        XCTAssertEqual(harness.backend.downloadAttempts.count, 1)
        XCTAssertEqual(try Data(contentsOf: destination), Data("done".utf8))
    }

    func testCheckThatCannotRunDoesNotDownloadAResumedFileAgain() async throws {
        let harness = try makeHarness()
        let (failed, _) = try await failedDownloadWithPartial(
            harness, name: "slow-resume.bin", remoteAtStart: RemoteFileMetadata(size: 10, modifiedTime: 100)
        )
        harness.backend.verifyError = SSHCoreError.timeout

        harness.engine.retry(failed)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.downloadAttempts.map(\.offset), [3])
        XCTAssertEqual(harness.engine.recent.first?.state, .completedUnverified)
    }

    func testFailedCheckBeforeOverwriteKeepsTheFinishedPartial() async throws {
        let harness = try makeHarness()
        let destination = harness.directory.appendingPathComponent("kept-partial.bin")
        try Data("original".utf8).write(to: destination)
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        harness.backend.verifyError = TestTransferError.boom
        let remote = RemoteFileMetadata(size: 4, modifiedTime: 100)
        harness.backend.remoteMetadata["/remote/kept-partial.bin"] = remote

        harness.engine.enqueueDownload(remotePath: "/remote/kept-partial.bin", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let failed = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(failed.state, .failed)
        let partial = URL(fileURLWithPath: try XCTUnwrap(failed.temporaryPath))
        XCTAssertEqual(try Data(contentsOf: partial), Data("done".utf8))
        // The live backend tags the partial when it opens the remote file.
        PartialDownloadFingerprint.tag(partial, size: remote.size, modifiedTime: remote.modifiedTime)

        harness.backend.verifyError = nil
        harness.engine.retry(failed)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.downloadAttempts.map(\.offset), [0, 4], "Retry only has to check the file")
        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
        XCTAssertEqual(try Data(contentsOf: destination), Data("done".utf8))
    }

    func testDownloadWithUnavailableHashPreservesExistingFile() async throws {
        let harness = try makeHarness()
        let destination = harness.directory.appendingPathComponent("unverified.bin")
        try Data("original".utf8).write(to: destination)
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        harness.backend.verifyOutcome = .toolUnavailable

        harness.engine.enqueueDownload(remotePath: "/remote/unverified.bin", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedUnverified)
        XCTAssertEqual(record.failureReason, TransferRecord.keptBothReason)
        XCTAssertFalse(record.canRetry)
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
        let saved = try XCTUnwrap(record.downloadedFileURL())
        XCTAssertEqual(saved.lastPathComponent, "unverified (1).bin")
        XCTAssertEqual(try Data(contentsOf: saved), Data("done".utf8))
    }

    func testOverwriteQuestionKnowsWhetherTheServerCanCheckTheDownload() async throws {
        for canVerify in [true, false] {
            let harness = try makeHarness()
            harness.backend.canVerifyFiles = canVerify
            let destination = harness.directory.appendingPathComponent("asked.bin")
            try Data("original".utf8).write(to: destination)
            var answers: [Bool] = []
            harness.policy.uiPresenter = { _, _, canReplace in
                answers.append(canReplace)
                return .cancel
            }

            harness.engine.enqueueDownload(remotePath: "/remote/asked.bin", to: destination)
            try await harness.waitForRecentCount(1)
            try await harness.waitForIdle()

            XCTAssertEqual(answers, [canVerify])
        }
    }

    func testResumedDownloadIsNotRepeatedWhenTheServerCannotCheckIt() async throws {
        let harness = try makeHarness()
        let remote = RemoteFileMetadata(size: 10, modifiedTime: 100)
        let (failed, _) = try await failedDownloadWithPartial(harness, name: "resume-unverified.bin", remoteAtStart: remote)
        harness.backend.verifyOutcome = .toolUnavailable

        harness.engine.retry(failed)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backend.downloadAttempts.map(\.offset), [3])
        XCTAssertEqual(harness.engine.recent.first?.state, .completedUnverified)
        XCTAssertEqual(try Data(contentsOf: harness.directory.appendingPathComponent("resume-unverified.bin")), Data("done".utf8))
    }

    func testDownloadLateCollisionPreservesNewDestination() async throws {
        let harness = try makeHarness()
        let destination = harness.directory.appendingPathComponent("late.bin")
        harness.backend.hold("verify:/remote/late.bin")
        harness.engine.enqueueDownload(remotePath: "/remote/late.bin", to: destination)
        try await harness.backend.waitUntilReached("verify:/remote/late.bin")
        try Data("arrived late".utf8).write(to: destination)
        harness.backend.release("verify:/remote/late.bin")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedVerified)
        XCTAssertEqual(try Data(contentsOf: destination), Data("arrived late".utf8))
        let saved = try XCTUnwrap(record.downloadedFileURL())
        XCTAssertEqual(saved.lastPathComponent, "late (1).bin")
        XCTAssertEqual(try Data(contentsOf: saved), Data("done".utf8))
    }

    func testRenamedDownloadLateCollisionPreservesBothFiles() async throws {
        let harness = try makeHarness()
        let destination = harness.directory.appendingPathComponent("report.txt")
        let renamed = harness.directory.appendingPathComponent("report (1).txt")
        try Data("original".utf8).write(to: destination)
        harness.policy.uiPresenter = { _, _, _ in .rename(applyToAll: false) }
        harness.backend.hold("verify:/remote/report.txt")
        harness.engine.enqueueDownload(remotePath: "/remote/report.txt", to: destination)
        try await harness.backend.waitUntilReached("verify:/remote/report.txt")
        try Data("arrived late".utf8).write(to: renamed)
        harness.backend.release("verify:/remote/report.txt")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedVerified)
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
        XCTAssertEqual(try Data(contentsOf: renamed), Data("arrived late".utf8))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(record.downloadedFileURL())), Data("done".utf8))
    }

    func testCancelOverwritePromptPreservesExistingFile() async throws {
        let harness = try makeHarness()
        let destination = harness.directory.appendingPathComponent("cancel-prompt.bin")
        try Data("original".utf8).write(to: destination)
        harness.policy.uiPresenter = { _, _, _ in .cancel }
        harness.engine.enqueueDownload(remotePath: "/remote/cancel-prompt.bin", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.first?.state, .cancelled)
        XCTAssertTrue(harness.backend.downloadAttempts.isEmpty)
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
    }

    func testRowCancelledDuringTheExistenceCheckIsNotAskedAbout() async throws {
        let harness = try makeHarness()
        harness.backend.exists = true
        var asked: [String] = []
        harness.policy.uiPresenter = { path, _, _ in
            asked.append(path)
            return .overwrite(applyToAll: true)
        }
        harness.backend.hold("exists:/remote/cancelled.txt")
        let files = try ["cancelled.txt", "next.txt"].map { try harness.makeLocalFile(named: $0, contents: $0) }
        harness.engine.enqueueUpload(localFiles: files, to: "/remote")
        try await harness.backend.waitUntilReached("exists:/remote/cancelled.txt")

        harness.engine.cancel(recordID: try XCTUnwrap(harness.engine.active.first).id)
        harness.backend.release("exists:/remote/cancelled.txt")
        try await harness.waitForRecentCount(2)
        try await harness.waitForIdle()

        XCTAssertEqual(asked, ["/remote/next.txt"])
        let states = Dictionary(uniqueKeysWithValues: harness.engine.recent.map { ($0.remotePath, $0.state) })
        XCTAssertEqual(states, ["/remote/cancelled.txt": .cancelled, "/remote/next.txt": .completedVerified])
        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/next.txt"])
    }

    func testVerifiedDownloadReplacesExistingFile() async throws {
        let harness = try makeHarness()
        let destination = harness.directory.appendingPathComponent("replace.bin")
        try Data("original".utf8).write(to: destination)
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        harness.engine.enqueueDownload(remotePath: "/remote/replace.bin", to: destination)
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
        XCTAssertEqual(try Data(contentsOf: destination), Data("done".utf8))
    }

    // MARK: - Where downloads go

    func testDownloadForTheEarlierFolderCreatesAndUsesTheNewOne() async throws {
        let harness = try makeHarness(downloadsFolder: "Documents/Downloads")
        let folder = harness.directory.appendingPathComponent("Documents/Downloads", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))

        harness.backend.hold("verify:/remote/report.txt")
        harness.engine.enqueueDownload(
            remotePath: "/remote/report.txt", to: harness.directory.appendingPathComponent("report.txt")
        )
        try await harness.backend.waitUntilReached("verify:/remote/report.txt")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path), [],
            "an unfinished file must not show up in the Files app"
        )
        harness.backend.release("verify:/remote/report.txt")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedVerified, record.failureReason ?? "")
        XCTAssertEqual(record.localPath, folder.appendingPathComponent("report.txt").path)
        XCTAssertNotNil(record.downloadedFileURL())
        try FileManager.default.removeItem(atPath: record.localPath)
        XCTAssertNil(record.downloadedFileURL())
    }

    func testRecordsFollowTheAppToAnotherContainer() throws {
        let harness = try makeHarness(autoStart: false)
        let oldContainer = "/var/mobile/Containers/Data/Application/\(UUID().uuidString)"
        let download = TransferRecord(
            serverID: "moved", kind: .download,
            localPath: "\(oldContainer)/Downloads/report.txt", remotePath: "/remote/report.txt", bytesTotal: 10
        )
        download.state = .resumable
        download.isResumable = true
        download.temporaryPath = "\(oldContainer)/Downloads/.termex-tmp-report.txt"
        harness.container.mainContext.insert(download)

        let engine = TransferEngine(
            serverID: "moved",
            host: SSHHost(hostname: "example.com", username: "user"),
            auth: .none,
            modelContext: harness.container.mainContext,
            backendFactory: { _ in MockTransferBackend() },
            livenessGuard: LivenessGuard(),
            autoStart: false,
            uploadStagingRoot: harness.uploadStagingRoot,
            defaults: harness.defaults
        )
        harness.adopt(engine)

        XCTAssertEqual(engine.active.map(\.id), [download.id])
        XCTAssertEqual(download.localPath, "\(NSHomeDirectory())/Downloads/report.txt")
        XCTAssertEqual(download.temporaryPath, "\(NSHomeDirectory())/Downloads/.termex-tmp-report.txt")
    }

    // MARK: - Preparing uploads

    func testUploadWhoseFileCannotBeReadFailsAndOffersNoRetry() async throws {
        let harness = try makeHarness()
        let missing = harness.directory.appendingPathComponent("missing.txt")

        harness.engine.enqueueUpload(localFiles: [missing], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .failed)
        XCTAssertFalse(record.canRetry)
        XCTAssertTrue(harness.backend.uploadedPaths.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: (record.localPath as NSString).deletingLastPathComponent))
    }

    func testUploadCancelledWhileItsFileIsCopiedLeavesNoCopy() async throws {
        let harness = try makeHarness()
        let local = try harness.makeLocalFile(named: "early-cancel.txt", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        let record = try XCTUnwrap(harness.engine.active.first)
        harness.engine.cancel(recordID: record.id)
        XCTAssertTrue(harness.engine.isWorkerRunning, "the copy has not ended yet")
        try await harness.waitUntil { !harness.engine.isWorkerRunning }

        XCTAssertEqual(record.state, .cancelled)
        XCTAssertTrue(harness.backend.uploadedPaths.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: (record.localPath as NSString).deletingLastPathComponent))
    }

    func testCopyThatWasCutOffIsNeverTakenForTheChosenFile() async throws {
        let harness = try makeHarness(autoStart: false)
        for (index, name) in [".partial", ".PARTIAL", ".partial-1", "..partial", ".env", "report.txt"].enumerated() {
            for isFolder in [false, true] {
                let label = "\(name), \(isFolder ? "folder" : "file")"
                let source = harness.directory.appendingPathComponent("picked-\(index)-\(isFolder)/\(name)")
                let file = isFolder ? source.appendingPathComponent(".partial") : source
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                try Data("abcdef".utf8).write(to: file)

                let serverID = UUID().uuidString
                let serverFolder = URL.applicationSupportDirectory.appending(path: "UploadStaging/\(serverID)")
                defer { try? FileManager.default.removeItem(at: serverFolder) }
                let staging = serverFolder.appending(path: UUID().uuidString)
                let staged = staging.appendingPathComponent(name)
                let record = TransferRecord(
                    serverID: serverID, kind: .upload, localPath: staged.path, remotePath: "/remote/\(name)", bytesTotal: 6
                )
                harness.container.mainContext.insert(record)

                do {
                    try await UploadStaging.copy(source, to: staged) { @MainActor in
                        let names = try FileManager.default.contentsOfDirectory(atPath: staging.path)
                        XCTAssertEqual(names.count, 1, label)
                        // The volume may not tell upper case from lower case.
                        XCTAssertFalse(names.contains { $0.caseInsensitiveCompare(name) == .orderedSame }, label)

                        // As if the app had closed here and started again.
                        let engine = TransferEngine(
                            serverID: serverID,
                            host: SSHHost(hostname: "example.com", username: "user"),
                            auth: .none,
                            modelContext: harness.container.mainContext,
                            backendFactory: { _ in MockTransferBackend() },
                            livenessGuard: LivenessGuard(),
                            autoStart: false,
                            defaults: harness.defaults
                        )
                        defer { engine.testTearDown() }
                        XCTAssertTrue(engine.active.isEmpty, label)
                        XCTAssertEqual(engine.recent.map(\.state), [.failed], label)
                        XCTAssertFalse(record.canRetry, label)
                        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path), label)
                        throw CancellationError()
                    }
                    XCTFail("The copy was cut off: \(label)")
                } catch is CancellationError {}
                XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path), label)

                try await UploadStaging.copy(source, to: staged)
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [name], label)
                let copied = isFolder ? staged.appendingPathComponent(".partial") : staged
                XCTAssertEqual(try Data(contentsOf: copied), Data("abcdef".utf8), label)
            }
        }
    }

    func testFileCalledPartialThatAnEarlierVersionCutOffIsNotUploaded() throws {
        let harness = try makeHarness(autoStart: false)
        let serverID = UUID().uuidString
        let serverFolder = URL.applicationSupportDirectory.appending(path: "UploadStaging/\(serverID)")
        defer { try? FileManager.default.removeItem(at: serverFolder) }
        func restored(_ name: String, contents: String) throws -> TransferRecord {
            let staged = serverFolder.appending(path: UUID().uuidString).appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: staged.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data(contents.utf8).write(to: staged)
            let record = TransferRecord(
                serverID: serverID, kind: .upload, localPath: staged.path, remotePath: "/remote/\(name)", bytesTotal: 6
            )
            harness.container.mainContext.insert(record)
            return record
        }
        let cutOff = try restored(".partial", contents: "abc")
        let complete = try restored(".partial", contents: "abcdef")
        let other = try restored("report.txt", contents: "abc")

        let engine = TransferEngine(
            serverID: serverID,
            host: SSHHost(hostname: "example.com", username: "user"),
            auth: .none,
            modelContext: harness.container.mainContext,
            backendFactory: { _ in MockTransferBackend() },
            livenessGuard: LivenessGuard(),
            autoStart: false,
            defaults: harness.defaults
        )
        defer { engine.testTearDown() }

        XCTAssertEqual(engine.recent.map(\.id), [cutOff.id])
        XCTAssertEqual(cutOff.state, .failed)
        XCTAssertFalse(cutOff.canRetry)
        XCTAssertFalse(FileManager.default.fileExists(atPath: (cutOff.localPath as NSString).deletingLastPathComponent))
        XCTAssertEqual(Set(engine.active.map(\.id)), [complete.id, other.id])
        XCTAssertTrue(complete.canRetry)
    }

    func testUploadOfAFileCalledPartialCanBeRetriedAndCancelled() async throws {
        let harness = try makeHarness()
        harness.backend.uploadError = TestTransferError.boom
        let local = try harness.makeLocalFile(named: ".partial", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()
        let retried = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(retried.state, .failed)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: retried.localPath)), Data("abcdef".utf8))

        // The staged copy is all that a retry needs.
        try FileManager.default.removeItem(at: local)
        harness.backend.uploadError = nil
        harness.engine.retry(retried)
        try await harness.waitForIdle()
        XCTAssertEqual(retried.state, .completedVerified)
        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/.partial"])
        XCTAssertEqual(harness.backend.uploadedFileNames, [".partial"])

        try Data("abcdef".utf8).write(to: local)
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        let cancelled = try XCTUnwrap(harness.engine.active.first)
        harness.engine.cancel(recordID: cancelled.id)
        try await harness.waitUntil { !harness.engine.isWorkerRunning }
        XCTAssertEqual(cancelled.state, .cancelled)
        for record in [retried, cancelled] {
            let staging = URL(fileURLWithPath: record.localPath).deletingLastPathComponent()
            XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        }
        XCTAssertEqual(try Data(contentsOf: local), Data("abcdef".utf8), "the chosen file is not touched")
    }

    func testRestoredUploadWithoutACompleteCopyFails() throws {
        let harness = try makeHarness(autoStart: false)
        let staging = harness.uploadStagingRoot.appending(path: "\(UUID().uuidString)/file.txt")
        let record = TransferRecord(
            serverID: "cut-off", kind: .upload, localPath: staging.path, remotePath: "/remote/file.txt", bytesTotal: 6
        )
        harness.container.mainContext.insert(record)

        let engine = TransferEngine(
            serverID: "cut-off",
            host: SSHHost(hostname: "example.com", username: "user"),
            auth: .none,
            modelContext: harness.container.mainContext,
            backendFactory: { _ in MockTransferBackend() },
            livenessGuard: LivenessGuard(),
            autoStart: false,
            uploadStagingRoot: harness.uploadStagingRoot,
            defaults: harness.defaults
        )
        harness.adopt(engine)

        XCTAssertTrue(engine.active.isEmpty)
        XCTAssertEqual(engine.recent.map(\.state), [.failed])
        XCTAssertFalse(record.canRetry)
    }

    // MARK: - Changed servers

    func testChangedServerStopsPausedTransfersAndServesNewOnes() async throws {
        let harness = try makeHarness(backgroundRetryDelay: -1)
        harness.backend.stallUploadCount = 1
        let first = try harness.makeLocalFile(named: "old-server.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [first], to: "/remote")
        try await harness.waitForActiveRecord { $0.state == .running && $0.bytesTransferred > 0 }
        harness.engine.pauseForBackgroundExpiration()
        try await harness.waitForWorkerToStop()
        let paused = try XCTUnwrap(harness.engine.active.first)
        XCTAssertEqual(paused.state, .resumable)

        harness.updateHost("192.0.2.7")
        XCTAssertEqual(paused.state, .failed, "it must not go to the new server without a question")
        XCTAssertTrue(paused.canRetry)
        let second = try harness.makeLocalFile(named: "new-server.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [second], to: "/remote")
        try await harness.waitForRecentCount(2)
        try await harness.waitForIdle()

        XCTAssertEqual(harness.backendHosts.names, ["example.com", "192.0.2.7"])
        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/old-server.txt", "/remote/new-server.txt"])
    }

    func testChangedServerWaitsForTheRunningTransfer() async throws {
        let harness = try makeHarness()
        harness.backend.hold("upload:/remote/running.txt")
        let running = try harness.makeLocalFile(named: "running.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [running], to: "/remote")
        try await harness.backend.waitUntilReached("upload:/remote/running.txt")

        harness.updateHost("192.0.2.7")
        XCTAssertEqual(harness.engine.host.hostname, "example.com")
        XCTAssertEqual(harness.engine.active.map(\.state), [.running])
        harness.backend.release("upload:/remote/running.txt")
        try await harness.waitForRecentCount(1)

        XCTAssertEqual(harness.engine.recent.first?.state, .completedVerified)
        try await harness.waitUntil { harness.engine.host.hostname == "192.0.2.7" }
    }

    func testTransferChosenOnTheNewServerSurvivesTheSwitch() async throws {
        let harness = try makeHarness()
        harness.backend.hold("upload:/remote/running.txt")
        let running = try harness.makeLocalFile(named: "running.txt", contents: "abcdef")
        let waiting = try harness.makeLocalFile(named: "waiting.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [running, waiting], to: "/remote")
        try await harness.backend.waitUntilReached("upload:/remote/running.txt")

        harness.updateHost("192.0.2.7")
        let destination = harness.directory.appendingPathComponent("chosen.bin")
        harness.engine.enqueueDownload(remotePath: "/remote/chosen.bin", to: destination)
        harness.backend.release("upload:/remote/running.txt")
        try await harness.waitForRecentCount(3)

        func state(_ path: String) -> TransferRecord.State? {
            harness.engine.recent.first { $0.remotePath == path }?.state
        }
        XCTAssertEqual(state("/remote/running.txt"), .completedVerified)
        XCTAssertEqual(state("/remote/waiting.txt"), .failed, "it was meant for the old server")
        XCTAssertEqual(state("/remote/chosen.bin"), .completedVerified)
    }

    func testTransferChosenForAnotherServerNeverRunsOnTheFirstOne() async throws {
        let harness = try makeHarness()
        harness.backend.hold("upload:/remote/running.txt")
        let running = try harness.makeLocalFile(named: "running.txt", contents: "abcdef")
        let waiting = try harness.makeLocalFile(named: "waiting.txt", contents: "abcdef")
        let chosen = try harness.makeLocalFile(named: "chosen.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [running, waiting], to: "/remote")
        try await harness.backend.waitUntilReached("upload:/remote/running.txt")

        harness.updateHost("192.0.2.7")
        harness.engine.enqueueUpload(localFiles: [chosen], to: "/remote")
        harness.updateHost("example.com")
        harness.backend.release("upload:/remote/running.txt")
        try await harness.waitForRecentCount(3)
        try await harness.waitForIdle()

        func record(_ path: String) throws -> TransferRecord {
            try XCTUnwrap(harness.engine.recent.first { $0.remotePath == path })
        }
        XCTAssertEqual(try record("/remote/running.txt").state, .completedVerified)
        XCTAssertEqual(try record("/remote/waiting.txt").state, .completedVerified, "its server is back")
        XCTAssertEqual(try record("/remote/chosen.txt").state, .failed, "it was meant for the other server")
        XCTAssertTrue(try record("/remote/chosen.txt").canRetry)
        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/running.txt", "/remote/waiting.txt"])
        XCTAssertEqual(Set(harness.backendHosts.names), ["example.com"])
    }

    func testTransferChosenForAnotherServerStopsAfterARelaunch() async throws {
        let harness = try makeHarness()
        harness.container.mainContext.autosaveEnabled = false
        harness.backend.hold("upload:/remote/running.txt")
        defer { harness.backend.release("upload:/remote/running.txt") }
        let running = try harness.makeLocalFile(named: "running.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [running], to: "/remote")
        try await harness.backend.waitUntilReached("upload:/remote/running.txt")
        harness.updateHost("192.0.2.7")
        harness.engine.enqueueDownload(
            remotePath: "/remote/chosen.bin", to: harness.directory.appendingPathComponent("chosen.bin")
        )
        harness.updateHost("example.com")

        // The app closes here, and the next launch still finds the first server.
        for hostname in ["example.com", "192.0.2.7"] {
            let engine = makeEngine(
                harness, serverID: "server-1", hostname: hostname, context: ModelContext(harness.container),
                saveSwitch: failingSaves(), downloadRoots: [harness.directory]
            )
            defer { engine.testTearDown() }
            let chosen = try XCTUnwrap((engine.active + engine.recent).first { $0.remotePath == "/remote/chosen.bin" })
            XCTAssertEqual(chosen.state, hostname == "example.com" ? .failed : .queued)
        }
    }

    /// Lets one store be loaded twice, because nothing is written to it.
    private func failingSaves() -> SaveSwitch {
        let saveSwitch = SaveSwitch()
        saveSwitch.fails = true
        return saveSwitch
    }

    func testNewLoginForTheSameServerLeavesPausedTransfersAlone() throws {
        let harness = try makeHarness(autoStart: false)
        let local = try harness.makeLocalFile(named: "same-server.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")

        harness.updateHost("example.com", auth: .password("synthetic"))

        XCTAssertEqual(harness.engine.active.map(\.state), [.queued])
        guard case .password = harness.engine.auth else {
            return XCTFail("a waiting transfer kept the old login in place")
        }
    }

    // MARK: - Paused folders

    func testPausedFolderDownloadKeepsWhatArrivedAndGoesOn() async throws {
        let harness = try makeHarness(backgroundRetryDelay: -1)
        harness.backend.directories.insert("/remote/dir")
        harness.backend.hold("folder-file:/remote/dir")
        let destination = harness.directory.appendingPathComponent("dir")
        harness.engine.enqueueDownload(remotePath: "/remote/dir", to: destination)
        try await harness.backend.waitUntilReached("folder-file:/remote/dir")
        try await harness.waitForActiveRecord { $0.isResumable }

        harness.engine.pauseForBackgroundExpiration()
        harness.backend.release("folder-file:/remote/dir")
        try await harness.waitForWorkerToStop()

        let record = try XCTUnwrap(harness.engine.active.first)
        XCTAssertEqual(record.state, .queued, "a folder has no offset that Resume could continue from")
        let staging = URL(fileURLWithPath: try XCTUnwrap(record.temporaryPath), isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.appendingPathComponent("new").path))
        let cutOff = staging.appendingPathComponent(".termex-tmp-\(UUID().uuidString)-half")
        try Data("half".utf8).write(to: cutOff)
        harness.engine.removeAbandonedPartialDownloads()

        harness.engine.retryResumableTransfersIfNetworkAvailable()
        try await harness.waitForRecentCount(1)
        try await harness.waitForIdle()

        XCTAssertEqual(record.state, .completedUnverified)
        XCTAssertEqual(harness.backend.createdFolderFileCount, 1, "the file that had arrived was not used again")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["new"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
    }

    func testPausedFolderSurvivesAFailedLookupOfWhatItIs() async throws {
        for (error, retriesByItself) in [(TestTransferError.boom as Error, false), (SFTPError.connectionLost, true)] {
            let harness = try makeHarness(backgroundRetryDelay: -1)
            harness.backend.directories.insert("/remote/dir")
            harness.backend.hold("folder-file:/remote/dir")
            let destination = harness.directory.appendingPathComponent("dir")
            harness.engine.enqueueDownload(remotePath: "/remote/dir", to: destination)
            try await harness.backend.waitUntilReached("folder-file:/remote/dir")
            try await harness.waitForActiveRecord { $0.isResumable }
            harness.engine.pauseForBackgroundExpiration()
            harness.backend.release("folder-file:/remote/dir")
            try await harness.waitForWorkerToStop()
            let record = try XCTUnwrap(harness.engine.active.first)
            let arrived = URL(fileURLWithPath: try XCTUnwrap(record.temporaryPath), isDirectory: true)
                .appendingPathComponent("new")
            // As after a run that was cut off before its first file.
            record.bytesTransferred = 0
            record.resumeOffset = 0

            harness.backend.transientDirectoryErrors = [error]
            harness.engine.retryResumableTransfersIfNetworkAvailable()
            try await harness.waitUntil {
                harness.backend.transientDirectoryErrors.isEmpty && record.state == (retriesByItself ? .retrying : .failed)
            }

            XCTAssertTrue(record.isResumable)
            XCTAssertEqual(FileManager.default.contents(atPath: arrived.path), Data("done".utf8))
            XCTAssertEqual(harness.backend.downloadAttempts.count, 1, "nothing may be downloaded as a file")
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))

            if !retriesByItself { harness.engine.retry(record) }
            try await harness.waitUntil { record.state == .completedUnverified }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["new"])
        }
    }

    func testCancelledFolderDownloadRemovesWhatArrived() async throws {
        let harness = try makeHarness()
        harness.backend.directories.insert("/remote/dir")
        harness.backend.hold("folder-file:/remote/dir")
        harness.engine.enqueueDownload(
            remotePath: "/remote/dir", to: harness.directory.appendingPathComponent("dir")
        )
        try await harness.backend.waitUntilReached("folder-file:/remote/dir")
        let record = try XCTUnwrap(harness.engine.active.first)

        harness.engine.cancel(recordID: record.id)
        harness.backend.release("folder-file:/remote/dir")
        try await harness.waitForWorkerToStop()

        try await harness.waitUntil {
            (try? FileManager.default.contentsOfDirectory(atPath: harness.stagingRoot.path)) == []
        }
    }

    func testPausedRecordOfAnEarlierVersionCanBeResumed() async throws {
        let harness = try makeHarness()
        let staged = try harness.makeLocalFile(named: "paused.txt", contents: "abcdef")
        let record = TransferRecord(
            serverID: "earlier", kind: .upload,
            localPath: staged.path, remotePath: "/remote/paused.txt", bytesTotal: 6
        )
        record.state = .paused
        harness.container.mainContext.insert(record)
        let engine = makeEngine(harness, serverID: "earlier")

        XCTAssertEqual(record.state, .resumable)
        engine.retry(record)
        try await harness.waitUntil { record.state == .completedVerified }
    }

    // MARK: - Demo mode

    func testEndOfDemoModeRemovesItsTransfers() async throws {
        let harness = try makeHarness()
        harness.backend.uploadError = TestTransferError.boom
        let demo = makeEngine(harness, serverID: "user-server", isDemo: true)
        demo.enqueueUpload(localFiles: [try harness.makeLocalFile(named: "demo.txt", contents: "a")], to: "/home/demo")
        try await harness.waitUntil { demo.recent.first?.state == .failed }
        XCTAssertTrue(TransferMemos(defaults: harness.defaults).remoteLeftovers(on: "user@example.com:22").isEmpty)

        await demo.endDemo()

        XCTAssertTrue(demo.recent.isEmpty)
        XCTAssertEqual(try harness.container.mainContext.fetchCount(FetchDescriptor<TransferRecord>()), 0)
        XCTAssertTrue(TransferMemos(defaults: harness.defaults).demoTransfers.isEmpty)
    }

    func testDemoTransfersKeepTheirMarkUntilTheirDeletionIsSaved() async throws {
        let harness = try makeHarness()
        harness.backend.uploadError = TestTransferError.boom
        harness.container.mainContext.autosaveEnabled = false
        let saveSwitch = SaveSwitch()
        let demo = makeEngine(harness, serverID: "user-server", isDemo: true, saveSwitch: saveSwitch)
        demo.enqueueUpload(localFiles: [try harness.makeLocalFile(named: "demo.txt", contents: "a")], to: "/home/demo")
        try await harness.waitUntil { demo.recent.first?.state == .failed && !demo.isWorkerRunning }
        let id = try XCTUnwrap(demo.recent.first?.id)
        let memos = TransferMemos(defaults: harness.defaults)

        saveSwitch.fails = true
        await demo.endDemo()
        XCTAssertEqual(memos.demoTransfers, [id])
        // The next engine tidies the notes while the deletion is still waiting.
        harness.engine.removeAbandonedPartialDownloads()
        XCTAssertEqual(memos.demoTransfers, [id])

        // After a relaunch the record is back.
        let context = ModelContext(harness.container)
        let survivors = try context.fetch(FetchDescriptor<TransferRecord>())
        XCTAssertEqual(survivors.map(\.id), [id])
        XCTAssertTrue(TransferEngineRegistry().transfersWithoutEngine(in: survivors, defaults: harness.defaults).isEmpty)
        let real = makeEngine(harness, serverID: "user-server", context: context)
        defer { real.testTearDown() }
        XCTAssertTrue((real.active + real.recent).isEmpty)
        XCTAssertEqual(try ModelContext(harness.container).fetchCount(FetchDescriptor<TransferRecord>()), 0)
        XCTAssertTrue(memos.demoTransfers.isEmpty)
    }

    func testDemoAndRealTransfersOfOneServerNeverMix() async throws {
        let harness = try makeHarness()
        let context = harness.container.mainContext
        let real = TransferRecord(serverID: "both", kind: .upload, localPath: "/tmp/r", remotePath: "/r", bytesTotal: 1)
        let demo = TransferRecord(serverID: "both", kind: .upload, localPath: "/tmp/d", remotePath: "/d", bytesTotal: 1)
        for record in [real, demo] {
            record.state = .failed
            context.insert(record)
        }
        try context.save()
        TransferMemos(defaults: harness.defaults).rememberDemoTransfer(demo.id)
        let realID = real.id
        let demoID = demo.id

        let demoEngine = makeEngine(harness, serverID: "both", isDemo: true)
        XCTAssertEqual(demoEngine.recent.map(\.id), [demoID])

        // The app closed in demo mode, and the server is opened for real.
        let realEngine = makeEngine(harness, serverID: "both")
        XCTAssertEqual(realEngine.recent.map(\.id), [realID])
        XCTAssertEqual(try context.fetch(FetchDescriptor<TransferRecord>()).map(\.id), [realID])
    }

    func testStandingDownKeepsTransfersForLater() async throws {
        let harness = try makeHarness()
        harness.backend.stallUploadCount = 1
        let local = try harness.makeLocalFile(named: "later.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForActiveRecord { $0.state == .running && $0.bytesTransferred > 0 }
        let record = try XCTUnwrap(harness.engine.active.first)

        await harness.engine.standDown()

        XCTAssertEqual(record.state, .resumable)
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.localPath))
        XCTAssertTrue(harness.engine.active.isEmpty)
        XCTAssertFalse(harness.engine.isWorkerRunning)
    }

    // MARK: - Transfers without an engine

    func testTransfersOfUnopenedServersAreFoundInTheStore() throws {
        let harness = try makeHarness(autoStart: false)
        func record(_ state: TransferRecord.State) -> TransferRecord {
            let record = TransferRecord(serverID: "unopened", kind: .upload, localPath: "/a", remotePath: "/a", bytesTotal: 1)
            record.state = state
            return record
        }
        let demo = record(.failed)
        TransferMemos(defaults: harness.defaults).rememberDemoTransfer(demo.id)
        let saved = [record(.queued), record(.failed), record(.completedVerified), record(.cancelled), demo]

        let listed = TransferEngineRegistry().transfersWithoutEngine(in: saved, defaults: harness.defaults)

        XCTAssertEqual(listed.map(\.id), saved.prefix(2).map(\.id))
    }

    private func makeEngine(
        _ harness: EngineHarness,
        serverID: String,
        hostname: String = "example.com",
        isDemo: Bool = false,
        context: ModelContext? = nil,
        saveSwitch: SaveSwitch = SaveSwitch(),
        downloadRoots: [URL] = TransferEngine.defaultDownloadRoots
    ) -> TransferEngine {
        let backend = harness.backend
        let engine = TransferEngine(
            serverID: serverID,
            host: SSHHost(hostname: hostname, username: "user"),
            auth: .none,
            modelContext: context ?? harness.container.mainContext,
            backendFactory: { _ in backend },
            livenessGuard: LivenessGuard(),
            downloadRoots: downloadRoots,
            downloadStagingRoot: harness.stagingRoot,
            uploadStagingRoot: harness.uploadStagingRoot,
            isDemo: isDemo,
            defaults: harness.defaults,
            saveContext: { context in
                try saveSwitch.check()
                try context.save()
            }
        )
        harness.adopt(engine)
        return engine
    }

    // MARK: - Unfinished uploads on the server

    func testFailedUploadIsRemovedFromTheServerBeforeTheConnectionCloses() async throws {
        let harness = try makeHarness()
        harness.backend.uploadError = TestTransferError.boom
        let local = try harness.makeLocalFile(named: "leftover.txt", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForWorkerToStop()

        let path = try XCTUnwrap(harness.engine.recent.first?.temporaryPath)
        XCTAssertEqual(harness.backend.events, ["remove \(path)", "close"])
    }

    func testUnfinishedUploadIsRemovedTheNextTimeTheServerIsUsed() async throws {
        let harness = try makeHarness()
        harness.backend.uploadError = TestTransferError.boom
        harness.backend.isReachableForCleanUp = false
        let local = try harness.makeLocalFile(named: "leftover.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForWorkerToStop()
        let path = try XCTUnwrap(harness.engine.recent.first?.temporaryPath)
        XCTAssertEqual(harness.backend.events, ["close"])

        // The next launch, with the server connected again.
        let backend = MockTransferBackend()
        let engine = TransferEngine(
            serverID: "server-2",
            host: SSHHost(hostname: "example.com", username: "user"),
            auth: .password("synthetic"),
            modelContext: harness.container.mainContext,
            backendFactory: { _ in backend },
            livenessGuard: LivenessGuard(),
            uploadStagingRoot: harness.uploadStagingRoot,
            defaults: harness.defaults
        )
        harness.adopt(engine)
        try await harness.waitUntil { backend.closeCount == 1 }

        XCTAssertEqual(backend.events, ["remove \(path)", "close"])
        XCTAssertEqual(TransferMemos(defaults: harness.defaults).remoteLeftovers(on: "user@example.com:22"), [])
    }

    // MARK: - The answer to the overwrite question

    func testOverwriteAnswerIsKeptOnlyUntilTheTransferEnds() async throws {
        let harness = try makeHarness()
        harness.backend.exists = true
        harness.policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        harness.backend.hold("upload:/remote/answer.txt")
        let local = try harness.makeLocalFile(named: "answer.txt", contents: "abcdef")
        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.backend.waitUntilReached("upload:/remote/answer.txt")
        let recordID = try XCTUnwrap(harness.engine.active.first).id
        let memos = TransferMemos(defaults: harness.defaults)
        XCTAssertTrue(memos.hasOverwriteConsent(for: recordID))

        harness.backend.release("upload:/remote/answer.txt")
        try await harness.waitForRecentCount(1)
        XCTAssertFalse(memos.hasOverwriteConsent(for: recordID))
    }

    func testOverwriteAnswerSurvivesARelaunchButNotAFailure() async throws {
        for (reason, expectedPrompts) in [("appTerminated", 0), ("integrityMismatch", 1)] {
            let harness = try makeHarness()
            let staged = try harness.makeLocalFile(named: "relaunch.txt", contents: "abcdef")
            let record = TransferRecord(
                serverID: "relaunched", kind: .upload,
                localPath: staged.path, remotePath: "/remote/relaunch.txt", bytesTotal: 6
            )
            record.state = .failed
            record.failureReason = reason
            harness.container.mainContext.insert(record)
            TransferMemos(defaults: harness.defaults).rememberOverwriteConsent(for: record.id)
            harness.backend.exists = true
            var prompts = 0
            harness.policy.uiPresenter = { _, _, _ in
                prompts += 1
                return .overwrite(applyToAll: false)
            }
            let backend = harness.backend
            let engine = TransferEngine(
                serverID: "relaunched",
                host: SSHHost(hostname: "example.com", username: "user"),
                auth: .none,
                modelContext: harness.container.mainContext,
                backendFactory: { _ in backend },
                overwritePolicy: harness.policy,
                livenessGuard: LivenessGuard(),
                uploadStagingRoot: harness.uploadStagingRoot,
                defaults: harness.defaults
            )
            harness.adopt(engine)

            engine.retry(record)
            try await harness.waitUntil { record.state == .completedVerified }

            XCTAssertEqual(prompts, expectedPrompts, reason)
            XCTAssertEqual(backend.uploadOverwriteFlags, [true], reason)
        }
    }
}

private enum TestTransferError: Error, CustomStringConvertible {
    case boom

    var description: String { "boom" }
}

private final class SaveSwitch: @unchecked Sendable {
    struct Failure: Error {}
    private let lock = NSLock()
    private var failing = false
    private var count = 0
    var fails: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }
    var attempts: Int { lock.withLock { count } }
    func check() throws {
        try lock.withLock {
            count += 1
            if failing { throw Failure() }
        }
    }
}

@MainActor
private final class EngineHarness {
    let saveSwitch = SaveSwitch()
    let container: ModelContainer
    let backend = MockTransferBackend()
    let policy = OverwritePolicy()
    let guarder = LivenessGuard()
    let engine: TransferEngine
    private var otherEngines: [TransferEngine] = []
    let directory: URL
    let stagingRoot: URL
    let uploadStagingRoot: URL
    let defaultsSuite = "termex-transfer-tests-\(UUID().uuidString)"
    let defaults: UserDefaults
    let backendHosts = HostLog()
    let backends = BackendSupply()
    private let backgroundRetryNotifications = Counter()
    var backgroundRetryNotificationCount: Int { backgroundRetryNotifications.value }

    init(
        auth: SSHAuthentication = .none,
        autoStart: Bool = true,
        downloadsFolder: String? = nil,
        backgroundRetryDelay: TimeInterval = 15,
        isNetworkAvailable: @escaping @MainActor () -> Bool = { true },
        notificationsEnabled: @escaping @MainActor () -> Bool = { false }
    ) throws {
        container = try ModelContainer(
            for: TransferRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-transfer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        stagingRoot = directory.appendingPathComponent("staging", isDirectory: true)
        uploadStagingRoot = directory.appendingPathComponent("UploadStaging", isDirectory: true)
        guard let suite = UserDefaults(suiteName: defaultsSuite) else { throw CocoaError(.featureUnsupported) }
        defaults = suite
        var downloadRoots = [directory, directory.appendingPathComponent("downloads", isDirectory: true)]
        if let downloadsFolder {
            downloadRoots.insert(directory.appendingPathComponent(downloadsFolder, isDirectory: true), at: 0)
        }
        let testBackend = backend
        let saveSwitch = self.saveSwitch
        engine = TransferEngine(
            serverID: UUID().uuidString,
            host: SSHHost(hostname: "example.com", username: "user"),
            auth: auth,
            modelContext: container.mainContext,
            backendFactory: { [backendHosts, backends] context in
                backendHosts.names.append(context.host.hostname)
                return backends.next(first: testBackend)
            },
            overwritePolicy: policy,
            livenessGuard: guarder,
            autoStart: autoStart,
            backgroundRetryDelay: backgroundRetryDelay,
            isNetworkAvailable: isNetworkAvailable,
            notificationsEnabled: notificationsEnabled,
            notifyBackgroundRetry: { [backgroundRetryNotifications] count in
                backgroundRetryNotifications.value += count
            },
            downloadRoots: downloadRoots,
            downloadStagingRoot: stagingRoot,
            uploadStagingRoot: uploadStagingRoot,
            defaults: defaults,
            saveContext: { context in
                try saveSwitch.check()
                try context.save()
            }
        )
    }

    /// Lets `tearDown` wait for another engine that works in these folders.
    func adopt(_ engine: TransferEngine) {
        otherEngines.append(engine)
    }

    /// Ends all work first, because a late writer would make the folder again.
    /// `makeHarness` calls this after each test, also after a failed one.
    func tearDown() async {
        backend.releaseAll()
        backends.replacement?.releaseAll()
        for engine in [engine] + otherEngines {
            await engine.testTearDownAndWait()
        }
        defaults.removePersistentDomain(forName: defaultsSuite)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        XCTAssertNoThrow(try FileManager.default.removeItem(at: directory))
    }

    func updateHost(_ hostname: String, auth: SSHAuthentication = .none) {
        engine.updateConnection(
            host: SSHHost(hostname: hostname, username: "user"),
            auth: auth,
            proxyHops: [],
            forwardAgent: false,
            agentProvider: nil,
            keepAliveInterval: nil
        )
    }

    func makeLocalFile(named name: String, contents: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try contents.data(using: .utf8)?.write(to: url)
        return url
    }

    /// Starts once every chosen file is copied. Before that, a file whose copy
    /// is ready first can overtake another. For an engine without `autoStart`.
    func startInQueueOrder() async throws {
        try await waitUntil { !engine.isWorkerRunning }
        engine.startQueuedTransfers()
    }

    func waitForRecentCount(_ count: Int) async throws {
        let deadline = Date().addingTimeInterval(10)
        while engine.recent.count < count {
            if Date() > deadline {
                let activeStates = engine.active.map(\.state.rawValue).joined(separator: ",")
                XCTFail("Timed out waiting for recent count \(count), got \(engine.recent.count), active states [\(activeStates)]")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func waitForIdle() async throws {
        let deadline = Date().addingTimeInterval(10)
        var lastSnapshot: String?
        var stablePasses = 0
        while stablePasses < 3 {
            if Date() > deadline {
                XCTFail("Timed out waiting for idle, active count \(engine.active.count)")
                return
            }
            let snapshot = "\(engine.active.map(\.id))|\(engine.recent.map(\.id))"
            if engine.active.isEmpty, snapshot == lastSnapshot {
                stablePasses += 1
            } else {
                stablePasses = 0
            }
            lastSnapshot = snapshot
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() {
            if Date() > deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func waitForWorkerToStop() async throws {
        let deadline = Date().addingTimeInterval(10)
        while engine.isWorkerRunning || backend.closeCount == 0 {
            if Date() > deadline {
                XCTFail("Timed out waiting for the worker to stop")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        // Let anything the old worker would still start reach the backend.
        try await Task.sleep(nanoseconds: 100_000_000)
    }

    func waitForActiveRecord(_ predicate: (TransferRecord) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !engine.active.contains(where: predicate) {
            if Date() > deadline {
                let activeStates = engine.active.map { "\($0.state.rawValue):\($0.bytesTransferred)" }.joined(separator: ",")
                XCTFail("Timed out waiting for active record, active states [\(activeStates)]")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

private final class Counter {
    var value = 0
}

private final class HostLog {
    var names: [String] = []
}

/// Hands out the backend of the harness, and from the second connection on its
/// replacement if a test has set one.
@MainActor
private final class BackendSupply {
    var replacement: MockTransferBackend?
    private var isFirst = true

    func next(first: MockTransferBackend) -> MockTransferBackend {
        defer { isFirst = false }
        return isFirst ? first : replacement ?? first
    }
}

/// What several backends did, in one order.
private final class BackendJournal: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var entries: [String] { lock.withLock { lines } }

    func add(_ line: String) {
        lock.withLock { lines.append(line) }
    }
}

private func makeReloadSeededUploads(
    count: Int,
    state: TransferRecord.State,
    serverID: String,
    stagingRoot: URL,
    context: ModelContext
) throws -> String {
    var evictedStagedPath = ""
    for index in 0..<count {
        let record = TransferRecord(
            serverID: serverID,
            kind: .upload,
            localPath: makeReloadStagedUploadPath(stagingRoot: stagingRoot, serverID: serverID, index: index),
            remotePath: "/remote/\(index).txt",
            bytesTotal: 3,
            createdAt: Date(timeIntervalSince1970: TimeInterval(index))
        )
        record.state = state
        record.finishedAt = Date(timeIntervalSince1970: TimeInterval(count - index))
        context.insert(record)
        let stagedURL = URL(fileURLWithPath: record.localPath)
        try FileManager.default.createDirectory(at: stagedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("bad".utf8).write(to: stagedURL)
        if index == count - 1 {
            evictedStagedPath = stagedURL.path
        }
    }
    try context.save()
    return evictedStagedPath
}

private func makeReloadStagedUploadPath(stagingRoot: URL, serverID: String, index: Int) -> String {
    stagingRoot
        .appendingPathComponent(serverID, isDirectory: true)
        .appendingPathComponent("reload-\(index)", isDirectory: true)
        .appendingPathComponent("upload-\(index).txt")
        .path
}

private final class MockTransferBackend: TransferBackend, @unchecked Sendable {
    var exists = false
    var existingRemotePaths: Set<String> = []
    var home = "/home/mock"
    var directories: Set<String> = []
    var uploadHash = "abc123"
    var downloadHash = "abc123"
    var verifyOutcome: IntegrityVerifier.Outcome = .verified
    var uploadError: Error?
    /// Thrown once the server has acknowledged a part of the file.
    var uploadErrorAfterProgress: (sent: UInt64, total: UInt64, error: Error)?
    var downloadError: Error?
    var createLocalTempBeforeDownloadError = false
    var stallUploadAfterProgress = false
    var stallUploadCount = 0
    var stallDurationNanoseconds: UInt64 = 5_000_000_000
    /// Reported once more as sent and as total before an upload returns.
    var reportedUploadSize: UInt64?
    var remoteSizes: [String: UInt64] = [:]
    var uploadedPaths: [String] = []
    var uploadedFileNames: [String] = []
    var uploadOverwriteFlags: [Bool] = []
    var uploadStagingPaths: [String] = []
    /// Where links lead; other paths stand for themselves.
    var replacementPaths: [String: String] = [:]
    var uploadResumeOffsets: [UInt64] = []
    var verifyCalls = 0
    /// Errors thrown on the first N upload calls (one per element), then the
    /// upload succeeds. Lets a test simulate a connection drop mid-queue.
    var transientUploadErrors: [Error] = []
    var verifyError: Error?
    var closeCount = 0
    var removeRemoteTemporaryCount = 0
    /// Removals and closes, in the order in which they came.
    var events: [String] = []
    var isReachableForCleanUp = true
    var verifyStartOutcome: IntegrityVerifier.Outcome = .toolUnavailable
    var verifiedStartLengths: [UInt64] = []
    var journal: (name: String, entries: BackendJournal)?
    /// Files of folders that did not come from an earlier run.
    var createdFolderFileCount = 0
    /// Thrown after the files of a folder have arrived.
    var folderError: Error?
    /// What a downloaded folder holds, by path in the folder.
    var folderFiles = ["new": "done"]
    /// Thrown by the first lookups of whether a path is a folder.
    var transientDirectoryErrors: [Error] = []
    var folderResult: SFTPFolderTransferResult?
    var canVerifyFiles = true
    var remoteMetadata: [String: RemoteFileMetadata] = [:]
    var metadataError: Error?
    /// Questions about a remote path before a download, in order.
    var pathRequests: [String] = []
    /// Offset, partial bytes and fingerprint seen at the start of each download.
    var downloadAttempts: [(offset: UInt64, partial: Data?, fingerprint: RemoteFileMetadata?)] = []
    /// Thrown instead of CancellationError when a stalled upload is cancelled,
    /// as a transport that drops its channel on cancel would.
    var errorWhenStallCancelled: Error?
    /// Goes on only some time after a release, even in a cancelled task.
    var isSlowAfterRelease = false
    private let gateLock = NSLock()
    private var heldPoints: Set<String> = []
    private var reachedPoints: Set<String> = []
    private var waiters: [String: [CheckedContinuation<Bool, Never>]] = [:]
    var waiterCount: Int { gateLock.withLock { waiters.values.reduce(0) { $0 + $1.count } } }

    /// Suspends the backend at `point` (ignoring cancellation) until released.
    func hold(_ point: String) {
        gateLock.withLock { _ = heldPoints.insert(point) }
    }

    func release(_ point: String) {
        let released = gateLock.withLock {
            heldPoints.remove(point)
            return waiters.removeValue(forKey: point) ?? []
        }
        released.forEach { $0.resume(returning: true) }
    }

    /// A test that failed can have left a transfer held.
    func releaseAll() {
        gateLock.withLock { heldPoints }.forEach(release)
    }

    func waitUntilReached(_ point: String) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !gateLock.withLock({ reachedPoints.contains(point) }) {
            if Date() > deadline {
                XCTFail("Timed out waiting for \(point)")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func note(_ event: String) {
        guard let journal else { return }
        journal.entries.add("\(journal.name): \(event)")
    }

    /// Returns whether the backend was held at `point`.
    @discardableResult
    private func pass(_ point: String) async -> Bool {
        let wasHeld: Bool = await withCheckedContinuation { continuation in
            let isHeld = gateLock.withLock {
                // Together, so that a release after the arrival finds the waiter.
                reachedPoints.insert(point)
                guard heldPoints.contains(point) else { return false }
                waiters[point, default: []].append(continuation)
                return true
            }
            if !isHeld { continuation.resume(returning: false) }
        }
        if wasHeld, isSlowAfterRelease {
            await Task.detached { try? await Task.sleep(nanoseconds: 50_000_000) }.value
        }
        return wasHeld
    }

    func remoteFileMetadata(_ path: String) async throws -> RemoteFileMetadata? {
        pathRequests.append("metadata \(path)")
        await pass("metadata:\(path)")
        if let metadataError { throw metadataError }
        return remoteMetadata[path]
    }

    func homeDirectory() async throws -> String {
        home
    }

    func remoteExists(_ path: String) async throws -> Bool {
        await pass("exists:\(path)")
        return exists || existingRemotePaths.contains(path)
    }

    func remoteIsDirectory(_ path: String) async throws -> Bool {
        pathRequests.append("type \(path)")
        await pass("type:\(path)")
        if !transientDirectoryErrors.isEmpty {
            throw transientDirectoryErrors.removeFirst()
        }
        return directories.contains(path)
    }

    func remoteFileSize(_ path: String) async throws -> UInt64? {
        remoteSizes[path]
    }

    func replacementPath(for path: String) async throws -> String {
        replacementPaths[path] ?? path
    }

    func uploadFile(
        local: URL,
        remoteFinal: String,
        temporaryRemote: String,
        resumeOffset: UInt64,
        overwrite: Bool,
        progress: (UInt64, UInt64) -> Void
    ) async throws -> UploadTransferResult {
        uploadOverwriteFlags.append(overwrite)
        uploadStagingPaths.append(temporaryRemote)
        note("upload \(remoteFinal)")
        if !transientUploadErrors.isEmpty {
            throw transientUploadErrors.removeFirst()
        }
        if let uploadError { throw uploadError }
        guard FileManager.default.fileExists(atPath: local.path) else {
            throw TestTransferError.boom
        }
        uploadResumeOffsets.append(resumeOffset)
        uploadedPaths.append(remoteFinal)
        if await pass("upload:\(remoteFinal)") {
            // Once released, a cancelled transfer unwinds as a real one would.
            try Task.checkCancellation()
        }
        uploadedFileNames.append(local.lastPathComponent)
        if let failure = uploadErrorAfterProgress {
            progress(failure.sent, failure.total)
            await pass("sent:\(remoteFinal)")
            throw failure.error
        }
        let shouldStall: Bool
        if stallUploadCount > 0 {
            stallUploadCount -= 1
            shouldStall = true
        } else {
            shouldStall = stallUploadAfterProgress
        }
        if shouldStall {
            progress(max(resumeOffset, 1), max(resumeOffset, 1) + 5)
        } else {
            progress(max(resumeOffset, 1), max(resumeOffset, 1))
        }
        if shouldStall {
            do {
                try await Task.sleep(nanoseconds: stallDurationNanoseconds)
            } catch {
                await pass("stopped:\(remoteFinal)")
                throw errorWhenStallCancelled ?? error
            }
        }
        if let reportedUploadSize {
            progress(reportedUploadSize, reportedUploadSize)
        }
        return UploadTransferResult(localHash: uploadHash, verification: verifyOutcome)
    }

    func downloadFile(
        remote: String,
        localFinal: URL,
        temporaryLocal: URL,
        resumeOffset: UInt64,
        progress: (UInt64, UInt64) -> Void
    ) async throws -> String {
        downloadAttempts.append((
            offset: resumeOffset,
            partial: FileManager.default.contents(atPath: temporaryLocal.path),
            fingerprint: PartialDownloadFingerprint.read(at: temporaryLocal)
        ))
        if createLocalTempBeforeDownloadError {
            FileManager.default.createFile(atPath: temporaryLocal.path, contents: nil)
            try? Data("partial".utf8).write(to: temporaryLocal)
        }
        if let downloadError { throw downloadError }
        if directories.contains(remote) {
            await pass("directory:\(remote)")
            for (path, contents) in folderFiles {
                let file = localFinal.appendingPathComponent(path)
                guard !FileManager.default.fileExists(atPath: file.path) else { continue }
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                try Data(contents.utf8).write(to: file)
                createdFolderFileCount += 1
            }
            if let folderError { throw folderError }
            progress(1, 1)
            await pass("folder-file:\(remote)")
            try Task.checkCancellation()
            progress(4, 4)
            return downloadHash
        }
        FileManager.default.createFile(atPath: temporaryLocal.path, contents: nil)
        try? Data("done".utf8).write(to: temporaryLocal)
        if FileManager.default.fileExists(atPath: localFinal.path) {
            try FileManager.default.removeItem(at: localFinal)
        }
        try FileManager.default.moveItem(at: temporaryLocal, to: localFinal)
        progress(max(resumeOffset, 1), max(resumeOffset, 1))
        return downloadHash
    }

    func verify(remotePath: String, expectedLocalHex: String) async throws -> IntegrityVerifier.Outcome {
        verifyCalls += 1
        await pass("verify:\(remotePath)")
        if let verifyError { throw verifyError }
        return verifyOutcome
    }

    func verifyStart(of remotePath: String, length: UInt64, expectedLocalHex: String) async throws -> IntegrityVerifier.Outcome {
        verifiedStartLengths.append(length)
        return verifyStartOutcome
    }

    func downloadDirectory(
        remote: String,
        local: URL,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> SFTPFolderTransferResult {
        let hash = try await downloadFile(
            remote: remote, localFinal: local, temporaryLocal: local, resumeOffset: 0, progress: progress
        )
        return folderResult ?? SFTPFolderTransferResult(manifestHash: hash, filesTransferred: 1, bytesTransferred: 4)
    }

    func stageDownloadFile(
        remote: String,
        temporaryLocal: URL,
        resumeOffset: UInt64,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> StagedTransferDownload {
        downloadAttempts.append((
            offset: resumeOffset,
            partial: FileManager.default.contents(atPath: temporaryLocal.path),
            fingerprint: PartialDownloadFingerprint.read(at: temporaryLocal)
        ))
        await pass("stage:\(remote)")
        if createLocalTempBeforeDownloadError {
            FileManager.default.createFile(atPath: temporaryLocal.path, contents: nil)
            try Data("partial".utf8).write(to: temporaryLocal)
        }
        if let downloadError { throw downloadError }
        try Data("done".utf8).write(to: temporaryLocal)
        progress(max(resumeOffset, 1), max(resumeOffset, 1))
        return StagedTransferDownload(localHash: downloadHash, resumedOffset: resumeOffset)
    }

    func removeRemoteTemporary(_ path: String) async {
        removeRemoteTemporaryCount += 1
        events.append("remove \(path)")
    }

    func removeLeftover(_ path: String) async -> Bool {
        guard isReachableForCleanUp else { return false }
        await removeRemoteTemporary(path)
        return true
    }

    func canVerify(remotePath: String) async throws -> Bool { canVerifyFiles }

    func close() async {
        events.append("close")
        note("close")
        closeCount += 1
        await pass("close")
    }
}

private final class FailingRemoteFileBrowserBackendForTransfers: RemoteFileBrowserBackend, @unchecked Sendable {
    func homeDirectory() async throws -> String { "/srv/app" }
    func listDirectory(_ path: String) async throws -> [SFTPClient.DirectoryEntry] { [] }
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
