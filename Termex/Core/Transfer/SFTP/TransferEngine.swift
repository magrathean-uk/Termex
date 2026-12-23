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
    func close() async
}

extension TransferBackend {
    func replacementPath(for path: String) async throws -> String { path }
    func removeRemoteTemporary(_ path: String) async {}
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

private enum DownloadVerificationError: Error, CustomStringConvertible {
    case unavailableForOverwrite

    var description: String {
        "The existing file was kept because the download could not be verified."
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
    var isWorkerRunning: Bool { workerTask != nil }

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
    private let downloadRoots: [URL]
    private var backend: (any TransferBackend)?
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
    private var backgroundRetryWorkItem: DispatchWorkItem?
    private var isShutDown = false

    /// What the engine remembers about a record between its runs. In memory
    /// only: after a relaunch the overwrite question is asked once more.
    private struct RunMemory {
        /// The user chose Overwrite for this record's target.
        var overwriteConsented = false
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
        livenessGuard.cancelAllActive = { [weak self] in
            self?.cancelAll()
        }
        livenessGuard.pauseAllActive = { [weak self] in
            self?.pauseForBackgroundExpiration()
        }
        // The folder of an earlier version has no such mark yet.
        excludeUploadStagingFromBackup()
        reloadPersistedRecords()
        if autoStart, active.contains(where: { $0.state == .queued || $0.state == .retrying }) {
            startQueuedTransfers()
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
        guard active.isEmpty else { return }
        self.host = host
        self.auth = auth
        self.proxyHops = proxyHops
        self.forwardAgent = forwardAgent
        self.agentProvider = agentProvider
        self.keepAliveInterval = keepAliveInterval
    }

    func enqueueUpload(localFiles: [URL], to remoteDir: String, batchID: UUID = UUID()) {
        guard !isShutDown else { return }
        let batchSize = localFiles.count
        for local in localFiles {
            let record: TransferRecord
            do {
                let staged = try stageUploadFile(local)
                record = TransferRecord(
                    serverID: serverID,
                    kind: .upload,
                    localPath: staged.path,
                    remotePath: join(remoteDir, local.lastPathComponent),
                    bytesTotal: fileSize(staged)
                )
            } catch {
                record = TransferRecord(
                    serverID: serverID,
                    kind: .upload,
                    localPath: local.path,
                    remotePath: join(remoteDir, local.lastPathComponent),
                    bytesTotal: fileSize(local)
                )
                record.state = .failed
                record.failureReason = String(describing: error)
                record.finishedAt = .now
            }
            enqueue(record, batchID: batchID, batchSize: batchSize)
            moveToRecentIfFinal(record)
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
        guard workerTask == nil, !isShutDown else { return }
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
        record.state = record.isResumable ? .resumable : .queued
        record.failureReason = nil
        record.finishedAt = nil
        record.bytesTransferred = record.isResumable ? record.resumeOffset : 0
        record.retryCount = 0
        // Ask again: when Overwrite failed, the user may prefer to keep both.
        runMemory[record.id]?.overwriteConsented = false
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
            record.state = record.isResumable ? .resumable : .queued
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
        cancelAll()
    }

    func waitUntilStopped() async {
        await stoppingWorker?.value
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
        while !Task.isCancelled,
            let next = active.first(where: { $0.state == .queued || $0.state == .retrying }) {
            await runOne(next)
        }
        if workerID == id {
            workerTask = nil
            workerID = nil
        }
        updateLivenessCount()
        // A newer worker waits for this one, so the backend is still ours.
        // Closing it is not awaited: a close that never completes must not
        // hold that newer worker (SSHCore bounds the transfer's own cleanup).
        let finishedBackend = backend
        backend = nil
        Task { await finishedBackend?.close() }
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
                    decision = await overwritePolicy.resolve(
                        path: record.kind == .upload ? record.remotePath : record.localPath,
                        batchID: record.batchID,
                        batchSize: record.batchSize,
                        reusesStickyRename: !memory.passedOverwriteCheck
                    )
                }
                // The prompt can outlive the record: Cancel All, background
                // expiry, or cancelling its row in Transfers while it waits.
                try ensureStillWanted(record)
                switch decision {
                case .overwrite:
                    overwriteConsented = true
                    runMemory[record.id, default: RunMemory()].overwriteConsented = true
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
            switch execution.verification {
            case .verified:
                finish(record, state: .completedVerified)
            case .mismatch(let local, let remote):
                record.sha256Local = local
                record.sha256Remote = remote
                finish(record, state: .failed, reason: "integrityMismatch")
            case .toolUnavailable:
                finish(record, state: .completedUnverified)
            }
        } catch let error where record.state != .cancelled && (error is CancellationError || Task.isCancelled) {
            // Paused, whatever the interrupted transport threw (Cancel All and
            // a row cancel mark the record cancelled first). The pause already
            // queued the record and a background retry may have re-armed it
            // while this worker unwound, so keep its state; note the progress.
            noteProgressForResume(record)
            if record.state == .running {
                record.state = record.isResumable ? .resumable : .queued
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

    /// The same folder TerminalScreen.downloadsDirectory and the file
    /// browser's default destination resolve to; keep them in step.
    nonisolated static var defaultDownloadRoots: [URL] {
        [FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory]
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
            let temporaryLocal = URL(fileURLWithPath: record.temporaryPath ?? stableLocalTemporaryPath(for: record.localPath, id: record.id))
            record.temporaryPath = temporaryLocal.path
            var resumeOffset = downloadResumeOffset(for: record, temporaryLocal: temporaryLocal)
            if !isDirectoryDownload {
                resumeOffset = try await checkedDownloadResumeOffset(
                    resumeOffset,
                    for: record,
                    temporaryLocal: temporaryLocal,
                    backend: backend
                )
            }
            let localFinal = URL(fileURLWithPath: record.localPath)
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
                    let stagingDirectory = temporaryLocal.appendingPathExtension(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: stagingDirectory) }
                    let hash = try await backend.downloadDirectory(remote: remotePath, local: stagingDirectory, progress: progress)
                    try Task.checkCancellation()
                    try SFTPClient.publishStagedDownload(
                        temporaryLocalURL: stagingDirectory, localURL: localFinal, overwrite: false
                    )
                    return TransferExecutionResult(localHash: hash, verification: .toolUnavailable, progress: gate.latest)
                }

                var staged = try await backend.stageDownloadFile(
                    remote: remotePath, temporaryLocal: temporaryLocal,
                    resumeOffset: resumeOffset, progress: progress
                )
                var verification = try await TransferEngine.checkDownload(
                    staged, remotePath: remotePath, backend: backend, overwrite: overwrite
                )
                if verification == .toolUnavailable && staged.resumedOffset > 0 && !overwrite {
                    staged = try await backend.stageDownloadFile(
                        remote: remotePath, temporaryLocal: temporaryLocal,
                        resumeOffset: 0, progress: progress
                    )
                    verification = try await TransferEngine.checkDownload(
                        staged, remotePath: remotePath, backend: backend, overwrite: overwrite
                    )
                }
                switch verification {
                case .verified?, nil:
                    break
                case .mismatch(let local, let remote)?:
                    throw TransferIntegrityMismatch(local: local, remote: remote)
                case .toolUnavailable?:
                    guard !overwrite else { throw DownloadVerificationError.unavailableForOverwrite }
                }
                try Task.checkCancellation()
                try SFTPClient.publishStagedDownload(
                    temporaryLocalURL: temporaryLocal, localURL: localFinal, overwrite: overwrite
                )
                // Only now: a partial that could not be moved is still resumable.
                PartialDownloadFingerprint.remove(from: localFinal)
                return TransferExecutionResult(
                    localHash: staged.localHash,
                    verification: verification ?? .toolUnavailable,
                    progress: gate.latest
                )
            }
        }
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
        active = records
            .filter { $0.state == .queued || $0.state == .running || $0.state == .retrying || $0.state == .paused || $0.state == .resumable }
            .sorted { $0.createdAt < $1.createdAt }
        for record in active where record.state == .running || record.state == .retrying {
            record.state = record.isResumable ? .resumable : .queued
            record.retryCount = 0
        }
        let unsafeRecords = active.filter { rejectIfUnsafeDestination($0) }
        if !unsafeRecords.isEmpty {
            active.removeAll { $0.state == .failed }
            unsafeRecords.forEach(cleanupDownloadTempIfNeeded)
            save()
        }
        recent = records
            .filter { $0.state != .queued && $0.state != .running && $0.state != .retrying && $0.state != .paused && $0.state != .resumable }
            .sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
        pruneRecent()
        updateLivenessCount()
    }

    /// Deletes partial downloads and folder stagings that nothing can continue
    /// any more, such as those of a deleted server. Call it only while no other
    /// engine runs.
    func removeAbandonedPartialDownloads() {
        guard let records = try? modelContext.fetch(FetchDescriptor<TransferRecord>()) else { return }
        // Matched by the id in the file name: the path in a record can still
        // name the app container of an earlier installation.
        let neededIDs = Set(records.filter(Self.mayNeedPartial).map(\.id))
        let prefix = Self.temporaryPrefix
        var abandoned: [URL] = []
        for root in downloadRoots {
            let items = (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey]
            )) ?? []
            abandoned += items.filter { item in
                let name = item.lastPathComponent
                guard name.hasPrefix(prefix),
                      let id = UUID(uuidString: String(name.dropFirst(prefix.count).prefix(36)))
                else { return false }
                // A folder is staged anew on every run, never continued.
                let isFolder = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                return isFolder || !neededIDs.contains(id)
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

    private func stageUploadFile(_ source: URL) throws -> URL {
        let accessing = source.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                source.stopAccessingSecurityScopedResource()
            }
        }

        let directory = uploadStagingRoot()
            .appendingPathComponent(serverID, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        excludeUploadStagingFromBackup()
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    nonisolated private static let temporaryPrefix = ".termex-tmp-"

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

    private func stableLocalTemporaryPath(for localPath: String, id: UUID) -> String {
        let url = URL(fileURLWithPath: localPath)
        return url.deletingLastPathComponent()
            .appendingPathComponent("\(Self.temporaryPrefix)\(id.uuidString)-\(url.lastPathComponent)")
            .path
    }

    private func uploadStagingRoot() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("UploadStaging", isDirectory: true)
    }

    /// The staged copies can be large and the user still has the originals.
    private func excludeUploadStagingFromBackup() {
        var root = uploadStagingRoot()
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
    /// the server. A failure is cleaned up only while its backend is still
    /// around; a cancelled transfer can have been paused, with no backend.
    private func cleanupRemoteTemporaryIfNeeded(_ record: TransferRecord) {
        guard !record.isResumable,
              record.state == .cancelled || (record.state == .failed && backend != nil)
        else { return }
        removeRemoteTemporary(of: record)
    }

    /// Best effort, over the live backend or else over one of its own.
    private func removeRemoteTemporary(of record: TransferRecord) {
        guard record.kind == .upload, let temporaryPath = record.temporaryPath else { return }
        if let backend {
            Task { await backend.removeRemoteTemporary(temporaryPath) }
            return
        }
        // Without a login, as while the server is disconnected, it cannot work.
        if case .none = auth { return }
        let ownBackend = makeBackend()
        Task {
            await ownBackend.removeRemoteTemporary(temporaryPath)
            await ownBackend.close()
        }
    }

    /// Deletes the record and what it left on this device.
    private func discard(_ record: TransferRecord) {
        cleanupStagedUploadStorage(record)
        removePartialDownload(record)
        runMemory[record.id] = nil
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
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: temporaryPath))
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
        let url = URL(fileURLWithPath: original)
        let parent = url.deletingLastPathComponent().path
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        for index in 1..<1_000 {
            let suffix = ext.isEmpty ? "" : ".\(ext)"
            let candidate = "\(parent)/\(base) (\(index))\(suffix)"
            if localPathIsAvailable(candidate) {
                return candidate
            }
        }
        return original + ".\(UUID().uuidString.prefix(6))"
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

        let verifier = IntegrityVerifier(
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
        // "Could not verify" (timeout, dropped exec channel) is not
        // "verified mismatch": all bytes are on the server and the
        // temp-then-rename pattern guarantees no torn destination, so
        // finish as unverified instead of failing a completed upload.
        let verification: IntegrityVerifier.Outcome
        do {
            verification = try await verifier.verify(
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
        let verifier = IntegrityVerifier(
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
        let sizeBytes = try? await sftp().stat(path: remotePath).size
        return try await verifier.verify(
            remotePath: remotePath,
            expectedLocalHex: expectedLocalHex,
            expectedSizeBytes: sizeBytes ?? nil
        )
    }

    func removeRemoteTemporary(_ path: String) async {
        guard let session = try? await sftpSession() else { return }
        try? await session.remove(path: path)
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
