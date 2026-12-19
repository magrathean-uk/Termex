import Foundation
import os
import AgentKit
import Crypto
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
    func removeRemoteTemporary(_ path: String) async
    func close() async
}

extension TransferBackend {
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
}

/// Display emission is time-based only (about four updates a second); the
/// byte-based checkpoint rule is independent and unchanged.
final class TransferProgressEmissionGate: @unchecked Sendable {
    struct Decision: Equatable, Sendable {
        let emit: Bool
        let checkpoint: Bool
    }

    private let minimumInterval: TimeInterval
    private let checkpointInterval: TimeInterval
    private let checkpointBytes: UInt64
    private let lock = NSLock()
    private var lastEmitTime: TimeInterval
    private var lastEmitBytes: UInt64
    private var lastCheckpointTime: TimeInterval
    private var lastCheckpointBytes: UInt64

    init(
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        minimumInterval: TimeInterval = 0.25,
        checkpointInterval: TimeInterval = 2,
        checkpointBytes: UInt64 = 1 * 1024 * 1024
    ) {
        self.minimumInterval = minimumInterval
        self.checkpointInterval = checkpointInterval
        self.checkpointBytes = checkpointBytes
        lastEmitTime = now
        lastEmitBytes = 0
        lastCheckpointTime = now
        lastCheckpointBytes = 0
    }

    func decision(
        transferred: UInt64,
        total: UInt64,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Decision {
        lock.lock()
        defer { lock.unlock() }

        let firstProgress = transferred > 0 && lastEmitBytes == 0
        let reachedEnd = total > 0 && transferred >= total
        let bytesSinceCheckpoint = transferred >= lastCheckpointBytes ? transferred - lastCheckpointBytes : UInt64.max

        let shouldEmit = firstProgress
            || reachedEnd
            || now - lastEmitTime >= minimumInterval
        let shouldCheckpoint = firstProgress
            || reachedEnd
            || bytesSinceCheckpoint >= checkpointBytes
            || now - lastCheckpointTime >= checkpointInterval

        if shouldEmit {
            lastEmitBytes = transferred
            lastEmitTime = now
        }
        if shouldCheckpoint {
            lastCheckpointBytes = transferred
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
    private var backgroundRetryWorkItem: DispatchWorkItem?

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
        overwritePolicy.beginBatch(batchID)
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
        overwritePolicy.beginBatch(batchID)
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
    }

    func cancel(recordID: UUID) {
        guard let record = active.first(where: { $0.id == recordID }) else { return }
        finish(record, state: .cancelled, reason: "userCancelled")
        moveToRecentIfFinal(record)
        // A retried transfer runs as .retrying, so match the record itself.
        if activeTransferRecordID == recordID {
            activeTransferTask?.cancel()
        }
        save()
        updateLivenessCount()
    }

    func retry(_ record: TransferRecord) {
        // Resume on a paused row: re-arm it in place, as the background retry does.
        if record.state == .resumable, active.contains(where: { $0.id == record.id }) {
            record.state = .retrying
            record.failureReason = nil
            record.retryCount += 1
            save()
            startQueuedTransfers()
            return
        }
        guard record.state != .queued,
            record.state != .running,
            record.state != .retrying,
            record.state != .resumable,
            record.state != .paused
        else { return }
        guard !active.contains(where: { $0.id == record.id }) else { return }
        recent.removeAll { $0.id == record.id }
        record.state = record.isResumable ? .resumable : .queued
        record.failureReason = nil
        record.finishedAt = nil
        record.bytesTransferred = record.isResumable ? record.resumeOffset : 0
        record.retryCount += 1
        if record.state == .resumable {
            record.state = .retrying
        }
        active.append(record)
        save()
        startQueuedTransfers()
    }

    func reveal(_ record: TransferRecord) {
        _ = record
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
        for record in resumableRecords {
            record.state = .retrying
            record.failureReason = nil
            record.finishedAt = nil
            record.retryCount += 1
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

        if record.kind == .upload {
            currentUploadPath = record.localPath
        }
        defer {
            currentUploadPath = nil
            cleanupStagedUploadIfNeeded(record)
        }

        let transferBackend = backend ?? backendFactory(TransferBackendContext(
            host: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            keepAliveInterval: keepAliveInterval
        ))
        backend = transferBackend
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
                let promptPath = record.kind == .upload ? record.remotePath : record.localPath
                let decision = await overwritePolicy.resolve(
                    path: promptPath,
                    batchID: record.batchID,
                    batchSize: record.batchSize
                )
                // The prompt can outlive the record: Cancel All, background
                // expiry, or cancelling its row in Transfers while it waits.
                try ensureStillWanted(record)
                switch decision {
                case .overwrite:
                    overwriteConsented = true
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
            if record.bytesTransferred > 0 && record.bytesTransferred < record.bytesTotal {
                record.isResumable = true
                record.resumeOffset = record.bytesTransferred
            }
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
            if Self.isConnectionError(error), record.retryCount < Self.maxConnectionRetries {
                // The cached backend rides a dead SSH session; without a reset
                // every remaining queued record fails instantly on it.
                let deadBackend = backend
                backend = nil
                Task { await deadBackend?.close() }
                record.retryCount += 1
                record.lastErrorAt = .now
                if record.bytesTransferred > 0 && record.bytesTransferred < record.bytesTotal {
                    record.isResumable = true
                    record.resumeOffset = record.bytesTransferred
                }
                record.state = .retrying
                record.failureReason = nil
                save()
                updateLivenessCount()
                let delay = min(pow(2.0, Double(record.retryCount - 1)), 8)
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                return
            }
            finish(record, state: .failed, reason: Self.failureReason(for: error))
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

    private static let maxConnectionRetries = 3

    /// The same folder TerminalScreen.downloadsDirectory and the file
    /// browser's default destination resolve to; keep them in step.
    nonisolated static var defaultDownloadRoots: [URL] {
        [FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory]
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
        return false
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
        guard record.isResumable || record.state == .retrying else { return 0 }
        let remoteSize = try await backend.remoteFileSize(temporaryRemote) ?? 0
        let localSize = UInt64(max(fileSize(URL(fileURLWithPath: record.localPath)), 0))
        let offset = min(remoteSize, localSize)
        record.resumeOffset = Int64(offset)
        record.bytesTransferred = Int64(offset)
        return offset
    }

    private func downloadResumeOffset(for record: TransferRecord, temporaryLocal: URL) -> UInt64 {
        guard record.isResumable || record.state == .retrying else { return 0 }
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

    private func progressUpdater(for record: TransferRecord) -> @Sendable (UInt64, UInt64) -> Void {
        let gate = TransferProgressEmissionGate()
        let recordID = record.id
        let rate = TransferRateEstimator.RateBox()
        return { [weak self, gate, rate] transferred, total in
            let decision = gate.decision(transferred: transferred, total: total)
            guard decision.emit || decision.checkpoint else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let bps = rate.update(bytes: transferred, at: now)
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let record = self.active.first(where: { $0.id == recordID })
                    ?? self.recent.first(where: { $0.id == recordID }) else {
                    return
                }
                // Checkpoint state is always kept exact, independent of display.
                record.resumeOffset = Int64(transferred)
                record.isResumable = transferred > 0 && transferred < total
                if decision.emit || record.bytesTotal != Int64(total) {
                    record.bytesTransferred = Int64(transferred)
                    record.bytesTotal = Int64(total)
                    record.bytesPerSecond = bps
                    record.etaSeconds = rate.eta(bytesTransferred: transferred, bytesTotal: total)
                }
                if decision.checkpoint {
                    self.save()
                }
            }
        }
    }

    private func finish(_ record: TransferRecord, state: TransferRecord.State, reason: String? = nil) {
        record.state = state
        record.failureReason = reason
        record.finishedAt = .now
        if state == .failed {
            record.lastErrorAt = .now
            record.isResumable = record.bytesTransferred > 0 && record.bytesTransferred < record.bytesTotal
            if record.isResumable {
                record.resumeOffset = record.bytesTransferred
            }
        } else if state == .completedVerified || state == .completedUnverified || state == .cancelled {
            record.isResumable = false
        }
    }

    private func moveToRecentIfFinal(_ record: TransferRecord) {
        guard record.state != .queued, record.state != .running, record.state != .retrying else { return }
        active.removeAll { $0.id == record.id }
        recent.removeAll { $0.id == record.id }
        recent.insert(record, at: 0)
        cleanupTemporaryArtifactsIfNeeded(record)
        if recent.count > 50 {
            let evicted = Array(recent.dropFirst(50))
            for evictedRecord in evicted {
                cleanupEvictedRecentArtifacts(evictedRecord)
                modelContext.delete(evictedRecord)
            }
            recent = Array(recent.prefix(50))
            save()
        }
        updateLivenessCount()
    }

    private func makeTransferTask(
        for record: TransferRecord,
        backend: any TransferBackend,
        isDirectoryDownload: Bool,
        overwrite: Bool
    ) async throws -> Task<TransferExecutionResult, Error> {
        switch record.kind {
        case .upload:
            let temporaryRemote = record.temporaryPath ?? stableRemoteTemporaryPath(for: record.remotePath, id: record.id)
            record.temporaryPath = temporaryRemote
            let resumeOffset = try await uploadResumeOffset(
                for: record,
                temporaryRemote: temporaryRemote,
                backend: backend
            )
            let localURL = URL(fileURLWithPath: record.localPath)
            let remotePath = record.remotePath
            let progress = progressUpdater(for: record)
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
                    verification: uploadResult.verification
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
            let progress = progressUpdater(for: record)
            return Task {
                if isDirectoryDownload {
                    if overwrite {
                        var isDirectory: ObjCBool = false
                        if FileManager.default.fileExists(atPath: localFinal.path, isDirectory: &isDirectory),
                           !isDirectory.boolValue {
                            throw CocoaError(.fileWriteFileExists)
                        }
                        let hash = try await backend.downloadDirectory(remote: remotePath, local: localFinal, progress: progress)
                        return TransferExecutionResult(localHash: hash, verification: .toolUnavailable)
                    }
                    let stagingDirectory = temporaryLocal.appendingPathExtension(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: stagingDirectory) }
                    let hash = try await backend.downloadDirectory(remote: remotePath, local: stagingDirectory, progress: progress)
                    try Task.checkCancellation()
                    try SFTPClient.publishStagedDownload(
                        temporaryLocalURL: stagingDirectory, localURL: localFinal, overwrite: false
                    )
                    return TransferExecutionResult(localHash: hash, verification: .toolUnavailable)
                }

                var staged = try await backend.stageDownloadFile(
                    remote: remotePath, temporaryLocal: temporaryLocal,
                    resumeOffset: resumeOffset, progress: progress
                )
                var verification = try await backend.verify(remotePath: remotePath, expectedLocalHex: staged.localHash)
                if verification == .toolUnavailable && staged.resumedOffset > 0 && !overwrite {
                    staged = try await backend.stageDownloadFile(
                        remote: remotePath, temporaryLocal: temporaryLocal,
                        resumeOffset: 0, progress: progress
                    )
                    verification = try await backend.verify(remotePath: remotePath, expectedLocalHex: staged.localHash)
                }
                switch verification {
                case .verified:
                    break
                case .mismatch(let local, let remote):
                    throw TransferIntegrityMismatch(local: local, remote: remote)
                case .toolUnavailable:
                    guard !overwrite else { throw DownloadVerificationError.unavailableForOverwrite }
                }
                try Task.checkCancellation()
                PartialDownloadFingerprint.remove(from: temporaryLocal)
                try SFTPClient.publishStagedDownload(
                    temporaryLocalURL: temporaryLocal, localURL: localFinal, overwrite: overwrite
                )
                return TransferExecutionResult(localHash: staged.localHash, verification: verification)
            }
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
        }
        let unsafeRecords = active.filter { rejectIfUnsafeDestination($0) }
        if !unsafeRecords.isEmpty {
            active.removeAll { $0.state == .failed }
            unsafeRecords.forEach(cleanupDownloadTempIfNeeded)
            save()
        }
        let finalizedRecords = records
            .filter { $0.state != .queued && $0.state != .running && $0.state != .retrying && $0.state != .paused && $0.state != .resumable }
            .sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
        if finalizedRecords.count > 50 {
            let overflow = finalizedRecords.dropFirst(50)
            for overflowRecord in overflow {
                cleanupEvictedRecentArtifacts(overflowRecord)
                modelContext.delete(overflowRecord)
            }
            save()
        }
        recent = Array(finalizedRecords.prefix(50))
        updateLivenessCount()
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
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    private func stableRemoteTemporaryPath(for remotePath: String, id: UUID) -> String {
        let filename = remotePath.split(separator: "/").last.map(String.init) ?? "upload"
        let tmpName = ".termex-tmp-\(id.uuidString)-\(filename)"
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
            .appendingPathComponent(".termex-tmp-\(id.uuidString)-\(url.lastPathComponent)")
            .path
    }

    private func uploadStagingRoot() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("UploadStaging", isDirectory: true)
    }

    private func cleanupTemporaryArtifactsIfNeeded(_ record: TransferRecord) {
        cleanupStagedUploadIfNeeded(record)
        cleanupDownloadTempIfNeeded(record)
        cleanupRemoteTemporaryIfNeeded(record)
    }

    /// Cancelled or terminally-failed uploads leave a `.termex-tmp-*` file on
    /// the server; best-effort removal while a live backend is still around.
    private func cleanupRemoteTemporaryIfNeeded(_ record: TransferRecord) {
        guard record.kind == .upload,
              !record.isResumable,
              record.state == .cancelled || record.state == .failed,
              let temporaryPath = record.temporaryPath,
              let backend
        else { return }
        Task {
            await backend.removeRemoteTemporary(temporaryPath)
        }
    }

    private func cleanupEvictedRecentArtifacts(_ record: TransferRecord) {
        cleanupStagedUploadStorage(record)
        cleanupDownloadTempIfNeeded(record)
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
        guard record.kind == .download else { return }
        guard record.state == .failed && !record.isResumable else { return }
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
            renameToFinal: false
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
