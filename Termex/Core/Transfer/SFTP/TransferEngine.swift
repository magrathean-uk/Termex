import Foundation
import AgentKit
import Combine
import Crypto
import SSHCore
import SwiftData
import SwiftUI

protocol TransferBackend: Sendable {
    func homeDirectory() async throws -> String
    func remoteExists(_ path: String) async throws -> Bool
    func remoteIsDirectory(_ path: String) async throws -> Bool
    func uploadFile(local: URL, remoteFinal: String, progress: (UInt64, UInt64) -> Void) async throws -> String
    func downloadFile(remote: String, localFinal: URL, progress: (UInt64, UInt64) -> Void) async throws -> String
    func verify(remotePath: String, expectedLocalHex: String) async throws -> IntegrityVerifier.Outcome
    func close() async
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

@MainActor
final class TransferEngine: ObservableObject {
    var id: String { serverID }
    var serverName: String { host.hostname }

    let serverID: String
    private(set) var host: SSHHost
    private(set) var auth: SSHAuthentication
    private(set) var proxyHops: [SSHProxyHop]
    private(set) var forwardAgent: Bool
    private(set) var agentProvider: AgentIdentityProvider?
    private(set) var keepAliveInterval: TimeInterval?

    @Published private(set) var active: [TransferRecord] = []
    @Published private(set) var recent: [TransferRecord] = []

    private let modelContext: ModelContext
    private let backendFactory: TransferBackendFactory
    private let overwritePolicy: OverwritePolicy
    private let livenessGuard: LivenessGuard
    private let autoStart: Bool
    private var backend: (any TransferBackend)?
    private var workerTask: Task<Void, Never>?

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
            LiveTransferBackend(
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
        autoStart: Bool = true
    ) {
        self.serverID = serverID
        self.host = host
        self.auth = auth
        self.proxyHops = proxyHops
        self.forwardAgent = forwardAgent
        self.agentProvider = agentProvider
        self.keepAliveInterval = keepAliveInterval
        self.modelContext = modelContext
        self.backendFactory = backendFactory
        self.overwritePolicy = overwritePolicy
        self.livenessGuard = livenessGuard
        self.autoStart = autoStart
        livenessGuard.cancelAllActive = { [weak self] in
            self?.cancelAll()
        }
        reloadRecent()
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

    func enqueueDownload(remotePath: String, to localFinal: URL, batchID: UUID = UUID()) {
        overwritePolicy.beginBatch(batchID)
        let record = TransferRecord(
            serverID: serverID,
            kind: .download,
            localPath: localFinal.path,
            remotePath: remotePath,
            bytesTotal: 0
        )
        enqueue(record, batchID: batchID, batchSize: 1)
        save()
        if autoStart {
            startQueuedTransfers()
        }
    }

    func startQueuedTransfers() {
        guard workerTask == nil else { return }
        workerTask = Task { [weak self] in
            await self?.runQueue()
        }
    }

    func cancel(recordID: UUID) {
        guard let record = active.first(where: { $0.id == recordID }) else { return }
        let wasRunning = record.state == .running
        finish(record, state: .cancelled, reason: "userCancelled")
        moveToRecentIfFinal(record)
        if wasRunning {
            workerTask?.cancel()
        }
        save()
        updateLivenessCount()
    }

    func retry(_ record: TransferRecord) {
        recent.removeAll { $0.id == record.id }
        record.state = .queued
        record.failureReason = nil
        record.finishedAt = nil
        record.bytesTransferred = 0
        active.append(record)
        save()
        startQueuedTransfers()
    }

    func reveal(_ record: TransferRecord) {
        _ = record
    }

    func cancelAll() {
        let records = active.filter { $0.state == .queued || $0.state == .running }
        for record in records {
            finish(record, state: .cancelled, reason: "userCancelled")
            moveToRecentIfFinal(record)
        }
        workerTask?.cancel()
        workerTask = nil
        save()
        updateLivenessCount()
    }

    private func enqueue(_ record: TransferRecord, batchID: UUID, batchSize: Int) {
        record.batchID = batchID
        record.batchSize = batchSize
        modelContext.insert(record)
        active.append(record)
        updateLivenessCount()
    }

    private func runQueue() async {
        defer {
            workerTask = nil
            updateLivenessCount()
        }
        while let next = active.first(where: { $0.state == .queued }) {
            await runOne(next)
        }
        await backend?.close()
        backend = nil
    }

    private func runOne(_ record: TransferRecord) async {
        if record.state == .cancelled {
            moveToRecentIfFinal(record)
            return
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
        record.state = .running
        save()
        updateLivenessCount()

        do {
            record.remotePath = try await resolvedRemotePath(record.remotePath, backend: transferBackend)
            if record.kind == .download, try await transferBackend.remoteIsDirectory(record.remotePath) {
                finish(record, state: .failed, reason: "directoryDownloadUnsupported")
                save()
                moveToRecentIfFinal(record)
                return
            }

            if try await shouldPromptForOverwrite(record, backend: transferBackend) {
                let promptPath = record.kind == .upload ? record.remotePath : record.localPath
                let decision = await overwritePolicy.resolve(
                    path: promptPath,
                    batchID: record.batchID,
                    batchSize: record.batchSize
                )
                switch decision {
                case .overwrite:
                    break
                case .rename:
                    if record.kind == .upload {
                        record.remotePath = renamedPath(record.remotePath)
                    } else {
                        record.localPath = renamedPath(record.localPath)
                    }
                case .cancel:
                    finish(record, state: .cancelled, reason: "userCancelled")
                    save()
                    moveToRecentIfFinal(record)
                    return
                }
            }

            let localHash: String
            switch record.kind {
            case .upload:
                localHash = try await transferBackend.uploadFile(
                    local: URL(fileURLWithPath: record.localPath),
                    remoteFinal: record.remotePath,
                    progress: progressUpdater(for: record)
                )
            case .download:
                localHash = try await transferBackend.downloadFile(
                    remote: record.remotePath,
                    localFinal: URL(fileURLWithPath: record.localPath),
                    progress: progressUpdater(for: record)
                )
            }

            record.sha256Local = localHash
            switch try await transferBackend.verify(remotePath: record.remotePath, expectedLocalHex: localHash) {
            case .verified:
                finish(record, state: .completedVerified)
            case .mismatch(let local, let remote):
                record.sha256Local = local
                record.sha256Remote = remote
                finish(record, state: .failed, reason: "integrityMismatch")
            case .toolUnavailable:
                finish(record, state: .completedUnverified)
            }
        } catch is CancellationError {
            finish(record, state: .cancelled, reason: "userCancelled")
        } catch let mismatch as TransferIntegrityMismatch {
            record.sha256Local = mismatch.local
            record.sha256Remote = mismatch.remote
            finish(record, state: .failed, reason: "integrityMismatch")
        } catch {
            finish(record, state: .failed, reason: String(describing: error))
        }

        save()
        moveToRecentIfFinal(record)
        updateLivenessCount()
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

    private func progressUpdater(for record: TransferRecord) -> (UInt64, UInt64) -> Void {
        { transferred, total in
            Task { @MainActor in
                record.bytesTransferred = Int64(transferred)
                record.bytesTotal = Int64(total)
            }
        }
    }

    private func finish(_ record: TransferRecord, state: TransferRecord.State, reason: String? = nil) {
        record.state = state
        record.failureReason = reason
        record.finishedAt = .now
    }

    private func moveToRecentIfFinal(_ record: TransferRecord) {
        guard record.state != .queued, record.state != .running else { return }
        active.removeAll { $0.id == record.id }
        recent.removeAll { $0.id == record.id }
        recent.insert(record, at: 0)
        cleanupStagedUploadIfNeeded(record)
        if recent.count > 50 {
            recent = Array(recent.prefix(50))
        }
        updateLivenessCount()
    }

    private func reloadRecent() {
        let descriptor = FetchDescriptor<TransferRecord>(
            predicate: #Predicate { $0.serverID == serverID }
        )
        guard let records = try? modelContext.fetch(descriptor) else { return }
        recent = Array(records
            .filter { $0.state != .queued && $0.state != .running }
            .sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
            .prefix(50))
    }

    private func updateLivenessCount() {
        livenessGuard.activeTransferCount = active.filter { $0.state == .queued || $0.state == .running }.count
    }

    private func save() {
        try? modelContext.save()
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

    private func uploadStagingRoot() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("UploadStaging", isDirectory: true)
    }

    private func cleanupStagedUploadIfNeeded(_ record: TransferRecord) {
        guard record.kind == .upload else { return }
        guard record.state == .completedVerified
            || record.state == .completedUnverified
            || record.state == .cancelled
        else { return }
        let url = URL(fileURLWithPath: record.localPath)
        guard url.path.hasPrefix(uploadStagingRoot().path) else { return }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private func join(_ directory: String, _ name: String) -> String {
        if directory.hasSuffix("/") {
            return directory + name
        }
        return directory + "/" + name
    }

    private func renamedPath(_ original: String) -> String {
        let url = URL(fileURLWithPath: original)
        let parent = url.deletingLastPathComponent().path
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        for index in 1..<1_000 {
            let suffix = ext.isEmpty ? "" : ".\(ext)"
            let candidate = "\(parent)/\(base) (\(index))\(suffix)"
            if active.contains(where: { $0.remotePath == candidate }) == false {
                return candidate
            }
        }
        return original + ".\(UUID().uuidString.prefix(6))"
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
    private var session: SFTPSession?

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

    func uploadFile(local: URL, remoteFinal: String, progress: (UInt64, UInt64) -> Void) async throws -> String {
        let session = try await sftpSession()
        let tmpPath = temporaryRemotePath(for: remoteFinal)
        let handle = try await session.openHandle(path: tmpPath, flags: [.write, .create, .truncate])
        let file = try FileHandle(forReadingFrom: local)
        let total = UInt64((try? FileManager.default.attributesOfItem(atPath: local.path)[.size] as? NSNumber)?.uint64Value ?? 0)
        var hasher = SHA256()
        var offset: UInt64 = 0
        var closedHandle = false

        do {
            while true {
                try Task.checkCancellation()
                let chunk = try file.read(upToCount: SFTPClient.defaultChunkSize) ?? Data()
                if chunk.isEmpty { break }
                try await session.write(handle: handle, offset: offset, data: chunk)
                offset += UInt64(chunk.count)
                hasher.update(data: chunk)
                progress(offset, total)
            }
            try? file.close()
            try await session.close(handle: handle)
            closedHandle = true

            let hash = hasher.finalize().hexString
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
            switch try await verifier.verify(remotePath: tmpPath, expectedLocalHex: hash) {
            case .verified:
                try await session.rename(oldPath: tmpPath, newPath: remoteFinal)
            case .toolUnavailable:
                try await session.rename(oldPath: tmpPath, newPath: remoteFinal)
            case .mismatch(let local, let remote):
                throw TransferIntegrityMismatch(local: local, remote: remote)
            }
            progress(total, total)
            return hash
        } catch let mismatch as TransferIntegrityMismatch {
            try? file.close()
            if !closedHandle {
                try? await session.close(handle: handle)
            }
            throw mismatch
        } catch {
            try? file.close()
            if !closedHandle {
                try? await session.close(handle: handle)
            }
            try? await session.remove(path: tmpPath)
            throw error
        }
    }

    func downloadFile(remote: String, localFinal: URL, progress: (UInt64, UInt64) -> Void) async throws -> String {
        let hash = try await sftp().download(remotePath: remote, localURL: localFinal)
        let size = UInt64((try? FileManager.default.attributesOfItem(atPath: localFinal.path)[.size] as? NSNumber)?.uint64Value ?? 0)
        progress(size, size)
        return hash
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
        return try await verifier.verify(remotePath: remotePath, expectedLocalHex: expectedLocalHex)
    }

    func close() async {
        await session?.close()
        session = nil
    }

    private func sftp() async throws -> SFTPClient {
        SFTPClient(session: try await sftpSession())
    }

    private func sftpSession() async throws -> SFTPSession {
        if let session {
            return session
        }
        let opened = try await client.openSFTP(
            on: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            keepAliveInterval: keepAliveInterval
        )
        session = opened
        return opened
    }

    private func temporaryRemotePath(for remotePath: String) -> String {
        let filename = remotePath.split(separator: "/").last.map(String.init) ?? "upload"
        let tmpName = ".termex-tmp-\(UUID().uuidString)-\(filename)"
        guard let slash = remotePath.lastIndex(of: "/") else {
            return tmpName
        }
        let directory = String(remotePath[..<slash])
        if directory.isEmpty {
            return "/\(tmpName)"
        }
        return "\(directory)/\(tmpName)"
    }
}

struct TransferIntegrityMismatch: Error {
    let local: String
    let remote: String
}

private extension Digest {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
