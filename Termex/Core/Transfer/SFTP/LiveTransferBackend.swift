import AgentKit
import Foundation
import SSHCore

/// Transfers over SFTP. A staged upload is checked with a hash command on the
/// server before it takes its final name.
final class LiveTransferBackend: TransferBackend, @unchecked Sendable {
    private let openSession: @Sendable () async throws -> SFTPSession
    private let integrityVerifier: IntegrityVerifier
    // Concurrent callers must share one session; see `SFTPSessionGate`.
    private let sessionGate = SFTPSessionGate()

    convenience init(context: TransferConnectionContext, client: SSHClient = .shared) {
        self.init(
            commandExecutor: SSHRemoteCommandExecutor(
                client: client,
                host: context.host,
                auth: context.auth,
                proxyHops: context.proxyHops,
                forwardAgent: context.forwardAgent,
                agentProvider: context.agentProvider,
                keepAliveInterval: context.keepAliveInterval
            ),
            openSession: {
                // Neither a demo server nor a sample profile is ever dialled.
                guard !DemoSamples.isSampleHostname(context.host.hostname) else { throw SampleServerError() }
                return try await client.openSFTP(
                    on: context.host,
                    auth: context.auth,
                    proxyHops: context.proxyHops,
                    forwardAgent: context.forwardAgent,
                    agentProvider: context.agentProvider,
                    keepAliveInterval: context.keepAliveInterval
                )
            }
        )
    }

    init(
        commandExecutor: any RemoteCommandExecuting,
        openSession: @escaping @Sendable () async throws -> SFTPSession
    ) {
        integrityVerifier = IntegrityVerifier(commandExecutor: commandExecutor)
        self.openSession = openSession
    }

    private struct SampleServerError: Error, CustomStringConvertible {
        var description: String { DemoSamples.liveConnectionBlockedMessage }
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
            let result = try await sftp().uploadFolder(localURL: local, remotePath: remoteFinal, overwrite: overwrite) { update in
                progress(update.bytesTransferred, update.bytesTotal)
            }
            try EmptyFolderCopyError.check(result)
            return UploadTransferResult(
                localHash: result.manifestHash, verification: .toolUnavailable, leftOut: result.leftOutSummary
            )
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
    ) async throws -> SFTPFolderTransferResult {
        try await sftp().downloadFolder(remotePath: remote, localURL: local, removesOtherItems: true) { update in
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

    func verifyStart(of remotePath: String, length: UInt64, expectedLocalHex: String) async throws -> IntegrityVerifier.Outcome {
        try await integrityVerifier.verify(
            remotePath: remotePath,
            expectedLocalHex: expectedLocalHex,
            expectedSizeBytes: length,
            firstBytes: length
        )
    }

    func canVerify(remotePath: String) async throws -> Bool {
        try await integrityVerifier.canVerify(remotePath: remotePath)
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
        try await sessionGate.open(using: openSession)
    }
}
