import Foundation
import os
import AgentKit
import Crypto
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH
import SSHCore
import SwiftData
import SwiftUI

protocol TransferBackend: Sendable {
    func homeDirectory() async throws -> String
    func remoteExists(_ path: String) async throws -> Bool
    func remoteIsDirectory(_ path: String) async throws -> Bool
    func remoteFileSize(_ path: String) async throws -> UInt64?
    /// Size and modification time of a remote file, or nil when it does not
    /// exist or the backend cannot say (a partial download then restarts).
    func remoteFileMetadata(_ path: String) async throws -> RemoteFileMetadata?
    /// `overwrite` is true only when the user chose Overwrite for an existing
    /// target; otherwise finalising must not replace anything at `remoteFinal`.
    func uploadFile(
        local: URL,
        remoteFinal: String,
        temporaryRemote: String,
        resumeOffset: UInt64,
        overwrite: Bool,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> UploadTransferResult
    func downloadFile(
        remote: String,
        localFinal: URL,
        temporaryLocal: URL,
        resumeOffset: UInt64,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> String
    func stageDownloadFile(
        remote: String,
        temporaryLocal: URL,
        resumeOffset: UInt64,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> StagedTransferDownload
    func downloadDirectory(
        remote: String,
        local: URL,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> String
    func verify(remotePath: String, expectedLocalHex: String) async throws -> IntegrityVerifier.Outcome
    /// Where an upload that replaces `path` really goes: the file behind a
    /// symbolic link. The unfinished file has to be on the same filesystem.
    func replacementPath(for path: String) async throws -> String
    func removeRemoteTemporary(_ path: String) async
    /// Like `removeRemoteTemporary`, but false when the server was not reached
    /// and the file has to be removed another time.
    func removeLeftover(_ path: String) async -> Bool
    /// False when a downloaded copy of the remote file cannot be compared with
    /// it, for example because the server has no SHA-256 tool.
    func canVerify(remotePath: String) async throws -> Bool
    func close() async
}

extension TransferBackend {
    func replacementPath(for path: String) async throws -> String { path }
    func removeRemoteTemporary(_ path: String) async {}
    func removeLeftover(_ path: String) async -> Bool {
        await removeRemoteTemporary(path)
        return true
    }
    func canVerify(remotePath: String) async throws -> Bool { true }
    func remoteFileMetadata(_ path: String) async throws -> RemoteFileMetadata? { nil }
    func downloadDirectory(
        remote: String,
        local: URL,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> String {
        guard try await remoteIsDirectory(remote) else { throw CocoaError(.fileReadUnknown) }
        return try await downloadFile(
            remote: remote, localFinal: local,
            temporaryLocal: local.appendingPathExtension("staging"),
            resumeOffset: 0, progress: progress
        )
    }
    // Backends without resumable staging can still download to an isolated
    // destination. Never offer their partial bytes as a verified resume.
    func stageDownloadFile(
        remote: String,
        temporaryLocal: URL,
        resumeOffset: UInt64,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> StagedTransferDownload {
        let intermediate = temporaryLocal.appendingPathExtension("staging")
        defer { try? FileManager.default.removeItem(at: intermediate) }
        let hash = try await downloadFile(
            remote: remote,
            localFinal: temporaryLocal,
            temporaryLocal: intermediate,
            resumeOffset: 0,
            progress: progress
        )
        return StagedTransferDownload(localHash: hash, resumedOffset: 0)
    }
}

struct StagedTransferDownload: Sendable {
    let localHash: String
    let resumedOffset: UInt64
}

private struct TransferFolderError: Error, CustomStringConvertible {
    let folder: String
    let underlying: any Error

    var description: String {
        "Termex could not create the folder \(folder) on this device. \(underlying.localizedDescription)"
    }
}

struct UploadTransferResult: Sendable {
    let localHash: String
    let verification: IntegrityVerifier.Outcome
}

struct TransferBackendContext: Sendable {
    let host: SSHHost
    let auth: SSHAuthentication
    let proxyHops: [SSHProxyHop]
    let forwardAgent: Bool
    let agentProvider: AgentIdentityProvider?
    let keepAliveInterval: TimeInterval?
}

typealias TransferBackendFactory = @MainActor @Sendable (TransferBackendContext) -> any TransferBackend

struct TransferConnectionContext {
    let host: SSHHost
    let auth: SSHAuthentication
    let proxyHops: [SSHProxyHop]
    let forwardAgent: Bool
    let agentProvider: AgentIdentityProvider?
    let keepAliveInterval: TimeInterval?
}

private struct TransferExecutionResult: Sendable {
    let localHash: String
    let verification: IntegrityVerifier.Outcome
    let progress: TransferProgressEmissionGate.Progress
    /// Where a download went; its name can have been taken meanwhile.
    var savedAs: URL?
    /// Why a finished download is unverified, when another try cannot help.
    var note: String?
}

/// Display updates (about four a second) and checkpoints, which save the
/// record, go by time and not by bytes. The first progress is always saved,
/// because it marks the record as resumable.
final class TransferProgressEmissionGate: @unchecked Sendable {
    struct Progress: Equatable, Sendable {
        var transferred: UInt64 = 0
        var total: UInt64 = 0
    }

    struct Decision: Equatable, Sendable {
        let emit: Bool
        let checkpoint: Bool
    }

    private let minimumInterval: TimeInterval
    private let checkpointInterval: TimeInterval
    private let isFolderDownload: Bool
    private let lock = NSLock()
    private var lastEmitTime: TimeInterval
    private var lastEmitBytes: UInt64
    private var lastCheckpointTime: TimeInterval
    private var lastProgress = Progress()

    /// The newest progress, whether it was emitted or not.
    var latest: Progress { lock.withLock { lastProgress } }

    init(
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        minimumInterval: TimeInterval = 0.25,
        checkpointInterval: TimeInterval = 2,
        isFolderDownload: Bool = false
    ) {
        self.minimumInterval = minimumInterval
        self.checkpointInterval = checkpointInterval
        self.isFolderDownload = isFolderDownload
        lastEmitTime = now
        lastEmitBytes = 0
        lastCheckpointTime = now
    }

    func decision(
        transferred: UInt64,
        total: UInt64,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Decision {
        lock.lock()
        defer { lock.unlock() }

        lastProgress = Progress(transferred: transferred, total: total)
        let firstProgress = transferred > 0 && lastEmitBytes == 0
        // A folder download reports its total as reached after every file.
        let reachedEnd = !isFolderDownload && total > 0 && transferred >= total

        let shouldEmit = firstProgress
            || reachedEnd
            || now - lastEmitTime >= minimumInterval
        let shouldCheckpoint = firstProgress
            || reachedEnd
            || now - lastCheckpointTime >= checkpointInterval

        if shouldEmit {
            lastEmitBytes = transferred
            lastEmitTime = now
        }
        if shouldCheckpoint {
            lastCheckpointTime = now
        }
        return Decision(emit: shouldEmit, checkpoint: shouldCheckpoint)
    }
}

@MainActor
@Observable
final class TransferEngine {
    var id: String { serverID }
    var serverName: String { host.hostname }

    let serverID: String
    private(set) var host: SSHHost
    private(set) var auth: SSHAuthentication
    private(set) var proxyHops: [SSHProxyHop]
    private(set) var forwardAgent: Bool
    private(set) var agentProvider: AgentIdentityProvider?
    private(set) var keepAliveInterval: TimeInterval?

    private(set) var active: [TransferRecord] = []
    private(set) var recent: [TransferRecord] = []
    /// Also true while a chosen file is still being copied for an upload.
    var isWorkerRunning: Bool { workerTask != nil || !uploadStagings.isEmpty }

    private let modelContext: ModelContext
    /// Persists the context. A seam so tests can make a save fail.
    private let saveContext: (ModelContext) throws -> Void
    private let backendFactory: TransferBackendFactory
    private let overwritePolicy: OverwritePolicy
    private let livenessGuard: LivenessGuard
    private let autoStart: Bool
    private let backgroundRetryDelay: TimeInterval
    private let isNetworkAvailable: @MainActor () -> Bool
    private let notificationsEnabled: @MainActor () -> Bool
    private let notifyBackgroundRetry: @MainActor (Int) -> Void
    /// Folders a download may land in directly; see `isAllowedDownloadDestination`.
    /// New files go to the first one.
    private let downloadRoots: [URL]
    /// Where unfinished downloads wait, out of sight of the Files app.
    private let downloadStagingRoot: URL
    private let memos: TransferMemos
    private var backend: (any TransferBackend)?
    /// A changed address or login that arrived during a transfer.
    private var pendingConnection: TransferConnectionContext?
    /// Whether the server can check downloads; nil until it was asked.
    private var canVerifyDownloads: Bool?
    /// Copies of chosen files that are still being made, by record. Such a
    /// record is queued, and the worker passes over it until its copy is there.
    private var uploadStagings: [UUID: Task<Void, any Error>] = [:]
    private var lastUploadStaging: Task<Void, any Error>?
    /// The queue was started and not stopped since, so a copy that becomes
    /// ready may start it again.
    private var startsWhenStaged = false
    /// The removal of unfinished uploads from the server, once one was started.
    private var remoteCleanup: Task<Void, Never>?
    private var workerTask: Task<Void, Never>?
    /// Identifies the current worker so a stopped worker's cleanup leaves a
    /// newer one alone.
    private var workerID: UUID?
    /// The last stopped worker; a new worker waits for it to unwind so two
    /// workers never run transfers, or touch the shared backend, at once.
    private var stoppingWorker: Task<Void, Never>?
    private var activeTransferTask: Task<TransferExecutionResult, Error>?
    private var activeTransferRecordID: UUID?
    /// Retains ownership while an upload task unwinds after cancellation.
    private var currentUploadPath: String?
    /// The record `runOne` works on, also while a cancelled one unwinds.
    private var currentRecordID: UUID?
    /// True until the worker, also a stopped one, has left its queue. It then
    /// removes what the queue left on the server.
    private var isQueueRunning = false
    private var backgroundRetryWorkItem: DispatchWorkItem?
    private var isShutDown = false

    /// What the engine remembers about a record between its runs. In memory
    /// only, except for the consent to overwrite, which `memos` keeps as well.
    private struct RunMemory {
        /// The user chose Overwrite for this record's target.
        var overwriteConsented = false
        /// The last run downloaded a folder.
        var isFolder = false
        /// A run got past the overwrite check, so a target found by a later
        /// run can be this record's own work.
        var passedOverwriteCheck = false
        /// The furthest byte that any run reached.
        var furthestBytes: Int64 = 0
    }
    private var runMemory: [UUID: RunMemory] = [:]

    var protectedUploadPaths: [String] {
        active.filter { $0.kind == .upload }.map(\.localPath)
            + [currentUploadPath].compactMap { $0 }
    }

    init(
        serverID: String,
        host: SSHHost,
        auth: SSHAuthentication,
        proxyHops: [SSHProxyHop] = [],
        forwardAgent: Bool = false,
        agentProvider: AgentIdentityProvider? = nil,
        keepAliveInterval: TimeInterval? = nil,
        modelContext: ModelContext,
        backendFactory: @escaping TransferBackendFactory = { context in
            // Demo mode has no network; transfers run against the demo server sandbox.
            if AppModeManager.isDemoModeEnabled() {
                return DemoTransferBackend()
            }
            return LiveTransferBackend(
                host: context.host,
                auth: context.auth,
                proxyHops: context.proxyHops,
                forwardAgent: context.forwardAgent,
                agentProvider: context.agentProvider,
                keepAliveInterval: context.keepAliveInterval
            )
        },
        overwritePolicy: OverwritePolicy = OverwritePolicy(),
        livenessGuard: LivenessGuard,
        autoStart: Bool = true,
        backgroundRetryDelay: TimeInterval = 15,
        isNetworkAvailable: @escaping @MainActor () -> Bool = { true },
        notificationsEnabled: @escaping @MainActor () -> Bool = { false },
        notifyBackgroundRetry: @escaping @MainActor (Int) -> Void = { _ in },
        downloadRoots: [URL] = TransferEngine.defaultDownloadRoots,
        downloadStagingRoot: URL = TransferEngine.defaultDownloadStagingRoot,
        defaults: UserDefaults = .standard,
        saveContext: @escaping (ModelContext) throws -> Void = { try $0.save() }
    ) {
        self.serverID = serverID
        self.host = host
        self.auth = auth
        self.proxyHops = proxyHops
        self.forwardAgent = forwardAgent
        self.agentProvider = agentProvider
        self.keepAliveInterval = keepAliveInterval
        self.modelContext = modelContext
        self.saveContext = saveContext
        self.backendFactory = backendFactory
        self.overwritePolicy = overwritePolicy
        self.livenessGuard = livenessGuard
        self.autoStart = autoStart
        self.backgroundRetryDelay = backgroundRetryDelay
        self.isNetworkAvailable = isNetworkAvailable
        self.notificationsEnabled = notificationsEnabled
        self.notifyBackgroundRetry = notifyBackgroundRetry
        self.downloadRoots = downloadRoots
        self.downloadStagingRoot = downloadStagingRoot
        memos = TransferMemos(defaults: defaults)
        livenessGuard.cancelAllActive = { [weak self] in
            self?.cancelAll()
        }
        livenessGuard.pauseAllActive = { [weak self] in
            self?.pauseForBackgroundExpiration()
        }
        // The folder of an earlier version has no such mark yet.
        excludeFromBackup(uploadStagingRoot())
        reloadPersistedRecords()
        guard autoStart else { return }
        if active.contains(where: { $0.state == .queued || $0.state == .retrying }) {
            startQueuedTransfers()
        } else {
            cleanUpRemoteLeftovers(thenClose: nil)
        }
    }

    func updateConnection(
        host: SSHHost,
        auth: SSHAuthentication,
        proxyHops: [SSHProxyHop],
        forwardAgent: Bool,
        agentProvider: AgentIdentityProvider?,
        keepAliveInterval: TimeInterval?
    ) {
        guard !isShutDown else { return }
        let connection = TransferConnectionContext(
            host: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            keepAliveInterval: keepAliveInterval
        )
        // The running transfer keeps its connection; the next one gets this.
        guard currentRecordID == nil else {
            pendingConnection = connection
            return
        }
        apply(connection)
    }

    private func applyPendingConnection() {
        guard let connection = pendingConnection else { return }
        pendingConnection = nil
        apply(connection)
    }

    private func apply(_ connection: TransferConnectionContext) {
        if Self.serverKey(connection.host) != serverKey {
            stopTransfersForOldServer()
        }
        if connection.host != host
            || connection.proxyHops.map(\.host) != proxyHops.map(\.host)
            || connection.forwardAgent != forwardAgent {
            canVerifyDownloads = nil
            if let old = backend {
                backend = nil
                cleanUpRemoteLeftovers(thenClose: old)
            }
        }
        host = connection.host
        auth = connection.auth
        proxyHops = connection.proxyHops
        forwardAgent = connection.forwardAgent
        agentProvider = connection.agentProvider
        keepAliveInterval = connection.keepAliveInterval
        if autoStart, workerTask == nil, !isQueueRunning {
            cleanUpRemoteLeftovers(thenClose: nil)
        }
    }

    /// A waiting transfer was meant for the server as it was, and part of it
    /// can be there already. It goes to another machine or account only after
    /// the user has pressed Retry.
    private func stopTransfersForOldServer() {
        let waiting = active
        guard !waiting.isEmpty else { return }
        for record in waiting {
            if record.kind == .upload, let path = record.temporaryPath {
                // For the next time that the old server is used.
                memos.addRemoteLeftover(path, on: serverKey)
                record.temporaryPath = nil
            }
            finish(record, state: .failed, reason: Self.serverChangedReason)
            moveToRecentIfFinal(record)
        }
        save()
    }

    private static let serverChangedReason =
        "The address or user name of this server has changed. Retry to use the new one."

    /// One account on one machine.
    private static func serverKey(_ host: SSHHost) -> String {
        "\(host.username)@\(host.hostname.lowercased()):\(host.port)"
    }

    private var serverKey: String { Self.serverKey(host) }

    func enqueueUpload(localFiles: [URL], to remoteDir: String, batchID: UUID = UUID()) {
        guard !isShutDown else { return }
        for local in localFiles {
            let record = TransferRecord(
                serverID: serverID,
                kind: .upload,
                localPath: uploadStagingURL(for: local).path,
                remotePath: join(remoteDir, local.lastPathComponent),
                bytesTotal: 0
            )
            enqueue(record, batchID: batchID, batchSize: localFiles.count)
            stageUpload(record, from: local)
        }
        save()
        if autoStart {
            startQueuedTransfers()
        }
    }

    func enqueueDownloads(_ downloads: [(remotePath: String, localFinal: URL)], batchID: UUID = UUID()) {
        guard !isShutDown else { return }
        let batchSize = downloads.count
        for download in downloads {
            let record = TransferRecord(
                serverID: serverID,
                kind: .download,
                localPath: download.localFinal.path,
                remotePath: download.remotePath,
                bytesTotal: 0
            )
            enqueue(record, batchID: batchID, batchSize: batchSize)
        }
        save()
        if autoStart {
            startQueuedTransfers()
        }
    }

    func enqueueDownload(remotePath: String, to localFinal: URL, batchID: UUID = UUID()) {
        enqueueDownloads([(remotePath: remotePath, localFinal: localFinal)], batchID: batchID)
    }

    func startQueuedTransfers() {
        guard !isShutDown else { return }
        startsWhenStaged = true
        guard workerTask == nil else { return }
        let id = UUID()
        let previous = stoppingWorker
        workerID = id
        workerTask = Task { [weak self] in
            await previous?.value
            await self?.runQueue(workerID: id)
        }
    }

    /// Pause and Cancel All: the worker stops at its next check and its
    /// in-flight transfer is cancelled through the worker task.
    private func stopWorker() {
        activeTransferTask?.cancel()
        workerTask?.cancel()
        if let workerTask {
            stoppingWorker = workerTask
        }
        workerTask = nil
        workerID = nil
        startsWhenStaged = false
    }

    func cancel(recordID: UUID) {
        guard let record = active.first(where: { $0.id == recordID }) else { return }
        finish(record, state: .cancelled, reason: "userCancelled")
        moveToRecentIfFinal(record)
        // A retried transfer can still be .retrying, so match the record itself.
        if activeTransferRecordID == recordID {
            activeTransferTask?.cancel()
        }
        save()
        updateLivenessCount()
    }

    /// Removes a finished or paused transfer from the list, with what it left
    /// on this device and, for an upload, its unfinished file on the server.
    /// One that is waiting, running or still unwinding has to be cancelled first.
    func remove(recordID: UUID) {
        guard recordID != currentRecordID,
              let record = (active + recent).first(where: { $0.id == recordID }),
              record.state != .queued,
              record.state != .running,
              record.state != .retrying
        else { return }
        if record.state != .completedVerified, record.state != .completedUnverified {
            removeRemoteTemporary(of: record)
        }
        active.removeAll { $0.id == recordID }
        recent.removeAll { $0.id == recordID }
        discard(record)
        save()
        updateLivenessCount()
    }

    func retry(_ record: TransferRecord) {
        guard !isShutDown else { return }
        // Resume on a paused row: re-arm it in place, as the background retry does.
        if record.state == .resumable, active.contains(where: { $0.id == record.id }) {
            record.state = .retrying
            record.failureReason = nil
            record.retryCount = 0
            save()
            startQueuedTransfers()
            return
        }
        guard record.state != .queued,
            record.state != .running,
            record.state != .retrying,
            record.state != .resumable,
            record.state != .paused,
            record.canRetry
        else { return }
        guard !active.contains(where: { $0.id == record.id }) else { return }
        recent.removeAll { $0.id == record.id }
        // Ask again: when Overwrite failed, the user may prefer to keep both.
        // A transfer that only ended with the app keeps its answer.
        if record.failureReason != "appTerminated" {
            runMemory[record.id]?.overwriteConsented = false
            memos.forgetOverwriteConsent(for: record.id)
        }
        record.state = record.isResumable ? .resumable : .queued
        record.failureReason = nil
        record.finishedAt = nil
        record.bytesTransferred = record.isResumable ? record.resumeOffset : 0
        record.retryCount = 0
        if record.state == .resumable {
            record.state = .retrying
        }
        active.append(record)
        save()
        startQueuedTransfers()
    }

    func cancelAll() {
        let records = active.filter { $0.state == .queued || $0.state == .running || $0.state == .retrying }
        for record in records {
            finish(record, state: .cancelled, reason: "userCancelled")
            moveToRecentIfFinal(record)
        }
        stopWorker()
        save()
        updateLivenessCount()
    }

    func pauseForBackgroundExpiration() {
        let records = active.filter { $0.state == .queued || $0.state == .running || $0.state == .retrying }
        for record in records {
            if record.state == .queued {
                continue
            }
            record.state = pausedState(of: record)
            record.failureReason = "backgroundExpired"
            record.lastErrorAt = .now
            if record.bytesTransferred > 0 {
                record.resumeOffset = record.bytesTransferred
            }
        }
        stopWorker()
        save()
        updateLivenessCount()
        scheduleBackgroundRetryIfPossible()
    }

    func retryResumableTransfersIfNetworkAvailable() {
        backgroundRetryWorkItem?.cancel()
        runScheduledBackgroundRetry()
    }

    /// Cancels every transfer and forgets the login. The engine cannot be used
    /// again; its records may be deleted once `waitUntilStopped` returns.
    func shutDown() {
        isShutDown = true
        backgroundRetryWorkItem?.cancel()
        backgroundRetryWorkItem = nil
        auth = .none
        proxyHops = []
        agentProvider = nil
        pendingConnection = nil
        cancelAll()
    }

    func waitUntilStopped() async {
        await stoppingWorker?.value
        for staging in uploadStagings.values {
            _ = await staging.result
        }
        active = []
        recent = []
        updateLivenessCount()
    }

    /// Forgets the login and the records of an engine whose worker has ended.
    /// It reads no record, because they may be deleted by now. The engine
    /// cannot be used again.
    func releaseAfterStop() {
        isShutDown = true
        backgroundRetryWorkItem?.cancel()
        backgroundRetryWorkItem = nil
        auth = .none
        proxyHops = []
        agentProvider = nil
        pendingConnection = nil
        runMemory = [:]
        active = []
        recent = []
        updateLivenessCount()
    }

    private func enqueue(_ record: TransferRecord, batchID: UUID, batchSize: Int) {
        record.batchID = batchID
        record.batchSize = batchSize
        modelContext.insert(record)
        active.append(record)
        updateLivenessCount()
    }

    private func runQueue(workerID id: UUID) async {
        isQueueRunning = true
        while !Task.isCancelled {
            applyPendingConnection()
            guard let next = active.first(where: {
                ($0.state == .queued || $0.state == .retrying) && uploadStagings[$0.id] == nil
            }) else { break }
            await runOne(next)
        }
        isQueueRunning = false
        if workerID == id {
            workerTask = nil
            workerID = nil
        }
        updateLivenessCount()
        // A newer worker waits for this one, so the backend is still ours.
        // Neither the clean-up nor the close is awaited: one that never
        // completes must not hold that newer worker.
        let finishedBackend = backend
        backend = nil
        cleanUpRemoteLeftovers(thenClose: finishedBackend)
        applyPendingConnection()
    }

    private func scheduleBackgroundRetryIfPossible() {
        guard backgroundRetryDelay >= 0 else { return }
        guard active.contains(where: { $0.state == .resumable || $0.state == .queued }) else { return }
        backgroundRetryWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.runScheduledBackgroundRetry()
            }
        }
        backgroundRetryWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, backgroundRetryDelay), execute: workItem)
    }

    private func runScheduledBackgroundRetry() {
        backgroundRetryWorkItem = nil
        guard isNetworkAvailable() else { return }
        let resumableRecords = active.filter { $0.state == .resumable }
        let queuedRecords = active.filter { $0.state == .queued }
        let records = resumableRecords + queuedRecords
        guard !records.isEmpty else { return }
        for record in records {
            record.retryCount = 0
        }
        for record in resumableRecords {
            record.state = .retrying
            record.failureReason = nil
            record.finishedAt = nil
        }
        for record in queuedRecords where record.failureReason == "backgroundExpired" {
            record.failureReason = nil
        }
        save()
        if notificationsEnabled() {
            notifyBackgroundRetry(records.count)
        }
        startQueuedTransfers()
    }

    private func runOne(_ record: TransferRecord) async {
        if record.state == .cancelled {
            moveToRecentIfFinal(record)
            return
        }
        if rejectIfUnsafeDestination(record) {
            save()
            moveToRecentIfFinal(record)
            return
        }
        if record.kind == .download {
            useCurrentDownloadsFolder(for: record)
        }

        currentRecordID = record.id
        if record.kind == .upload {
            currentUploadPath = record.localPath
        }
        defer {
            currentRecordID = nil
            currentUploadPath = nil
            cleanupStagedUploadIfNeeded(record)
        }

        let transferBackend = backend ?? makeBackend()
        backend = transferBackend
        let furthestBytes = max(runMemory[record.id]?.furthestBytes ?? 0, record.bytesTransferred)
        runMemory[record.id, default: RunMemory()].furthestBytes = furthestBytes
        record.state = record.retryCount > 0 ? .retrying : .running
        save()
        updateLivenessCount()

        do {
            record.remotePath = try await resolvedRemotePath(record.remotePath, backend: transferBackend)
            let isDirectoryDownload: Bool
            if record.kind == .download {
                isDirectoryDownload = (try? await transferBackend.remoteIsDirectory(record.remotePath)) == true
            } else {
                isDirectoryDownload = false
            }
            runMemory[record.id, default: RunMemory()].isFolder = isDirectoryDownload

            // Only an explicit Overwrite may replace an existing upload target;
            // every other upload finalises without replacing anything.
            var overwriteConsented = false
            if try await shouldPromptForOverwrite(record, backend: transferBackend) {
                let memory = runMemory[record.id] ?? RunMemory()
                let decision: OverwritePolicy.Decision
                if memory.overwriteConsented {
                    // Chosen before a reconnect or a pause; do not stop to ask again.
                    decision = .overwrite
                } else {
                    var canReplace = true
                    if record.kind == .download, !isDirectoryDownload {
                        canReplace = await serverCanVerify(record.remotePath, backend: transferBackend)
                        try ensureStillWanted(record)
                    }
                    decision = await overwritePolicy.resolve(
                        path: record.kind == .upload ? record.remotePath : record.localPath,
                        batchID: record.batchID,
                        batchSize: record.batchSize,
                        reusesStickyRename: !memory.passedOverwriteCheck,
                        canReplace: canReplace
                    )
                }
                // The prompt can outlive the record: Cancel All, background
                // expiry, or cancelling its row in Transfers while it waits.
                try ensureStillWanted(record)
                switch decision {
                case .overwrite:
                    overwriteConsented = true
                    runMemory[record.id, default: RunMemory()].overwriteConsented = true
                    memos.rememberOverwriteConsent(for: record.id)
                case .rename:
                    if record.kind == .upload {
                        record.remotePath = try await renamedUploadPath(record.remotePath, backend: transferBackend)
                    } else {
                        record.localPath = renamedDownloadPath(record.localPath)
                    }
                case .cancel:
                    finish(record, state: .cancelled, reason: "userCancelled")
                    save()
                    moveToRecentIfFinal(record)
                    return
                }
            }

            try ensureStillWanted(record)
            runMemory[record.id, default: RunMemory()].passedOverwriteCheck = true
            let transferTask = try await makeTransferTask(
                for: record,
                backend: transferBackend,
                isDirectoryDownload: isDirectoryDownload,
                overwrite: overwriteConsented
            )
            activeTransferTask = transferTask
            activeTransferRecordID = record.id
            defer {
                activeTransferTask = nil
                activeTransferRecordID = nil
            }
            if record.state == .cancelled {
                transferTask.cancel()
            }
            // The transfer is an unstructured task: pass a pause or Cancel All
            // through, including one that landed while it was being prepared.
            let execution = try await withTaskCancellationHandler {
                try await transferTask.value
            } onCancel: {
                transferTask.cancel()
            }

            await Task.yield()
            // Updates that are still on their way no longer reach a finished
            // record, and a folder's last one may not have been emitted.
            if execution.progress.transferred > 0 {
                record.bytesTransferred = Int64(clamping: execution.progress.transferred)
                record.bytesTotal = Int64(clamping: execution.progress.total)
            }
            record.sha256Local = execution.localHash
            if let savedAs = execution.savedAs {
                record.localPath = savedAs.path
            }
            switch execution.verification {
            case .verified:
                finish(record, state: .completedVerified)
            case .mismatch(let local, let remote):
                record.sha256Local = local
                record.sha256Remote = remote
                finish(record, state: .failed, reason: "integrityMismatch")
            case .toolUnavailable:
                finish(record, state: .completedUnverified, reason: execution.note)
            }
        } catch let error where record.state != .cancelled && (error is CancellationError || Task.isCancelled) {
            // Paused, whatever the interrupted transport threw (Cancel All and
            // a row cancel mark the record cancelled first). The pause already
            // queued the record and a background retry may have re-armed it
            // while this worker unwound, so keep its state; note the progress.
            noteProgressForResume(record)
            if record.state == .running {
                record.state = pausedState(of: record)
            }
            save()
            updateLivenessCount()
            return
        } catch where record.state == .cancelled {
            finish(record, state: .cancelled, reason: "userCancelled")
        } catch let mismatch as TransferIntegrityMismatch {
            record.sha256Local = mismatch.local
            record.sha256Remote = mismatch.remote
            finish(record, state: .failed, reason: "integrityMismatch")
        } catch {
            let connectionLost = Self.isConnectionError(error)
            if connectionLost {
                // The cached backend rides a dead SSH session; without a reset
                // every remaining queued record fails instantly on it.
                let deadBackend = backend
                backend = nil
                Task { await deadBackend?.close() }
                // Only failures in a row count. "Got further than ever" and not
                // "moved bytes", so restarts from zero cannot go on for ever.
                if record.bytesTransferred > furthestBytes {
                    record.retryCount = 0
                }
            }
            if connectionLost, record.retryCount < Self.maxConnectionRetries {
                record.retryCount += 1
                record.lastErrorAt = .now
                noteProgressForResume(record)
                record.state = .retrying
                record.failureReason = nil
                save()
                updateLivenessCount()
                let delay = min(pow(2.0, Double(record.retryCount - 1)), 8)
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                // Without any network, wait for it instead of using up the
                // attempts of this record and then of every one behind it.
                while !isNetworkAvailable(), record.state == .retrying, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
                return
            }
            // A download that has all its bytes keeps them, so that Retry only
            // has to check them. An upload refused after its last byte starts
            // over, which lets the clean-up below remove its file on the server.
            finish(
                record,
                state: .failed,
                reason: Self.failureReason(for: error),
                resumable: connectionLost || record.kind == .download || record.bytesTransferred < record.bytesTotal
            )
        }

        // A transfer that finished but whose record could not be saved must not
        // be reported as completed: after a relaunch the record would still be
        // running. Show it as failed, so the user can retry; one attempt only.
        if !save(), record.state == .completedVerified || record.state == .completedUnverified {
            finish(record, state: .failed, reason: "recordNotSaved")
        }
        moveToRecentIfFinal(record)
        updateLivenessCount()
    }

    /// `retryCount` holds the connection failures in a row.
    private static let maxConnectionRetries = 3

    /// Where downloads go. The Files app shows everything in Documents, so
    /// nothing but finished downloads may be saved there.
    nonisolated static var downloadsFolder: URL {
        URL.documentsDirectory.appending(path: "Downloads", directoryHint: .isDirectory)
    }

    /// Earlier versions used the second folder, which only the app can see.
    /// Their files are still there.
    nonisolated static var defaultDownloadRoots: [URL] {
        [downloadsFolder, URL.downloadsDirectory]
    }

    /// On the volume of the downloads folder, so that a finished file only has
    /// to be renamed.
    nonisolated static var defaultDownloadStagingRoot: URL {
        URL.applicationSupportDirectory.appending(path: "DownloadStaging", directoryHint: .isDirectory)
    }

    /// Sends a download that was queued for the folder of an earlier version
    /// to the present one. The destination has passed the safety check.
    private func useCurrentDownloadsFolder(for record: TransferRecord) {
        guard let folder = downloadRoots.first, let name = Self.pathComponents(record.localPath).last else { return }
        record.localPath = folder.path + "/" + name
    }

    private func serverCanVerify(_ remotePath: String, backend: any TransferBackend) async -> Bool {
        if let canVerifyDownloads { return canVerifyDownloads }
        // No answer is no reason to warn; the check after the download decides.
        guard let answer = try? await backend.canVerify(remotePath: remotePath) else { return true }
        canVerifyDownloads = answer
        return answer
    }

    private func makeBackend() -> any TransferBackend {
        backendFactory(TransferBackendContext(
            host: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            keepAliveInterval: keepAliveInterval
        ))
    }

    /// All bytes can have arrived already; the next run then only checks the
    /// file and moves it into place.
    private func noteProgressForResume(_ record: TransferRecord) {
        guard record.bytesTransferred > 0 else { return }
        record.isResumable = true
        record.resumeOffset = record.bytesTransferred
    }

    /// A paused folder goes on by itself like a queued transfer: it has no
    /// byte offset to resume from, only the files that have arrived.
    private func pausedState(of record: TransferRecord) -> TransferRecord.State {
        record.isResumable && !isFolderDownload(record) ? .resumable : .queued
    }

    private func isFolderDownload(_ record: TransferRecord) -> Bool {
        guard record.kind == .download else { return false }
        if runMemory[record.id]?.isFolder == true { return true }
        guard let temporaryPath = record.temporaryPath else { return false }
        return Self.isFolder(URL(fileURLWithPath: temporaryPath))
    }

    nonisolated private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Pause and Cancel All cancel the worker; cancelling a row marks it.
    private func ensureStillWanted(_ record: TransferRecord) throws {
        try Task.checkCancellation()
        if record.state == .cancelled {
            throw CancellationError()
        }
    }

    /// The row shows this text. A short remote file reads as plain English; the
    /// record stays resumable, so Retry continues from the saved partial.
    nonisolated private static func failureReason(for error: Error) -> String {
        if let sftpError = error as? SFTPError, case .unexpectedEndOfFile = sftpError {
            return sftpError.localizedDescription
        }
        return String(describing: error)
    }

    nonisolated private static func isConnectionError(_ error: Error) -> Bool {
        if let sftpError = error as? SFTPError {
            switch sftpError {
            case .channelClosed, .noConnection, .connectionLost:
                return true
            default:
                return false
            }
        }
        if let coreError = error as? SSHCoreError {
            switch coreError {
            case .connectionLost, .timeout, .invalidChannel:
                return true
            default:
                return false
            }
        }
        // What a dropped TCP connection raises before SSHCore gives it a name.
        if let channelError = error as? ChannelError {
            switch channelError {
            case .eof, .ioOnClosedChannel, .alreadyClosed, .outputClosed, .inputClosed, .connectTimeout:
                return true
            default:
                return false
            }
        }
        if let sshError = error as? NIOSSHError {
            return sshError.type == .tcpShutdown
        }
        // A reconnect while the network is still away.
        return error is NIOConnectionError || error is IOError
    }

    private func resolvedRemotePath(_ path: String, backend: any TransferBackend) async throws -> String {
        guard path == "~" || path.hasPrefix("~/") else { return path }
        let home = try await backend.homeDirectory()
        guard path != "~" else { return home }
        let suffix = String(path.dropFirst(2))
        if home.hasSuffix("/") {
            return home + suffix
        }
        return home + "/" + suffix
    }

    private func shouldPromptForOverwrite(_ record: TransferRecord, backend: any TransferBackend) async throws -> Bool {
        switch record.kind {
        case .upload:
            return try await backend.remoteExists(record.remotePath)
        case .download:
            return FileManager.default.fileExists(atPath: record.localPath)
        }
    }

    private func uploadResumeOffset(
        for record: TransferRecord,
        temporaryRemote: String,
        backend: any TransferBackend
    ) async throws -> UInt64 {
        guard record.isResumable else { return 0 }
        let remoteSize = try await backend.remoteFileSize(temporaryRemote) ?? 0
        let localSize = UInt64(max(fileSize(URL(fileURLWithPath: record.localPath)), 0))
        // Writes travel in parallel, so after a drop the remote file can end
        // beyond a gap. Only the acknowledged offset is known to have none.
        let offset = min(remoteSize, localSize, UInt64(max(record.resumeOffset, 0)))
        record.resumeOffset = Int64(offset)
        record.bytesTransferred = Int64(offset)
        return offset
    }

    private func downloadResumeOffset(for record: TransferRecord, temporaryLocal: URL) -> UInt64 {
        guard record.isResumable else { return 0 }
        let offset = UInt64(max(fileSize(temporaryLocal), 0))
        record.resumeOffset = Int64(offset)
        record.bytesTransferred = Int64(offset)
        return offset
    }

    /// Early exit only: a partial is offered for resume while this STAT
    /// still matches its fingerprint; otherwise (changed, missing, no
    /// modification time, or no fingerprint) it is deleted and the download
    /// restarts from 0. The fingerprint itself is written only by the backend
    /// from FSTAT of the opened file, which SSHCore checks again before
    /// resuming. A stat error propagates so the partial is kept.
    private func checkedDownloadResumeOffset(
        _ offset: UInt64,
        for record: TransferRecord,
        temporaryLocal: URL,
        backend: any TransferBackend
    ) async throws -> UInt64 {
        // Without a modification time a same-size change cannot be ruled
        // out, so such a file is never resumed.
        let remote = try await backend.remoteFileMetadata(record.remotePath)
        let fingerprint = remote?.modifiedTime == nil ? nil : remote
        if offset > 0, let fingerprint, PartialDownloadFingerprint.read(at: temporaryLocal) == fingerprint {
            return offset
        }
        try? FileManager.default.removeItem(at: temporaryLocal)
        record.resumeOffset = 0
        record.bytesTransferred = 0
        return 0
    }

    /// A download lands directly in one of `downloadRoots`, under the remote
    /// file's name or the "name (n).ext" form Keep Both gives it. Every
    /// component is also held to the #34 entry-name rule (split by Unicode
    /// scalar). A record persisted before #34 may hold a `..` component, or a
    /// listing name with a separator stored as a nested path; neither passes.
    /// Directory downloads land the same way; their contents follow SSHCore.
    private func isAllowedDownloadDestination(_ record: TransferRecord) -> Bool {
        let components = Self.pathComponents(record.localPath)
        guard let leaf = components.last, components.allSatisfy(SFTPClient.isSafeEntryName) else { return false }
        let parent = Array(components.dropLast())
        guard downloadRoots.contains(where: { Self.pathComponents($0.path) == parent }) else { return false }
        // A typed `~` download keeps its folder name after runOne resolves the
        // remote path to the home directory.
        let remoteNames = [(record.remotePath as NSString).lastPathComponent, "~"]
        return remoteNames.contains { Self.isRenamedOrSameName(leaf, as: $0) }
    }

    nonisolated private static func pathComponents(_ path: String) -> [String] {
        path.unicodeScalars.split(separator: "/").map { String(String.UnicodeScalarView($0)) }
    }

    /// True when `leaf` is `name`, or `name` after one or more Keep Both
    /// renames (`renamedDownloadPath`: "base (n).ext", or a 6-character
    /// suffix as the last resort). A 6-hex extension can be either the
    /// fallback suffix or the remote name's own extension, so both readings
    /// are tried.
    nonisolated private static func isRenamedOrSameName(_ leaf: String, as name: String, depth: Int = 8) -> Bool {
        if leaf == name { return true }
        // Each retry that meets an existing file can rename once more; a few
        // layers are plenty, and the bound keeps a hostile name cheap.
        guard depth > 0 else { return false }
        let url = URL(fileURLWithPath: leaf)
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        if ext.count == 6, ext.allSatisfy(\.isHexDigit), isRenamedOrSameName(base, as: name, depth: depth - 1) {
            return true
        }
        guard base.hasSuffix(")"), let open = base.range(of: " (", options: .backwards) else { return false }
        let digits = base[open.upperBound..<base.index(before: base.endIndex)]
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        let unnumbered = String(base[..<open.lowerBound]) + (ext.isEmpty ? "" : ".\(ext)")
        return isRenamedOrSameName(unnumbered, as: name, depth: depth - 1)
    }

    /// Fails a download whose destination breaks that rule; true if it did.
    private func rejectIfUnsafeDestination(_ record: TransferRecord) -> Bool {
        guard record.kind == .download, !isAllowedDownloadDestination(record) else { return false }
        finish(record, state: .failed, reason: "unsafeDestination")
        // Never resumed or retried into the unsafe path; the partial goes.
        record.isResumable = false
        return true
    }

    private func progressUpdater(
        for record: TransferRecord,
        gate: TransferProgressEmissionGate
    ) -> @Sendable (UInt64, UInt64) -> Void {
        let recordID = record.id
        let rate = TransferRateEstimator.RateBox()
        return { [weak self, gate, rate] transferred, total in
            let decision = gate.decision(transferred: transferred, total: total)
            guard decision.emit || decision.checkpoint else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let bps = rate.update(bytes: transferred, at: now)
            // The server supplies these sizes; one above Int64.max must not trap.
            let bytesTransferred = Int64(clamping: transferred)
            let bytesTotal = Int64(clamping: total)
            Task { @MainActor [weak self] in
                // A finished record keeps what its run settled.
                guard let self, let record = self.active.first(where: { $0.id == recordID }) else { return }
                // Checkpoint state is always kept exact, independent of display.
                record.resumeOffset = bytesTransferred
                record.isResumable = transferred > 0
                // Data flows again after a reconnect. A paused record that was
                // re-armed for the next worker keeps its state.
                if record.state == .retrying, self.activeTransferRecordID == recordID,
                   self.activeTransferTask?.isCancelled == false {
                    record.state = .running
                }
                if decision.emit || record.bytesTotal != bytesTotal {
                    record.bytesTransferred = bytesTransferred
                    record.bytesTotal = bytesTotal
                    record.bytesPerSecond = bps
                    record.etaSeconds = rate.eta(bytesTransferred: transferred, bytesTotal: total)
                }
                if decision.checkpoint {
                    self.save()
                }
            }
        }
    }

    /// `resumable` keeps the partial file of a failed transfer for Retry; a
    /// copy that is known to be bad must not be continued.
    private func finish(
        _ record: TransferRecord,
        state: TransferRecord.State,
        reason: String? = nil,
        resumable: Bool = false
    ) {
        record.state = state
        record.failureReason = reason
        record.finishedAt = .now
        record.isResumable = false
        memos.forgetOverwriteConsent(for: record.id)
        if state == .cancelled {
            uploadStagings[record.id]?.cancel()
        }
        if state == .failed {
            record.lastErrorAt = .now
            if resumable {
                noteProgressForResume(record)
            }
        }
    }

    private func moveToRecentIfFinal(_ record: TransferRecord) {
        guard record.state != .queued, record.state != .running, record.state != .retrying else { return }
        active.removeAll { $0.id == record.id }
        recent.removeAll { $0.id == record.id }
        recent.insert(record, at: 0)
        cleanupTemporaryArtifactsIfNeeded(record)
        pruneRecent()
        updateLivenessCount()
    }

    /// Keeps the 50 newest finished transfers. A failed one stays until it is
    /// retried or removed: later successes must not push it out of sight.
    private func pruneRecent() {
        let overflow = recent.filter { $0.state != .failed }
            .dropFirst(50)
            .filter { $0.id != currentRecordID }
        guard !overflow.isEmpty else { return }
        let overflowIDs = Set(overflow.map(\.id))
        recent.removeAll { overflowIDs.contains($0.id) }
        for record in overflow {
            discard(record)
        }
        save()
    }

    private func makeTransferTask(
        for record: TransferRecord,
        backend: any TransferBackend,
        isDirectoryDownload: Bool,
        overwrite: Bool
    ) async throws -> Task<TransferExecutionResult, Error> {
        switch record.kind {
        case .upload:
            let target = try await overwrite
                ? backend.replacementPath(for: record.remotePath)
                : record.remotePath
            var temporaryRemote = stableRemoteTemporaryPath(for: target, id: record.id)
            if let earlier = record.temporaryPath {
                if (earlier as NSString).deletingLastPathComponent
                    == (temporaryRemote as NSString).deletingLastPathComponent {
                    temporaryRemote = earlier
                } else {
                    // Another choice in the overwrite question moved the target, maybe to another
                    // filesystem, where the finished file could not be renamed into place.
                    await backend.removeRemoteTemporary(earlier)
                }
            }
            record.temporaryPath = temporaryRemote
            // The removal of this file after an earlier run must not hit the new one.
            if memos.remoteLeftovers(on: serverKey).contains(temporaryRemote) {
                memos.removeRemoteLeftover(temporaryRemote, on: serverKey)
                await remoteCleanup?.value
            }
            let resumeOffset = try await uploadResumeOffset(
                for: record,
                temporaryRemote: temporaryRemote,
                backend: backend
            )
            let localURL = URL(fileURLWithPath: record.localPath)
            let remotePath = record.remotePath
            let gate = TransferProgressEmissionGate()
            let progress = progressUpdater(for: record, gate: gate)
            return Task {
                let uploadResult = try await backend.uploadFile(
                    local: localURL,
                    remoteFinal: remotePath,
                    temporaryRemote: temporaryRemote,
                    resumeOffset: resumeOffset,
                    overwrite: overwrite,
                    progress: progress
                )
                return TransferExecutionResult(
                    localHash: uploadResult.localHash,
                    verification: uploadResult.verification,
                    progress: gate.latest
                )
            }
        case .download:
            let localFinal = URL(fileURLWithPath: record.localPath)
            let temporaryLocal = URL(fileURLWithPath: localTemporaryPath(for: record))
            record.temporaryPath = temporaryLocal.path
            // Neither folder exists in a new installation.
            try Self.createFolder(localFinal.deletingLastPathComponent())
            try Self.createFolder(temporaryLocal.deletingLastPathComponent())
            excludeFromBackup(downloadStagingRoot)
            var resumeOffset: UInt64 = 0
            if isDirectoryDownload {
                record.resumeOffset = 0
                record.bytesTransferred = 0
            } else {
                resumeOffset = try await checkedDownloadResumeOffset(
                    downloadResumeOffset(for: record, temporaryLocal: temporaryLocal),
                    for: record,
                    temporaryLocal: temporaryLocal,
                    backend: backend
                )
            }
            let remotePath = record.remotePath
            let gate = TransferProgressEmissionGate(isFolderDownload: isDirectoryDownload)
            let progress = progressUpdater(for: record, gate: gate)
            return Task {
                if isDirectoryDownload {
                    if overwrite {
                        var isDirectory: ObjCBool = false
                        if FileManager.default.fileExists(atPath: localFinal.path, isDirectory: &isDirectory),
                           !isDirectory.boolValue {
                            throw CocoaError(.fileWriteFileExists)
                        }
                        let hash = try await backend.downloadDirectory(remote: remotePath, local: localFinal, progress: progress)
                        return TransferExecutionResult(localHash: hash, verification: .toolUnavailable, progress: gate.latest)
                    }
                    // Kept when the run is interrupted, so that the next one finds the files that arrived.
                    try await Task.detached { try TransferEngine.prepareFolderStaging(temporaryLocal) }.value
                    let hash = try await backend.downloadDirectory(remote: remotePath, local: temporaryLocal, progress: progress)
                    try Task.checkCancellation()
                    let savedAs = try TransferEngine.publish(temporaryLocal, to: localFinal, overwrite: false)
                    return TransferExecutionResult(
                        localHash: hash, verification: .toolUnavailable, progress: gate.latest, savedAs: savedAs
                    )
                }

                let staged = try await backend.stageDownloadFile(
                    remote: remotePath, temporaryLocal: temporaryLocal,
                    resumeOffset: resumeOffset, progress: progress
                )
                let verification = try await TransferEngine.checkDownload(
                    staged, remotePath: remotePath, backend: backend, overwrite: overwrite
                )
                var replaces = overwrite
                var note: String?
                switch verification {
                case .verified?, nil:
                    break
                case .mismatch(let local, let remote)?:
                    throw TransferIntegrityMismatch(local: local, remote: remote)
                case .toolUnavailable?:
                    // Only a checked copy may replace a file, but the download is complete and stays.
                    // A resumed one also counts: size and modification time of the source were compared.
                    replaces = false
                    note = overwrite ? TransferRecord.keptBothReason : TransferRecord.uncheckedReason
                }
                try Task.checkCancellation()
                let savedAs = try TransferEngine.publish(temporaryLocal, to: localFinal, overwrite: replaces)
                // Only now: a partial that could not be moved is still resumable.
                PartialDownloadFingerprint.remove(from: savedAs)
                return TransferExecutionResult(
                    localHash: staged.localHash,
                    verification: verification ?? .toolUnavailable,
                    progress: gate.latest,
                    savedAs: savedAs,
                    note: note
                )
            }
        }
    }

    nonisolated private static func createFolder(_ folder: URL) throws {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw TransferFolderError(folder: folder.lastPathComponent, underlying: error)
        }
    }

    /// Clears out what cannot be part of the folder: a file from a run that
    /// found one at this remote path, and files that were cut off half-way.
    nonisolated private static func prepareFolderStaging(_ staging: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: staging.path) else { return }
        guard isFolder(staging) else {
            try fileManager.removeItem(at: staging)
            return
        }
        let items = fileManager.enumerator(at: staging, includingPropertiesForKeys: nil)
        while let item = items?.nextObject() as? URL {
            guard temporaryID(in: item.lastPathComponent) != nil, !isFolder(item) else { continue }
            try fileManager.removeItem(at: item)
        }
    }

    /// Moves a finished download into place and returns where it is now. A
    /// name that was taken meanwhile, for example by a download from another
    /// server, gives way to the next free one.
    nonisolated private static func publish(_ staged: URL, to destination: URL, overwrite: Bool) throws -> URL {
        if overwrite {
            try SFTPClient.publishStagedDownload(temporaryLocalURL: staged, localURL: destination, overwrite: true)
            return destination
        }
        var target = destination
        for index in 1..<1_000 {
            do {
                try SFTPClient.publishStagedDownload(temporaryLocalURL: staged, localURL: target, overwrite: false)
                return target
            } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
                target = URL(fileURLWithPath: numberedPath(destination.path, index))
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// nil when the check could not run, for example because it took too long.
    /// The caller then keeps a new file as unverified. Where an existing file
    /// would be replaced, the error is thrown instead.
    nonisolated private static func checkDownload(
        _ staged: StagedTransferDownload,
        remotePath: String,
        backend: any TransferBackend,
        overwrite: Bool
    ) async throws -> IntegrityVerifier.Outcome? {
        do {
            return try await backend.verify(remotePath: remotePath, expectedLocalHex: staged.localHash)
        } catch {
            try Task.checkCancellation()
            if overwrite || error is CancellationError { throw error }
            return nil
        }
    }

    private func reloadPersistedRecords() {
        let descriptor = FetchDescriptor<TransferRecord>(
            predicate: #Predicate { $0.serverID == serverID }
        )
        guard let records = try? modelContext.fetch(descriptor) else { return }
        var hasMoved = false
        for record in records {
            hasMoved = moveToCurrentContainer(record) || hasMoved
            if memos.hasOverwriteConsent(for: record.id) {
                runMemory[record.id, default: RunMemory()].overwriteConsented = true
            }
        }
        active = records
            .filter { $0.state == .queued || $0.state == .running || $0.state == .retrying || $0.state == .paused || $0.state == .resumable }
            .sorted { $0.createdAt < $1.createdAt }
        for record in active where record.state == .running || record.state == .retrying {
            record.state = pausedState(of: record)
            record.retryCount = 0
        }
        let rejected = active.filter { rejectIfUnsafeDestination($0) || rejectIfNeverStaged($0) }
        if !rejected.isEmpty {
            active.removeAll { $0.state == .failed }
            rejected.forEach(cleanupDownloadTempIfNeeded)
        }
        if hasMoved || !rejected.isEmpty {
            save()
        }
        recent = records
            .filter { $0.state != .queued && $0.state != .running && $0.state != .retrying && $0.state != .paused && $0.state != .resumable }
            .sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
        pruneRecent()
        updateLivenessCount()
    }

    /// Saved paths can still name the container of an earlier installation.
    /// Returns true when it changed the record.
    private func moveToCurrentContainer(_ record: TransferRecord) -> Bool {
        let localPath = AppContainerPath.current(record.localPath)
        // The temporary path of an upload is on the server.
        let temporaryPath = record.kind == .download
            ? record.temporaryPath.map { AppContainerPath.current($0) }
            : record.temporaryPath
        guard localPath != record.localPath || temporaryPath != record.temporaryPath else { return false }
        record.localPath = localPath
        record.temporaryPath = temporaryPath
        return true
    }

    /// Fails an upload whose file was not completely copied when the app
    /// closed; the permission to read the original ended with it.
    private func rejectIfNeverStaged(_ record: TransferRecord) -> Bool {
        guard record.kind == .upload,
              record.localPath.hasPrefix(uploadStagingRoot().path + "/"),
              !FileManager.default.fileExists(atPath: record.localPath)
        else { return false }
        finish(
            record,
            state: .failed,
            reason: "Termex closed before the file was ready to upload. Choose the file again."
        )
        return true
    }

    /// Deletes partial downloads and folder stagings that nothing can continue
    /// any more, such as those of a deleted server. Call it only while no other
    /// engine runs.
    func removeAbandonedPartialDownloads() {
        guard let records = try? modelContext.fetch(FetchDescriptor<TransferRecord>()) else { return }
        // Matched by the id in the file name: the path in a record can still
        // name the app container of an earlier installation.
        let neededIDs = Set(records.filter(Self.mayNeedPartial).map(\.id))
        memos.keepOverwriteConsents(of: Set(records.map(\.id)))
        var abandoned: [URL] = []
        // Nothing is staged in the present downloads folder, so all of it is the user's.
        for root in downloadRoots.dropFirst() + [downloadStagingRoot] {
            let items = (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey]
            )) ?? []
            abandoned += items.filter { item in
                let name = item.lastPathComponent
                guard let id = Self.temporaryID(in: name) else { return false }
                guard neededIDs.contains(id) else { return true }
                // Earlier versions staged a folder under a new name in every
                // run and never continued it.
                let isFolder = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                return isFolder && name != Self.localTemporaryName(for: id)
            }
        }
        guard !abandoned.isEmpty else { return }
        Task.detached(priority: .utility) { [abandoned] in
            for item in abandoned {
                try? FileManager.default.removeItem(at: item)
            }
        }
    }

    nonisolated private static func mayNeedPartial(_ record: TransferRecord) -> Bool {
        switch record.state {
        case .queued, .running, .paused, .resumable, .retrying:
            return true
        case .failed:
            return record.isResumable
        case .completedVerified, .completedUnverified, .cancelled:
            return false
        }
    }

    private func updateLivenessCount() {
        livenessGuard.activeTransferCount = active.filter { $0.state == .queued || $0.state == .running || $0.state == .retrying }.count
    }

    /// Saves once, without retrying. A failure is logged and returned so
    /// callers that persist a final state can avoid reporting it as stored.
    @discardableResult
    private func save() -> Bool {
        do {
            try saveContext(modelContext)
            return true
        } catch {
            Log.general.error("Failed to save transfer records: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }

    func testTearDown() {
        backgroundRetryWorkItem?.cancel()
        backgroundRetryWorkItem = nil
        activeTransferTask?.cancel()
        activeTransferTask = nil
        workerTask?.cancel()
        workerTask = nil
        workerID = nil
        stoppingWorker = nil
        startsWhenStaged = false
        uploadStagings.values.forEach { $0.cancel() }
        uploadStagings = [:]
        backend = nil
        runMemory = [:]
        active = []
        recent = []
        livenessGuard.cancelAllActive = {}
        livenessGuard.pauseAllActive = {}
    }

    private func fileSize(_ url: URL) -> Int64 {
        guard let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber else {
            return 0
        }
        return size.int64Value
    }

    /// Where the copy of a chosen file will be. The record names it from the
    /// start, so that start-up maintenance leaves the folder alone.
    private func uploadStagingURL(for source: URL) -> URL {
        uploadStagingRoot()
            .appendingPathComponent(serverID, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(source.lastPathComponent)
    }

    /// Copies the chosen file in the background: it can be large, on a slow
    /// drive or still in the cloud.
    private func stageUpload(_ record: TransferRecord, from source: URL) {
        let root = uploadStagingRoot()
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        excludeFromBackup(root)

        // Kept until the copy has ended; without it the file cannot be read.
        let accessing = source.startAccessingSecurityScopedResource()
        record.bytesTotal = fileSize(source)
        let id = record.id
        let staged = URL(fileURLWithPath: record.localPath)
        let previous = lastUploadStaging
        let staging = Task.detached(priority: .userInitiated) {
            defer {
                if accessing {
                    source.stopAccessingSecurityScopedResource()
                }
            }
            // One at a time, in the order of the queue.
            _ = await previous?.result
            try Task.checkCancellation()
            try await UploadStaging.copy(source, to: staged)
        }
        lastUploadStaging = staging
        uploadStagings[id] = staging
        Task { [weak self] in
            let result = await staging.result
            self?.uploadStagingEnded(id: id, staged: staged, result: result)
        }
    }

    private func uploadStagingEnded(id: UUID, staged: URL, result: Result<Void, any Error>) {
        uploadStagings[id] = nil
        guard let record = active.first(where: { $0.id == id }) else {
            // Cancelled meanwhile. One that failed because its server changed can still be retried.
            if !recent.contains(where: { $0.id == id && $0.state == .failed }) {
                try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
            }
            return
        }
        switch result {
        case .success:
            record.bytesTotal = fileSize(staged)
        case .failure(let error):
            finish(record, state: .failed, reason: error.localizedDescription)
            moveToRecentIfFinal(record)
        }
        save()
        if startsWhenStaged {
            startQueuedTransfers()
        }
    }

    nonisolated private static let temporaryPrefix = ".termex-tmp-"

    nonisolated private static func localTemporaryName(for id: UUID) -> String {
        temporaryPrefix + id.uuidString
    }

    /// The identifier in the name of a temporary file, or nil for any other name.
    nonisolated private static func temporaryID(in name: String) -> UUID? {
        guard name.hasPrefix(temporaryPrefix) else { return nil }
        return UUID(uuidString: String(name.dropFirst(temporaryPrefix.count).prefix(36)))
    }

    private func stableRemoteTemporaryPath(for remotePath: String, id: UUID) -> String {
        let filename = remotePath.split(separator: "/").last.map(String.init) ?? "upload"
        let tmpName = "\(Self.temporaryPrefix)\(id.uuidString)-\(filename)"
        guard let slash = remotePath.lastIndex(of: "/") else {
            return tmpName
        }
        let directory = String(remotePath[..<slash])
        if directory.isEmpty {
            return "/\(tmpName)"
        }
        return "\(directory)/\(tmpName)"
    }

    /// The same for every run of a record. Earlier versions put the partial
    /// file beside the destination; one that is still there is continued.
    private func localTemporaryPath(for record: TransferRecord) -> String {
        if let earlier = record.temporaryPath, earlier != record.localPath,
           FileManager.default.fileExists(atPath: earlier) {
            return earlier
        }
        return downloadStagingRoot.appendingPathComponent(Self.localTemporaryName(for: record.id)).path
    }

    private func uploadStagingRoot() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("UploadStaging", isDirectory: true)
    }

    /// Staged files can be large, and the originals are elsewhere.
    private func excludeFromBackup(_ folder: URL) {
        var root = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
    }

    private func cleanupTemporaryArtifactsIfNeeded(_ record: TransferRecord) {
        cleanupStagedUploadIfNeeded(record)
        cleanupDownloadTempIfNeeded(record)
        cleanupRemoteTemporaryIfNeeded(record)
    }

    /// Cancelled or terminally-failed uploads leave a `.termex-tmp-*` file on
    /// the server.
    private func cleanupRemoteTemporaryIfNeeded(_ record: TransferRecord) {
        guard !record.isResumable, record.state == .cancelled || record.state == .failed else { return }
        removeRemoteTemporary(of: record)
    }

    /// Notes the unfinished file, so that it is not forgotten when the server
    /// cannot be reached now. A worker removes it at the end of its queue,
    /// when the upload has let go of it.
    private func removeRemoteTemporary(of record: TransferRecord) {
        guard record.kind == .upload, let temporaryPath = record.temporaryPath else { return }
        memos.addRemoteLeftover(temporaryPath, on: serverKey)
        if workerTask == nil, !isQueueRunning {
            cleanUpRemoteLeftovers(thenClose: nil)
        }
    }

    /// Removes the noted files from the server and only then closes `finished`,
    /// the connection of a queue that has ended. Without that connection it
    /// opens one of its own. What could not be removed is tried again the next
    /// time that this server is used.
    private func cleanUpRemoteLeftovers(thenClose finished: (any TransferBackend)?) {
        let server = serverKey
        guard !memos.remoteLeftovers(on: server).isEmpty else {
            if let finished {
                Task { await finished.close() }
            }
            return
        }
        let cleaner: any TransferBackend
        if let finished {
            cleaner = finished
        } else {
            // Without a login, as while the server is disconnected, it cannot work.
            if case .none = auth { return }
            cleaner = makeBackend()
        }
        let earlier = remoteCleanup
        let cleanup = Task { [memos] in
            await earlier?.value
            for path in memos.remoteLeftovers(on: server) {
                // An upload that uses the file again has struck it off the list.
                guard memos.remoteLeftovers(on: server).contains(path) else { continue }
                guard await cleaner.removeLeftover(path) else { break }
                memos.removeRemoteLeftover(path, on: server)
            }
        }
        remoteCleanup = cleanup
        Task {
            // A server that never answers must not keep the connection open.
            let limit = Task {
                try await Task.sleep(nanoseconds: 10_000_000_000)
                cleanup.cancel()
            }
            await cleanup.value
            limit.cancel()
            await cleaner.close()
        }
    }

    /// Deletes the record and what it left on this device.
    private func discard(_ record: TransferRecord) {
        cleanupStagedUploadStorage(record)
        removePartialDownload(record)
        runMemory[record.id] = nil
        memos.forgetOverwriteConsent(for: record.id)
        modelContext.delete(record)
    }

    private func cleanupStagedUploadIfNeeded(_ record: TransferRecord) {
        guard record.kind == .upload else { return }
        guard record.state == .completedVerified
            || record.state == .completedUnverified
            || record.state == .cancelled
        else { return }
        guard record.localPath != currentUploadPath else { return }
        cleanupStagedUploadStorage(record)
    }

    private func cleanupStagedUploadStorage(_ record: TransferRecord) {
        guard record.kind == .upload else { return }
        guard record.localPath != currentUploadPath else { return }
        let url = URL(fileURLWithPath: record.localPath)
        guard url.path.hasPrefix(uploadStagingRoot().path) else { return }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private func cleanupDownloadTempIfNeeded(_ record: TransferRecord) {
        guard record.state == .failed || record.state == .cancelled, !record.isResumable else { return }
        removePartialDownload(record)
    }

    private func removePartialDownload(_ record: TransferRecord) {
        guard record.kind == .download else { return }
        guard let temporaryPath = record.temporaryPath else { return }
        guard temporaryPath != record.localPath else { return }
        let partial = URL(fileURLWithPath: temporaryPath)
        if Self.isFolder(partial) {
            // Many files take a while to delete. Under another name the folder
            // is out of the way of a retry, and start-up clears it if need be.
            let discarded = partial.deletingLastPathComponent()
                .appendingPathComponent(Self.localTemporaryName(for: UUID()))
            if (try? FileManager.default.moveItem(at: partial, to: discarded)) != nil {
                Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: discarded)
                }
                return
            }
        }
        try? FileManager.default.removeItem(at: partial)
    }

    private func join(_ directory: String, _ name: String) -> String {
        if directory.hasSuffix("/") {
            return directory + name
        }
        return directory + "/" + name
    }

    private func renamedUploadPath(_ original: String, backend: any TransferBackend) async throws -> String {
        let url = URL(fileURLWithPath: original)
        let parent = url.deletingLastPathComponent().path
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        for index in 1..<1_000 {
            let suffix = ext.isEmpty ? "" : ".\(ext)"
            let candidate = "\(parent)/\(base) (\(index))\(suffix)"
            if try await remotePathIsAvailable(candidate, backend: backend) {
                return candidate
            }
        }
        return original + ".\(UUID().uuidString.prefix(6))"
    }

    private func renamedDownloadPath(_ original: String) -> String {
        for index in 1..<1_000 {
            let candidate = Self.numberedPath(original, index)
            if localPathIsAvailable(candidate) {
                return candidate
            }
        }
        return original + ".\(UUID().uuidString.prefix(6))"
    }

    nonisolated private static func numberedPath(_ original: String, _ index: Int) -> String {
        let url = URL(fileURLWithPath: original)
        let parent = url.deletingLastPathComponent().path
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        return "\(parent)/\(base) (\(index))" + (ext.isEmpty ? "" : ".\(ext)")
    }

    private func remotePathIsAvailable(_ candidate: String, backend: any TransferBackend) async throws -> Bool {
        guard !active.contains(where: { $0.remotePath == candidate }) else { return false }
        return try await !backend.remoteExists(candidate)
    }

    private func localPathIsAvailable(_ candidate: String) -> Bool {
        !FileManager.default.fileExists(atPath: candidate)
            && !active.contains(where: { $0.localPath == candidate })
    }
}

private final class LiveTransferBackend: TransferBackend, @unchecked Sendable {
    private let host: SSHHost
    private let auth: SSHAuthentication
    private let proxyHops: [SSHProxyHop]
    private let forwardAgent: Bool
    private let agentProvider: AgentIdentityProvider?
    private let keepAliveInterval: TimeInterval?
    private let client: SSHClient
    // A3a: previously `private var session: SFTPSession?` lazy-init'd in
    // `sftpSession()` without synchronization — concurrent callers (Transfers
    // sheet + Files browser racing on the same SSHClient) could both observe
    // nil, both open SFTP, and leak one of the two sessions. The gate
    // serializes the lazy open via in-flight Task tracking; verified by
    // `SFTPSessionGateTests.testGateInvokesOpenerExactlyOnceUnderConcurrentCallers`.
    private let sessionGate = SFTPSessionGate()

    init(
        host: SSHHost,
        auth: SSHAuthentication,
        proxyHops: [SSHProxyHop] = [],
        forwardAgent: Bool = false,
        agentProvider: AgentIdentityProvider? = nil,
        keepAliveInterval: TimeInterval? = nil,
        client: SSHClient = .shared
    ) {
        self.host = host
        self.auth = auth
        self.proxyHops = proxyHops
        self.forwardAgent = forwardAgent
        self.agentProvider = agentProvider
        self.keepAliveInterval = keepAliveInterval
        self.client = client
    }

    func homeDirectory() async throws -> String {
        try await sftp().realpath(".")
    }

    func remoteExists(_ path: String) async throws -> Bool {
        do {
            let client = try await sftp()
            _ = try await client.stat(path: path)
            return true
        } catch SFTPError.noSuchFile {
            return false
        }
    }

    func remoteIsDirectory(_ path: String) async throws -> Bool {
        let attrs = try await sftp().stat(path: path)
        guard let permissions = attrs.permissions else { return false }
        return (permissions & 0o170000) == 0o040000
    }

    func remoteFileSize(_ path: String) async throws -> UInt64? {
        try await remoteFileMetadata(path)?.size
    }

    func remoteFileMetadata(_ path: String) async throws -> RemoteFileMetadata? {
        do {
            let attributes = try await sftp().stat(path: path)
            guard let size = attributes.size else { return nil }
            return RemoteFileMetadata(size: size, modifiedTime: attributes.mtime)
        } catch SFTPError.noSuchFile {
            return nil
        }
    }

    func replacementPath(for path: String) async throws -> String {
        try await sftpSession().replacementTarget(for: path).path
    }

    func uploadFile(
        local: URL,
        remoteFinal: String,
        temporaryRemote: String,
        resumeOffset: UInt64,
        overwrite: Bool,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> UploadTransferResult {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: local.path, isDirectory: &isDirectory), isDirectory.boolValue {
            let hash = try await sftp().uploadDirectory(localURL: local, remotePath: remoteFinal, overwrite: overwrite) { update in
                progress(update.bytesTransferred, update.bytesTotal)
            }
            return UploadTransferResult(localHash: hash, verification: .toolUnavailable)
        }

        let session = try await sftpSession()
        let sftpClient = SFTPClient(session: session)
        let total = UInt64((try? FileManager.default.attributesOfItem(atPath: local.path)[.size] as? NSNumber)?.uint64Value ?? 0)

        // SSHCore's windowed pipeline (cancellation-safe cleanup included);
        // rename is deferred until after integrity verification.
        let hash = try await sftpClient.uploadResumable(
            localURL: local,
            remotePath: remoteFinal,
            temporaryRemotePath: temporaryRemote,
            resumeOffset: resumeOffset,
            renameToFinal: false,
            // Only for the mode of the unfinished file: a private file must not
            // be readable by others while its replacement is on the way.
            overwrite: overwrite
        ) { update in
            progress(update.bytesTransferred, update.bytesTotal)
        }

        // "Could not verify" (timeout, dropped exec channel) is not
        // "verified mismatch": all bytes are on the server and the
        // temp-then-rename pattern guarantees no torn destination, so
        // finish as unverified instead of failing a completed upload.
        let verification: IntegrityVerifier.Outcome
        do {
            verification = try await integrityVerifier.verify(
                remotePath: temporaryRemote,
                expectedLocalHex: hash,
                expectedSizeBytes: total
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            verification = .toolUnavailable
        }
        switch verification {
        case .verified, .toolUnavailable:
            try await session.moveIntoPlace(oldPath: temporaryRemote, newPath: remoteFinal, replacing: overwrite)
        case .mismatch(let local, let remote):
            throw TransferIntegrityMismatch(local: local, remote: remote)
        }
        progress(total, total)
        return UploadTransferResult(localHash: hash, verification: verification)
    }

    func downloadFile(
        remote: String,
        localFinal: URL,
        temporaryLocal: URL,
        resumeOffset: UInt64,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> String {
        if try await remoteIsDirectory(remote) {
            return try await sftp().downloadDirectory(remotePath: remote, localURL: localFinal) { update in
                progress(update.bytesTransferred, update.bytesTotal)
            }
        }

        let session = try await sftpSession()
        let sftpClient = SFTPClient(session: session)
        // SSHCore re-checks the fingerprint against the opened file, closing
        // the window between the engine's STAT and the OPEN.
        let fingerprint = PartialDownloadFingerprint.read(at: temporaryLocal).flatMap { metadata in
            metadata.modifiedTime.map { SFTPResumeFingerprint(size: metadata.size, modifiedTime: $0) }
        }
        return try await sftpClient.downloadResumable(
            remotePath: remote,
            localURL: localFinal,
            temporaryLocalURL: temporaryLocal,
            resumeOffset: fingerprint == nil ? 0 : resumeOffset,
            resumeFingerprint: fingerprint,
            progress: { update in
                progress(update.bytesTransferred, update.bytesTotal)
            },
            onOpened: { opened in
                PartialDownloadFingerprint.tag(temporaryLocal, size: opened.size, modifiedTime: opened.mtime)
            }
        )
    }

    func stageDownloadFile(
        remote: String,
        temporaryLocal: URL,
        resumeOffset: UInt64,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> StagedTransferDownload {
        let sftpClient = SFTPClient(session: try await sftpSession())
        let fingerprint = PartialDownloadFingerprint.read(at: temporaryLocal).flatMap { metadata in
            metadata.modifiedTime.map { SFTPResumeFingerprint(size: metadata.size, modifiedTime: $0) }
        }
        let staged = try await sftpClient.stageResumableDownload(
            remotePath: remote,
            temporaryLocalURL: temporaryLocal,
            resumeOffset: fingerprint == nil ? 0 : resumeOffset,
            resumeFingerprint: fingerprint,
            progress: { update in progress(update.bytesTransferred, update.bytesTotal) },
            onOpened: { opened in
                PartialDownloadFingerprint.tag(temporaryLocal, size: opened.size, modifiedTime: opened.mtime)
            }
        )
        return StagedTransferDownload(localHash: staged.sha256, resumedOffset: staged.resumedOffset)
    }

    func downloadDirectory(
        remote: String,
        local: URL,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> String {
        try await sftp().downloadDirectory(remotePath: remote, localURL: local) { update in
            progress(update.bytesTransferred, update.bytesTotal)
        }
    }

    func verify(remotePath: String, expectedLocalHex: String) async throws -> IntegrityVerifier.Outcome {
        let sizeBytes = try? await sftp().stat(path: remotePath).size
        return try await integrityVerifier.verify(
            remotePath: remotePath,
            expectedLocalHex: expectedLocalHex,
            expectedSizeBytes: sizeBytes ?? nil
        )
    }

    func canVerify(remotePath: String) async throws -> Bool {
        try await integrityVerifier.canVerify(remotePath: remotePath)
    }

    private var integrityVerifier: IntegrityVerifier {
        IntegrityVerifier(
            commandExecutor: SSHRemoteCommandExecutor(
                client: client,
                host: host,
                auth: auth,
                proxyHops: proxyHops,
                forwardAgent: forwardAgent,
                agentProvider: agentProvider,
                keepAliveInterval: keepAliveInterval
            )
        )
    }

    func removeRemoteTemporary(_ path: String) async {
        _ = await removeLeftover(path)
    }

    func removeLeftover(_ path: String) async -> Bool {
        do {
            try await sftpSession().remove(path: path)
            return true
        } catch SFTPError.noSuchFile, SFTPError.permissionDenied, SFTPError.serverFailure, SFTPError.operationUnsupported {
            // The file is gone, or the server refuses for good.
            return true
        } catch {
            return false
        }
    }

    func close() async {
        await sessionGate.close()
    }

    private func sftp() async throws -> SFTPClient {
        SFTPClient(session: try await sftpSession())
    }

    private func sftpSession() async throws -> SFTPSession {
        try await sessionGate.open(using: { [client, host, auth, proxyHops, forwardAgent, agentProvider, keepAliveInterval] in
            try await client.openSFTP(
                on: host,
                auth: auth,
                proxyHops: proxyHops,
                forwardAgent: forwardAgent,
                agentProvider: agentProvider,
                keepAliveInterval: keepAliveInterval
            )
        })
    }

}

struct TransferIntegrityMismatch: Error {
    let local: String
    let remote: String
}
