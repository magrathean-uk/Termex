import Foundation
import SwiftData
import XCTest
@testable import Termex
import SSHCore

@MainActor
final class TransferEngineTests: XCTestCase {
    func testUploadMovesThroughQueuedRunningCompletedVerified() async throws {
        let harness = try EngineHarness()
        harness.backend.exists = false
        harness.backend.uploadHash = "abc123"
        harness.backend.verifyOutcome = .verified
        let local = try harness.makeLocalFile(named: "a.txt", contents: "hello")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedVerified)
        XCTAssertEqual(record.sha256Local, "abc123")
        XCTAssertEqual(record.remotePath, "/remote/a.txt")
        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/a.txt"])
    }

    func testUploadUsesBackendVerificationWithoutSecondRemoteVerify() async throws {
        let harness = try EngineHarness()
        harness.backend.uploadHash = "abc123"
        harness.backend.verifyOutcome = .verified
        let local = try harness.makeLocalFile(named: "verified.txt", contents: "hello")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedVerified)
        XCTAssertEqual(harness.backend.verifyCalls, 0)
    }

    func testBackendFailureMarksFailed() async throws {
        let harness = try EngineHarness()
        harness.backend.uploadError = TestTransferError.boom
        let local = try harness.makeLocalFile(named: "bad.txt", contents: "bad")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .failed)
        XCTAssertTrue(record.failureReason?.contains("boom") == true)
    }

    func testCancelBeforeRunMarksCancelled() async throws {
        let harness = try EngineHarness(autoStart: false)
        let local = try harness.makeLocalFile(named: "later.txt", contents: "later")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        let id = try XCTUnwrap(harness.engine.active.first?.id)
        harness.engine.cancel(recordID: id)
        harness.engine.startQueuedTransfers()
        try await harness.waitForRecentCount(1)

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .cancelled)
        XCTAssertEqual(record.failureReason, "userCancelled")
        XCTAssertTrue(harness.backend.uploadedPaths.isEmpty)
    }

    func testExistingRemoteUsesOverwritePolicyOnceForApplyToAllBatch() async throws {
        let harness = try EngineHarness()
        harness.backend.exists = true
        let batchID = UUID()
        var prompts = 0
        harness.policy.uiPresenter = { _, _ in
            prompts += 1
            return .overwrite(applyToAll: true)
        }
        let first = try harness.makeLocalFile(named: "one.txt", contents: "1")
        let second = try harness.makeLocalFile(named: "two.txt", contents: "2")

        harness.engine.enqueueUpload(localFiles: [first, second], to: "/remote", batchID: batchID)
        try await harness.waitForRecentCount(2)

        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(harness.engine.recent.map(\.state), [.completedVerified, .completedVerified])
    }

    func testRecentIsCappedAtFifty() async throws {
        let harness = try EngineHarness()
        let urls = try (0..<55).map { try harness.makeLocalFile(named: "\($0).txt", contents: "\($0)") }

        harness.engine.enqueueUpload(localFiles: urls, to: "/remote")
        try await harness.waitForIdle()

        XCTAssertEqual(harness.engine.recent.count, 50)
    }

    func testTildeUploadUsesResolvedHomeDirectory() async throws {
        let harness = try EngineHarness()
        harness.backend.home = "/home/user"
        let local = try harness.makeLocalFile(named: "home.txt", contents: "home")

        harness.engine.enqueueUpload(localFiles: [local], to: "~")
        try await harness.waitForRecentCount(1)

        XCTAssertEqual(harness.backend.uploadedPaths, ["/home/user/home.txt"])
    }

    func testUploadUsesStagedCopyAfterSourceDisappears() async throws {
        let harness = try EngineHarness(autoStart: false)
        let local = try harness.makeLocalFile(named: "picked.txt", contents: "picked")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try FileManager.default.removeItem(at: local)
        harness.engine.startQueuedTransfers()
        try await harness.waitForRecentCount(1)

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedVerified)
        XCTAssertEqual(harness.backend.uploadedPaths, ["/remote/picked.txt"])
        XCTAssertEqual(harness.backend.uploadedFileNames, ["picked.txt"])
    }

    func testDirectoryDownloadCompletesUnverified() async throws {
        let harness = try EngineHarness()
        harness.backend.directories.insert("/remote/dir")
        let destination = harness.directory.appendingPathComponent("dir")

        harness.engine.enqueueDownload(remotePath: "/remote/dir", to: destination)
        try await harness.waitForRecentCount(1)

        let record = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(record.state, .completedUnverified)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
    }

    func testFailedUploadKeepsStableTemporaryPathAndRetriesFromRemoteTempSize() async throws {
        let harness = try EngineHarness()
        harness.backend.uploadError = TestTransferError.boom
        harness.backend.remoteSizes["/remote/.termex-tmp-upload-retry.bin"] = 2
        let local = try harness.makeLocalFile(named: "retry.bin", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForRecentCount(1)

        let failed = try XCTUnwrap(harness.engine.recent.first)
        failed.temporaryPath = "/remote/.termex-tmp-upload-retry.bin"
        failed.isResumable = true
        failed.resumeOffset = 2
        failed.bytesTransferred = 2
        harness.backend.uploadError = nil
        harness.engine.retry(failed)
        try await harness.waitForRecentCount(1)

        let completed = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(completed.state, .completedVerified)
        XCTAssertEqual(completed.temporaryPath, "/remote/.termex-tmp-upload-retry.bin")
        XCTAssertEqual(harness.backend.uploadResumeOffsets.last, 2)
    }

    func testDownloadRetryUsesStableTempFileAndLocalTempSize() async throws {
        let harness = try EngineHarness()
        harness.backend.downloadError = TestTransferError.boom
        let local = harness.directory.appendingPathComponent("download.bin")

        harness.engine.enqueueDownload(remotePath: "/remote/download.bin", to: local)
        try await harness.waitForRecentCount(1)

        let failed = try XCTUnwrap(harness.engine.recent.first)
        let temporaryPath = try XCTUnwrap(failed.temporaryPath)
        try Data("abc".utf8).write(to: URL(fileURLWithPath: temporaryPath))
        failed.isResumable = true
        failed.resumeOffset = 3
        failed.bytesTransferred = 3
        harness.backend.downloadError = nil
        harness.engine.retry(failed)
        try await harness.waitForRecentCount(1)

        let completed = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(completed.state, .completedVerified)
        XCTAssertEqual(completed.temporaryPath, temporaryPath)
        XCTAssertEqual(harness.backend.downloadResumeOffsets.last, 3)
    }

    func testBackgroundPauseKeepsTransferResumable() async throws {
        let harness = try EngineHarness(autoStart: false)
        let local = try harness.makeLocalFile(named: "pause.bin", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        let record = try XCTUnwrap(harness.engine.active.first)
        record.state = .running
        record.bytesTotal = 6
        record.bytesTransferred = 3
        record.resumeOffset = 3
        record.isResumable = true

        harness.guarder.pauseAllActive()

        XCTAssertEqual(record.state, .resumable)
        XCTAssertEqual(record.failureReason, "backgroundExpired")
        XCTAssertTrue(harness.engine.active.contains { $0.id == record.id })
        XCTAssertTrue(harness.engine.recent.isEmpty)
    }

    func testBackgroundPauseDoesNotBecomeCancelledWhenWorkerUnwinds() async throws {
        let harness = try EngineHarness(backgroundRetryDelay: -1)
        harness.backend.stallUploadAfterProgress = true
        let local = try harness.makeLocalFile(named: "pause-running.bin", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        try await harness.waitForActiveRecord { record in
            record.state == .running && record.bytesTransferred > 0
        }
        let record = try XCTUnwrap(harness.engine.active.first)

        harness.guarder.pauseAllActive()
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(record.state, .resumable)
        XCTAssertEqual(record.failureReason, "backgroundExpired")
        XCTAssertTrue(record.isResumable)
        XCTAssertEqual(record.resumeOffset, record.bytesTransferred)
        XCTAssertTrue(harness.engine.recent.isEmpty)
    }

    func testBackgroundRetryRequiresNetwork() async throws {
        let harness = try EngineHarness(
            autoStart: false,
            backgroundRetryDelay: 0.01,
            isNetworkAvailable: { false }
        )
        let local = try harness.makeLocalFile(named: "offline.bin", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        let record = try XCTUnwrap(harness.engine.active.first)
        record.state = .running
        record.bytesTotal = 6
        record.bytesTransferred = 3
        record.resumeOffset = 3
        record.isResumable = true

        harness.guarder.pauseAllActive()
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(record.state, .resumable)
        XCTAssertTrue(harness.backend.uploadResumeOffsets.isEmpty)
        XCTAssertEqual(harness.backgroundRetryNotificationCount, 0)
    }

    func testBackgroundRetryResumesAndNotifiesOnlyWhenEnabled() async throws {
        let harness = try EngineHarness(
            autoStart: false,
            backgroundRetryDelay: 0.01,
            isNetworkAvailable: { true },
            notificationsEnabled: { true }
        )
        let local = try harness.makeLocalFile(named: "resume.bin", contents: "abcdef")

        harness.engine.enqueueUpload(localFiles: [local], to: "/remote")
        let record = try XCTUnwrap(harness.engine.active.first)
        record.state = .running
        record.temporaryPath = "/remote/.termex-tmp-resume.bin"
        record.bytesTotal = 6
        record.bytesTransferred = 3
        record.resumeOffset = 3
        record.isResumable = true
        harness.backend.remoteSizes["/remote/.termex-tmp-resume.bin"] = 3

        harness.guarder.pauseAllActive()
        try await harness.waitForRecentCount(1)

        let completed = try XCTUnwrap(harness.engine.recent.first)
        XCTAssertEqual(completed.state, .completedVerified)
        XCTAssertEqual(harness.backend.uploadResumeOffsets.last, 3)
        XCTAssertEqual(harness.backgroundRetryNotificationCount, 1)
    }
}

private enum TestTransferError: Error, CustomStringConvertible {
    case boom

    var description: String { "boom" }
}

@MainActor
private final class EngineHarness {
    let container: ModelContainer
    let backend = MockTransferBackend()
    let policy = OverwritePolicy()
    let guarder = LivenessGuard()
    let engine: TransferEngine
    let directory: URL
    private let backgroundRetryNotifications = Counter()
    var backgroundRetryNotificationCount: Int { backgroundRetryNotifications.value }

    init(
        autoStart: Bool = true,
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
        let testBackend = backend
        engine = TransferEngine(
            serverID: "server-1",
            host: SSHHost(hostname: "example.com", username: "user"),
            auth: .none,
            modelContext: container.mainContext,
            backendFactory: { _ in testBackend },
            overwritePolicy: policy,
            livenessGuard: guarder,
            autoStart: autoStart,
            backgroundRetryDelay: backgroundRetryDelay,
            isNetworkAvailable: isNetworkAvailable,
            notificationsEnabled: notificationsEnabled,
            notifyBackgroundRetry: { [backgroundRetryNotifications] count in
                backgroundRetryNotifications.value += count
            }
        )
    }

    func makeLocalFile(named name: String, contents: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try contents.data(using: .utf8)?.write(to: url)
        return url
    }

    func waitForRecentCount(_ count: Int) async throws {
        let deadline = Date().addingTimeInterval(2)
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
        let deadline = Date().addingTimeInterval(2)
        while !engine.active.isEmpty {
            if Date() > deadline {
                XCTFail("Timed out waiting for idle, active count \(engine.active.count)")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func waitForActiveRecord(_ predicate: (TransferRecord) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(2)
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

private final class MockTransferBackend: TransferBackend, @unchecked Sendable {
    var exists = false
    var home = "/home/mock"
    var directories: Set<String> = []
    var uploadHash = "abc123"
    var downloadHash = "abc123"
    var verifyOutcome: IntegrityVerifier.Outcome = .verified
    var uploadError: Error?
    var downloadError: Error?
    var stallUploadAfterProgress = false
    var remoteSizes: [String: UInt64] = [:]
    var uploadedPaths: [String] = []
    var uploadedFileNames: [String] = []
    var uploadResumeOffsets: [UInt64] = []
    var downloadResumeOffsets: [UInt64] = []
    var verifyCalls = 0

    func homeDirectory() async throws -> String {
        home
    }

    func remoteExists(_ path: String) async throws -> Bool {
        exists
    }

    func remoteIsDirectory(_ path: String) async throws -> Bool {
        directories.contains(path)
    }

    func remoteFileSize(_ path: String) async throws -> UInt64? {
        remoteSizes[path]
    }

    func uploadFile(
        local: URL,
        remoteFinal: String,
        temporaryRemote: String,
        resumeOffset: UInt64,
        progress: (UInt64, UInt64) -> Void
    ) async throws -> UploadTransferResult {
        if let uploadError { throw uploadError }
        guard FileManager.default.fileExists(atPath: local.path) else {
            throw TestTransferError.boom
        }
        uploadResumeOffsets.append(resumeOffset)
        uploadedPaths.append(remoteFinal)
        uploadedFileNames.append(local.lastPathComponent)
        if stallUploadAfterProgress {
            progress(max(resumeOffset, 1), max(resumeOffset, 1) + 5)
        } else {
            progress(max(resumeOffset, 1), max(resumeOffset, 1))
        }
        if stallUploadAfterProgress {
            try await Task.sleep(nanoseconds: 5_000_000_000)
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
        if let downloadError { throw downloadError }
        downloadResumeOffsets.append(resumeOffset)
        if directories.contains(remote) {
            try FileManager.default.createDirectory(at: localFinal, withIntermediateDirectories: true)
            progress(1, 1)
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
        return verifyOutcome
    }

    func close() async {}
}
