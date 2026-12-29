import Crypto
import Darwin
import Foundation

public struct SFTPClient: Sendable {
    public static let defaultChunkSize = 32 * 1024
    public static let defaultInFlightWindow = 32

    public struct StagedDownload: Sendable {
        public let sha256: String
        public let resumedOffset: UInt64
    }

    /// Publish a closed and verified staged file. Both paths must be on the
    /// same volume so the rename is atomic. A failed rename leaves the old
    /// destination in place.
    public static func publishStagedDownload(
        temporaryLocalURL: URL,
        localURL: URL,
        overwrite: Bool
    ) throws {
        guard temporaryLocalURL.standardizedFileURL != localURL.standardizedFileURL else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let result = temporaryLocalURL.withUnsafeFileSystemRepresentation { source in
            localURL.withUnsafeFileSystemRepresentation { destination in
                guard let source, let destination else {
                    errno = EINVAL
                    return Int32(-1)
                }
                return overwrite ? Darwin.rename(source, destination) : renamex_np(source, destination, UInt32(RENAME_EXCL))
            }
        }
        guard result == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: localURL.path])
        }
    }

    public struct DirectoryEntry: Identifiable, Hashable, Sendable {
        public enum Kind: Hashable, Sendable {
            case file
            case directory
            case symlink
            case unknown
        }

        public let filename: String
        public let path: String
        public let longname: String
        public let attrs: SFTPFileAttributes
        public let kind: Kind

        public var id: String { path }
        public var isDirectory: Bool { kind == .directory }

        public init(filename: String, path: String, longname: String, attrs: SFTPFileAttributes, kind: Kind) {
            self.filename = filename
            self.path = path
            self.longname = longname
            self.attrs = attrs
            self.kind = kind
        }
    }

    public struct Progress: Equatable, Sendable {
        public let bytesTransferred: UInt64
        /// 0 while the total is unknown, as in a folder download before its end.
        public let bytesTotal: UInt64
        /// Files of a folder that have arrived; nil for a single file.
        public let filesTransferred: Int?

        public init(bytesTransferred: UInt64, bytesTotal: UInt64, filesTransferred: Int? = nil) {
            self.bytesTransferred = bytesTransferred
            self.bytesTotal = bytesTotal
            self.filesTransferred = filesTransferred
        }
    }

    public struct LoadedFile: Equatable, Sendable {
        public let contents: Data
        public let hash: String

        public init(contents: Data, hash: String) {
            self.contents = contents
            self.hash = hash
        }
    }

    private let session: SFTPSession
    /// How long a cancelled or failed transfer waits for its cleanup replies
    /// (CLOSE, REMOVE). The packets are still sent; only the wait is bounded,
    /// so a stalled SFTP subsystem cannot hold the caller forever.
    public var cleanupTimeoutNanoseconds: UInt64 = sftpDefaultCleanupTimeoutNanoseconds
    /// Called after each read of a file on this device that is checked again. For tests.
    var onVerificationRead: @Sendable () -> Void = {}
    /// Called when a single upload digest is finalized. For tests.
    var onUploadDigestFinalized: @Sendable () -> Void = {}
    /// Called for each item of a local folder once its kind and size have been read. For tests.
    var onLocalFolderItem: @Sendable (URL) -> Void = { _ in }
    /// Removes an item from private folder staging. Overridden for filesystem error tests.
    var removeStagedItem: @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    /// Files and folders of one folder transfer that are handled at once.
    static let folderItemsAtOnce = 8
    /// Shared by the files of one folder transfer; nil for a single file.
    private var requestLimiter: SFTPRequestLimiter?

    public init(session: SFTPSession) {
        self.session = session
    }

    /// `overwrite` replaces an existing file at the destination and is for
    /// uploads the user explicitly chose to overwrite; by default the upload
    /// finalises without replacing anything and throws `SFTPTargetExistsError`
    /// if the destination exists.
    @discardableResult
    public func upload(
        localURL: URL,
        remotePath: String,
        chunkSize: Int = Self.defaultChunkSize,
        inFlightWindow: Int = Self.defaultInFlightWindow,
        overwrite: Bool = false,
        progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> String {
        var hasher = SHA256()
        try await uploadFile(
            localURL: localURL, remotePath: remotePath, chunkSize: chunkSize, inFlightWindow: inFlightWindow,
            overwrite: overwrite, onChunk: { hasher.update(data: $0) }, progress: progress
        )
        let hash = hasher.finalize().hexString
        onUploadDigestFinalized()
        return hash
    }

    private func uploadFile(
        localURL: URL,
        remotePath: String,
        chunkSize: Int,
        inFlightWindow: Int = Self.defaultInFlightWindow,
        overwrite: Bool,
        onChunk: (Data) -> Void = { _ in },
        progress: @Sendable (Progress) -> Void
    ) async throws {
        // Local file first: a failure here must not leave a remote handle open.
        let file = try FileHandle(forReadingFrom: localURL)
        let total: UInt64
        let target: SFTPReplacementTarget?
        let tmpPath: String
        let handle: SFTPHandle
        do {
            total = try localByteCount(localURL)
            target = try await overwrite ? session.replacementTarget(for: remotePath) : nil
            tmpPath = temporaryRemotePath(for: target?.path ?? remotePath)
            handle = try await createTemporaryFile(tmpPath, for: target)
        } catch {
            try? file.close()
            throw error
        }
        var offset: UInt64 = 0
        var closedHandle = false

        do {
            let window = max(inFlightWindow, 1)
            try await withThrowingTaskGroup(of: Void.self) { group in
                var inFlight = 0
                while true {
                    try Task.checkCancellation()
                    let chunk = try file.read(upToCount: chunkSize) ?? Data()
                    if chunk.isEmpty { break }
                    let chunkOffset = offset
                    offset += UInt64(chunk.count)
                    onChunk(chunk)
                    group.addTask {
                        try await write(to: handle, offset: chunkOffset, data: chunk)
                    }
                    inFlight += 1
                    progress(.init(bytesTransferred: offset, bytesTotal: total))
                    if inFlight >= window {
                        try await group.next()
                        inFlight -= 1
                    }
                }
                while inFlight > 0 {
                    try await group.next()
                    inFlight -= 1
                }
            }
            try? file.close()
            try await session.close(handle: handle)
            closedHandle = true
            try await moveIntoPlace(tmpPath, remotePath: remotePath, target: target)
        } catch {
            try? file.close()
            if !closedHandle {
                await bestEffort {
                    try await session.close(handle: handle)
                }
            }
            await bestEffort {
                try await session.remove(path: tmpPath)
            }
            throw error
        }
    }

    /// `overwrite` replaces an existing file at the destination and is for
    /// uploads the user explicitly chose to overwrite; by default the upload
    /// finalises without replacing anything and throws `SFTPTargetExistsError`
    /// if the destination exists.
    @discardableResult
    public func uploadResumable(
        localURL: URL,
        remotePath: String,
        temporaryRemotePath: String,
        resumeOffset: UInt64,
        chunkSize: Int = Self.defaultChunkSize,
        inFlightWindow: Int = Self.defaultInFlightWindow,
        renameToFinal: Bool = true,
        overwrite: Bool = false,
        progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> String {
        let flags: SFTPOpenFlags = resumeOffset > 0 ? [.write, .create] : [.write, .create, .truncate]
        // Local file first: a failure here must not leave a remote handle open.
        let file = try FileHandle(forReadingFrom: localURL)
        let total: UInt64
        let target: SFTPReplacementTarget?
        let handle: SFTPHandle
        do {
            total = try localByteCount(localURL)
            target = try await overwrite ? session.replacementTarget(for: remotePath) : nil
            handle = try await session.openHandle(
                path: temporaryRemotePath,
                flags: flags,
                attrs: target?.stagingAttributes ?? .empty
            )
        } catch {
            try? file.close()
            throw error
        }
        var closedHandle = false

        do {
            if resumeOffset > 0 {
                try file.seek(toOffset: resumeOffset)
            }
            let window = max(inFlightWindow, 1)
            try await withThrowingTaskGroup(of: (offset: UInt64, count: Int).self) { group in
                var readOffset = resumeOffset
                var inFlight = 0
                var ackedContiguous = resumeOffset
                var ackedChunks: [UInt64: Int] = [:]

                func drainOne() async throws {
                    guard let ack = try await group.next() else { return }
                    inFlight -= 1
                    ackedChunks[ack.offset] = ack.count
                    while let count = ackedChunks[ackedContiguous] {
                        ackedChunks.removeValue(forKey: ackedContiguous)
                        ackedContiguous += UInt64(count)
                    }
                    // Report only contiguous ACKed bytes so a resume offset
                    // derived from progress never skips unacknowledged data.
                    progress(.init(bytesTransferred: ackedContiguous, bytesTotal: total))
                }

                while true {
                    try Task.checkCancellation()
                    // A write acknowledged beyond a gap still occupies a slot
                    // until the contiguous resume offset catches up to it.
                    while inFlight + ackedChunks.count >= window {
                        try await drainOne()
                    }
                    let chunk = try file.read(upToCount: chunkSize) ?? Data()
                    if chunk.isEmpty { break }
                    let chunkOffset = readOffset
                    readOffset += UInt64(chunk.count)
                    group.addTask { [session] in
                        try await session.write(handle: handle, offset: chunkOffset, data: chunk)
                        return (chunkOffset, chunk.count)
                    }
                    inFlight += 1
                }
                while inFlight > 0 {
                    try await drainOne()
                }
            }
            try? file.close()
            try await session.close(handle: handle)
            closedHandle = true
            // Before the rename, because a cancelled or failed read must not
            // report a failure for an upload that is already in place.
            let hash = try hashLocalFile(localURL)
            if renameToFinal {
                try await moveIntoPlace(temporaryRemotePath, remotePath: remotePath, target: target)
            }
            return hash
        } catch {
            try? file.close()
            if !closedHandle {
                await bestEffort {
                    try await session.close(handle: handle)
                }
            }
            throw error
        }
    }

    @discardableResult
    public func download(
        remotePath: String,
        localURL: URL,
        chunkSize: Int = Self.defaultChunkSize,
        inFlightWindow: Int = Self.defaultInFlightWindow,
        progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> String {
        let tmpURL = localURL.deletingLastPathComponent()
            .appendingPathComponent(Self.temporaryFileName(for: localURL.lastPathComponent))
        // Local temp file first: a failure to open it must not leave a remote
        // handle open. The temp file is not resumable, so any failure removes it.
        FileManager.default.createFile(atPath: tmpURL.path, contents: nil)
        let file: FileHandle
        do {
            file = try FileHandle(forWritingTo: tmpURL)
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            throw error
        }
        let handle: SFTPHandle
        do {
            handle = try await session.openHandle(path: remotePath, flags: [.read])
        } catch {
            try? file.close()
            try? FileManager.default.removeItem(at: tmpURL)
            throw error
        }
        var hasher = SHA256()
        var closedHandle = false

        do {
            let opened = try await openedAttributes(of: handle)
            try await readChunks(
                handle: handle,
                startOffset: 0,
                statSize: opened.size,
                chunkSize: chunkSize,
                window: inFlightWindow,
                onChunk: { chunk in
                    try file.write(contentsOf: chunk)
                    hasher.update(data: chunk)
                },
                progress: progress
            )
            try file.close()
            try await session.close(handle: handle)
            closedHandle = true
            let hash = hasher.finalize().hexString
            try Task.checkCancellation()
            try Self.publishStagedDownload(temporaryLocalURL: tmpURL, localURL: localURL, overwrite: true)
            return hash
        } catch {
            try? file.close()
            if !closedHandle {
                await bestEffort {
                    try await session.close(handle: handle)
                }
            }
            try? FileManager.default.removeItem(at: tmpURL)
            throw error
        }
    }

    private func read(from handle: SFTPHandle, offset: UInt64, length: UInt32) async throws -> Data {
        guard let requestLimiter else {
            return try await session.read(handle: handle, offset: offset, length: length)
        }
        return try await requestLimiter.withPermit { [session] in
            try await session.read(handle: handle, offset: offset, length: length)
        }
    }

    private func write(to handle: SFTPHandle, offset: UInt64, data: Data) async throws {
        guard let requestLimiter else {
            try await session.write(handle: handle, offset: offset, data: data)
            return
        }
        try await requestLimiter.withPermit { [session] in
            try await session.write(handle: handle, offset: offset, data: data)
        }
    }

    /// Creates the file that an upload or a save is staged in.
    private func createTemporaryFile(_ path: String, for target: SFTPReplacementTarget?) async throws -> SFTPHandle {
        try Task.checkCancellation()
        do {
            return try await session.openHandle(
                path: path,
                flags: [.write, .create, .truncate],
                attrs: target?.stagingAttributes ?? .empty
            )
        } catch let error as CancellationError {
            // The request was on its way, so the server creates the file all
            // the same. The session closes the handle when it arrives.
            await bestEffort {
                try await session.remove(path: path)
            }
            throw error
        }
    }

    /// What FSTAT says about the opened file, which can differ from an earlier
    /// STAT of its path. Empty when the server refuses FSTAT; any other error,
    /// such as a lost connection, is thrown.
    private func openedAttributes(of handle: SFTPHandle) async throws -> SFTPFileAttributes {
        do {
            return try await session.fstat(handle: handle)
        } catch let error as SFTPError where error.isServerReply {
            return .empty
        }
    }

    /// Dispatches between the windowed pipeline (size known from FSTAT of the
    /// opened handle) and a serial until-EOF loop (size unknown, or 0, which
    /// files under /proc and on some mounts report although they have contents).
    private func readChunks(
        handle: SFTPHandle,
        startOffset: UInt64,
        statSize: UInt64?,
        chunkSize: Int,
        window: Int,
        onChunk: (Data) throws -> Void,
        progress: @Sendable (Progress) -> Void
    ) async throws {
        if let statSize, statSize > 0 {
            try await pipelinedRead(
                handle: handle,
                startOffset: startOffset,
                total: statSize,
                chunkSize: chunkSize,
                window: window,
                onChunk: onChunk,
                progress: progress
            )
            return
        }
        var offset = startOffset
        while true {
            do {
                try Task.checkCancellation()
                let chunk = try await session.read(handle: handle, offset: offset, length: UInt32(chunkSize))
                if chunk.isEmpty { break }
                try onChunk(chunk)
                offset += UInt64(chunk.count)
                progress(.init(bytesTransferred: offset, bytesTotal: 0))
            } catch SFTPError.endOfFile {
                break
            }
        }
    }

    /// Keeps up to `window` READ requests outstanding — request IDs already
    /// multiplex, so out-of-order replies are safe. Chunks are delivered to
    /// `onChunk` strictly in offset order (hashing and sequential writes need
    /// it); short reads requeue their remainder so the range stays contiguous,
    /// and a server EOF before `total` throws `SFTPError.unexpectedEndOfFile`
    /// (the size is known, so a short file is a truncated download, not a
    /// complete one). On a high-RTT
    /// link this is the difference between chunkSize/RTT and full bandwidth.
    private func pipelinedRead(
        handle: SFTPHandle,
        startOffset: UInt64,
        total: UInt64,
        chunkSize: Int,
        window: Int,
        onChunk: (Data) throws -> Void,
        progress: @Sendable (Progress) -> Void
    ) async throws {
        guard total > startOffset else { return }
        let window = max(window, 1)
        let chunkLength = UInt64(max(chunkSize, 1))
        // Replies wait in memory for the one before them. Stay within a few
        // windows of it, so a withheld reply cannot pull in the whole file.
        let maxAhead = UInt64(window) * chunkLength * 4

        try await withThrowingTaskGroup(of: (offset: UInt64, requested: UInt32, data: Data).self) { group in
            var nextRequestOffset = startOffset
            var nextDeliverOffset = startOffset
            var inFlight = 0
            var completed: [UInt64: Data] = [:]
            var sawEOF = false

            func addRequest(offset: UInt64, length: UInt32) {
                group.addTask {
                    do {
                        let data = try await read(from: handle, offset: offset, length: length)
                        return (offset, length, data)
                    } catch SFTPError.endOfFile {
                        return (offset, length, Data())
                    }
                }
                inFlight += 1
            }

            func fillWindow() {
                while !sawEOF, nextRequestOffset < total, inFlight < window,
                      nextRequestOffset < nextDeliverOffset + maxAhead {
                    let length = UInt32(min(chunkLength, total - nextRequestOffset))
                    addRequest(offset: nextRequestOffset, length: length)
                    nextRequestOffset += UInt64(length)
                }
            }

            fillWindow()

            drain: while inFlight > 0 {
                try Task.checkCancellation()
                guard let reply = try await group.next() else { break }
                inFlight -= 1

                if reply.data.isEmpty {
                    sawEOF = true
                    completed[reply.offset] = Data()
                } else {
                    completed[reply.offset] = reply.data
                    let received = UInt64(reply.data.count)
                    if received < UInt64(reply.requested), reply.offset + received < total {
                        addRequest(offset: reply.offset + received, length: UInt32(UInt64(reply.requested) - received))
                    }
                }

                while let chunk = completed[nextDeliverOffset] {
                    completed.removeValue(forKey: nextDeliverOffset)
                    if chunk.isEmpty {
                        group.cancelAll()
                        break drain
                    }
                    try onChunk(chunk)
                    nextDeliverOffset += UInt64(chunk.count)
                    progress(.init(bytesTransferred: nextDeliverOffset, bytesTotal: total))
                }

                fillWindow()
            }

            if nextDeliverOffset < total {
                throw SFTPError.unexpectedEndOfFile(expected: total, received: nextDeliverOffset)
            }
        }
    }

    /// Downloads into a caller-owned partial file and hashes it after closing.
    /// The caller verifies the digest before publishing the staged file.
    public func stageResumableDownload(
        remotePath: String,
        temporaryLocalURL: URL,
        resumeOffset: UInt64,
        resumeFingerprint: SFTPResumeFingerprint? = nil,
        chunkSize: Int = Self.defaultChunkSize,
        inFlightWindow: Int = Self.defaultInFlightWindow,
        progress: @Sendable (Progress) -> Void = { _ in },
        onOpened: (SFTPFileAttributes) -> Void = { _ in }
    ) async throws -> StagedDownload {
        // Local partial first: a failure to open it must not leave a remote
        // handle open. An existing partial is kept (it is what a resume needs);
        // one created just now is empty and removed again on failure.
        let createdPartial = !FileManager.default.fileExists(atPath: temporaryLocalURL.path)
        if createdPartial {
            // The Downloads folder of a new installation does not exist yet.
            try FileManager.default.createDirectory(
                at: temporaryLocalURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            FileManager.default.createFile(atPath: temporaryLocalURL.path, contents: nil)
        }
        let file: FileHandle
        do {
            file = try FileHandle(forWritingTo: temporaryLocalURL)
        } catch {
            if createdPartial { try? FileManager.default.removeItem(at: temporaryLocalURL) }
            throw error
        }
        let handle: SFTPHandle
        do {
            handle = try await session.openHandle(path: remotePath, flags: [.read])
        } catch {
            try? file.close()
            if createdPartial { try? FileManager.default.removeItem(at: temporaryLocalURL) }
            throw error
        }
        var closedHandle = false

        do {
            // Everything below describes the file this handle reads, which can
            // differ from any earlier STAT of the path. A server that cannot
            // FSTAT gives no size or mtime: no resume, and read to EOF. Any
            // other error ends the attempt here, while the partial is intact.
            let opened = try await openedAttributes(of: handle)
            try Task.checkCancellation()
            // Given the fingerprint the partial was started from, resume only
            // while the opened file matches it, else restart. (Without one,
            // the offset is trusted as before.)
            var requestedOffset = resumeOffset
            if resumeOffset > 0, let resumeFingerprint,
               opened.size != resumeFingerprint.size || opened.mtime != resumeFingerprint.modifiedTime {
                requestedOffset = 0
            }
            // A partial longer than the opened file cannot be a prefix of it.
            if let size = opened.size, requestedOffset > size {
                requestedOffset = 0
            }
            // Drop anything past the resume point so a fresh start (offset 0)
            // over a stale temp file, e.g. one left by a cancelled transfer,
            // does not append the whole file after the old partial bytes.
            // A temp file shorter than the requested offset (removed or
            // truncated since the offset was measured) cannot be resumed
            // without a zero-filled gap, so the download restarts from 0.
            let existingSize = try file.seekToEnd()
            let startOffset = requestedOffset <= existingSize ? requestedOffset : 0
            try file.truncate(atOffset: startOffset)
            try file.seek(toOffset: startOffset)
            // The partial now holds only bytes of the opened file; let the
            // caller record that before any new byte is written.
            onOpened(opened)
            try await readChunks(
                handle: handle,
                startOffset: startOffset,
                statSize: opened.size,
                chunkSize: chunkSize,
                window: inFlightWindow,
                onChunk: { chunk in
                    try file.write(contentsOf: chunk)
                },
                progress: progress
            )
            // EOF before the opened file's size means it shrank mid-transfer;
            // never install that truncated copy. (A size of 0 says nothing.)
            if let size = opened.size, size > 0, try file.offset() != size {
                throw SFTPError.serverFailure(message: "The remote file changed during the download.")
            }
            try file.close()
            try await session.close(handle: handle)
            closedHandle = true
            let hash = try hashLocalFile(temporaryLocalURL)
            return StagedDownload(sha256: hash, resumedOffset: startOffset)
        } catch {
            try? file.close()
            if !closedHandle {
                await bestEffort {
                    try await session.close(handle: handle)
                }
            }
            throw error
        }
    }

    public func stat(path: String) async throws -> SFTPFileAttributes {
        try await session.stat(path: path)
    }

    public func readFile(
        path: String,
        chunkSize: Int = Self.defaultChunkSize,
        maxBytes: UInt64 = 2 * 1024 * 1024
    ) async throws -> LoadedFile {
        let attrs = try await session.stat(path: path)
        if let size = attrs.size, size > maxBytes {
            throw SFTPError.status(.failure, message: "File is too large to edit.", path: path) ?? SFTPError.unexpectedPacket
        }

        let handle = try await session.openHandle(path: path, flags: [.read])
        var contents = Data()
        var hasher = SHA256()
        var offset: UInt64 = 0
        var closedHandle = false

        do {
            while true {
                do {
                    try Task.checkCancellation()
                    let chunk = try await session.read(handle: handle, offset: offset, length: UInt32(chunkSize))
                    if chunk.isEmpty { break }
                    if UInt64(contents.count + chunk.count) > maxBytes {
                        throw SFTPError.status(.failure, message: "File is too large to edit.", path: path)
                            ?? SFTPError.unexpectedPacket
                    }
                    contents.append(chunk)
                    hasher.update(data: chunk)
                    offset += UInt64(chunk.count)
                } catch SFTPError.endOfFile {
                    break
                }
            }
            // EOF before the size STAT reported means a truncated read; an
            // editor must not be handed (and later save back) a short file.
            if let size = attrs.size, UInt64(contents.count) < size {
                throw SFTPError.unexpectedEndOfFile(expected: size, received: UInt64(contents.count))
            }
            try await session.close(handle: handle)
            closedHandle = true
            return LoadedFile(contents: contents, hash: hasher.finalize().hexString)
        } catch {
            if !closedHandle {
                await bestEffort {
                    try await session.close(handle: handle)
                }
            }
            throw error
        }
    }

    @discardableResult
    public func writeFile(
        path: String,
        contents: Data,
        replacing: Bool = true,
        chunkSize: Int = Self.defaultChunkSize
    ) async throws -> String {
        let target: SFTPReplacementTarget? = try await replacing ? session.replacementTarget(for: path) : nil
        let tmpPath = temporaryRemotePath(for: target?.path ?? path)
        let handle = try await createTemporaryFile(tmpPath, for: target)
        var hasher = SHA256()
        var offset = 0
        var closedHandle = false

        do {
            while offset < contents.count {
                try Task.checkCancellation()
                let end = min(offset + chunkSize, contents.count)
                let chunk = contents.subdata(in: offset..<end)
                try await session.write(handle: handle, offset: UInt64(offset), data: chunk)
                hasher.update(data: chunk)
                offset = end
            }
            try await session.close(handle: handle)
            closedHandle = true
            // Editor save of a file the user opened: replacing it is the intent.
            // A new file (replacing: false) refuses an existing target with
            // SFTPTargetExistsError instead of overwriting it.
            try await moveIntoPlace(tmpPath, remotePath: path, target: target)
            return hasher.finalize().hexString
        } catch {
            if !closedHandle {
                await bestEffort {
                    try await session.close(handle: handle)
                }
            }
            await bestEffort {
                try await session.remove(path: tmpPath)
            }
            throw error
        }
    }

    /// Uploads a folder, several files at a time. What cannot be copied is
    /// named in the result while the rest goes on; a lost connection or a
    /// cancellation ends the transfer.
    ///
    /// `overwrite` replaces existing files and is for uploads the user
    /// explicitly chose to overwrite; by default a file whose destination
    /// exists is left alone and counts as failed.
    public func uploadFolder(
        localURL: URL,
        remotePath: String,
        chunkSize: Int = Self.defaultChunkSize,
        overwrite: Bool = false,
        progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> SFTPFolderTransferResult {
        let items = try localFolderItems(localURL)
        // The size at the time of the walk. Each file is measured again once it is copied.
        let total = items.reduce(UInt64(0)) { $0 + $1.byteCount }
        var files: [FolderUpload] = []
        var skipped: [SFTPFolderTransferResult.SkippedItem] = []
        var failed: [SFTPFolderTransferResult.FailedItem] = []
        var missingFolders: [String] = []
        // Nothing is created on the server for a transfer cancelled during the walk.
        try Task.checkCancellation()
        try await ensureRemoteDirectory(remotePath)

        // Folders first and in order, because the files need them.
        for item in items {
            try Task.checkCancellation()
            let relative = relativePath(of: item.url, root: localURL)
            guard !relative.isEmpty, !missingFolders.contains(where: { relative.hasPrefix($0) }) else { continue }
            let destination = join(remoteDirectory: remotePath, name: relative)
            switch item.kind {
            case .folder(let listingError):
                do {
                    try await ensureRemoteDirectory(destination)
                    if let listingError {
                        failed.append(.init(path: relative, message: listingError))
                    }
                } catch where !Task.isCancelled && Self.concernsOneItem(error) {
                    failed.append(.init(path: relative, message: error.localizedDescription))
                    missingFolders.append(relative + "/")
                }
            case .file:
                files.append(FolderUpload(order: files.count, relative: relative, local: item.url, remote: destination))
            case .symbolicLink:
                skipped.append(.init(path: relative, reason: .symbolicLink))
            case .unknown:
                skipped.append(.init(path: relative, reason: .unknownType))
            }
        }

        let client = sharingRequestLimit()
        let counter = SFTPFolderByteCounter()
        var copied: [(order: Int, line: String)] = []
        try await runSFTPFolderItems(
            files,
            atOnce: Self.folderItemsAtOnce,
            run: { file -> FolderUploadOutcome in
                do {
                    try await client.uploadFile(
                        localURL: file.local,
                        remotePath: file.remote,
                        chunkSize: chunkSize,
                        overwrite: overwrite
                    ) { update in
                        counter.update(file.relative, bytes: update.bytesTransferred)
                    }
                    let count = try client.localByteCount(file.local)
                    counter.finish(file.relative, bytes: count)
                    return .copied(file, bytes: count)
                } catch where !Task.isCancelled && Self.concernsOneItem(error) {
                    counter.finish(file.relative, bytes: 0)
                    return .failed(file, message: error.localizedDescription)
                }
            },
            finished: { outcome in
                switch outcome {
                case .copied(let file, let bytes):
                    copied.append((file.order, "\(file.relative):\(bytes)\n"))
                case .failed(let file, let message):
                    failed.append(.init(path: file.relative, message: message))
                }
                return []
            },
            report: {
                progress(.init(bytesTransferred: counter.bytes, bytesTotal: total, filesTransferred: copied.count))
            }
        )

        let manifest = copied.sorted { $0.order < $1.order }.map(\.line).joined()
        return SFTPFolderTransferResult(
            manifestHash: SHA256.hash(data: Data(manifest.utf8)).hexString,
            filesTransferred: copied.count,
            bytesTransferred: counter.bytes,
            skipped: skipped.sorted { $0.path < $1.path },
            failed: failed.sorted { $0.path < $1.path }
        )
    }

    /// Downloads a folder, several files at a time. What cannot be copied is
    /// named in the result while the rest goes on; a lost connection, a
    /// cancellation or a full disk ends the transfer. Each file gets the time
    /// that the server names, so that another run into the same folder goes on
    /// with what is missing or has changed.
    ///
    /// `removesOtherItems` is for a folder that holds nothing but this download. Copies
    /// whose types changed are removed before retrying them, and unused copies are removed at the end.
    /// A removal failure ends the transfer so the caller cannot publish stale staged files.
    ///
    /// The size of the folder is not known before its end, so `progress`
    /// reports a total of 0 until then.
    public func downloadFolder(
        remotePath: String,
        localURL: URL,
        chunkSize: Int = Self.defaultChunkSize,
        removesOtherItems: Bool = false,
        progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> SFTPFolderTransferResult {
        let client = sharingRequestLimit()
        let counter = SFTPFolderByteCounter()
        var copied: [(order: [Int], line: String)] = []
        var arrived: Set<String> = []
        func noteArrival(of item: FolderDownload) {
            arrived.insert(String(decoding: item.local.path.utf8.dropFirst(localURL.path.utf8.count + 1), as: UTF8.self))
        }
        var skipped: [SFTPFolderTransferResult.SkippedItem] = []
        var failed: [SFTPFolderTransferResult.FailedItem] = []

        /// The files and folders of a listing that are to be fetched.
        func items(of listing: FolderListing, order: [Int], in folder: URL) -> [FolderDownload] {
            for path in listing.unsafePaths {
                skipped.append(.init(path: path, reason: .unsafeName))
            }
            var items: [FolderDownload] = []
            for (index, entry) in listing.entries.enumerated() {
                switch entry.kind {
                case .file, .directory:
                    items.append(FolderDownload(
                        order: order + [index],
                        entry: entry,
                        local: folder.appendingPathComponent(entry.filename, isDirectory: entry.isDirectory)
                    ))
                case .symlink:
                    skipped.append(.init(path: entry.path, reason: .symbolicLink))
                case .unknown:
                    skipped.append(.init(path: entry.path, reason: .unknownType))
                }
            }
            return items
        }

        let root = try await folderListing(session.realpath(remotePath))
        try FileManager.default.createDirectory(at: localURL, withIntermediateDirectories: true)
        try await runSFTPFolderItems(
            items(of: root, order: [], in: localURL),
            atOnce: Self.folderItemsAtOnce,
            run: { item -> FolderDownloadOutcome in
                if removesOtherItems {
                    // A type conflict is in a private staging folder. A failed
                    // removal must stop the whole download, not count as a skipped item.
                    try client.prepareStagedItem(item)
                }
                do {
                    if item.entry.isDirectory {
                        let listing = try await client.folderListing(item.entry.path)
                        try FileManager.default.createDirectory(at: item.local, withIntermediateDirectories: true)
                        return .listed(item, listing)
                    }
                    let hash: String
                    if Self.isUnchangedCopy(item.local, of: item.entry.attrs) {
                        // An interrupted run of the same folder has this file already.
                        hash = try client.hashLocalFile(item.local)
                    } else {
                        hash = try await client.download(
                            remotePath: item.entry.path,
                            localURL: item.local,
                            chunkSize: chunkSize
                        ) { update in
                            counter.update(item.entry.path, bytes: update.bytesTransferred)
                        }
                        if let modified = item.entry.attrs.mtime {
                            try? FileManager.default.setAttributes(
                                [.modificationDate: Date(timeIntervalSince1970: TimeInterval(modified))],
                                ofItemAtPath: item.local.path
                            )
                        }
                    }
                    let size = try client.localByteCount(item.local)
                    counter.finish(item.entry.path, bytes: size)
                    return .copied(item, bytes: size, hash: hash)
                } catch where !Task.isCancelled && Self.concernsOneItem(error) {
                    counter.finish(item.entry.path, bytes: 0)
                    return .failed(item, message: error.localizedDescription)
                }
            },
            finished: { outcome in
                switch outcome {
                case .listed(let item, let listing):
                    noteArrival(of: item)
                    return items(of: listing, order: item.order, in: item.local)
                case .copied(let item, let bytes, let hash):
                    noteArrival(of: item)
                    copied.append((item.order, "\(item.entry.path):\(bytes):\(hash)\n"))
                case .failed(let item, let message):
                    failed.append(.init(path: item.entry.path, message: message))
                }
                return []
            },
            report: {
                progress(.init(bytesTransferred: counter.bytes, bytesTotal: 0, filesTransferred: copied.count))
            }
        )

        if removesOtherItems {
            for path in try FileManager.default.subpathsOfDirectory(atPath: localURL.path) where !arrived.contains(path) {
                try Task.checkCancellation()
                do {
                    try removeStagedItem(localURL.appendingPathComponent(path))
                } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                    // Removing a directory already removed its unneeded descendants.
                }
            }
        }
        let bytes = counter.bytes
        progress(.init(bytesTransferred: bytes, bytesTotal: bytes, filesTransferred: copied.count))
        // In listing order, whichever file arrived first.
        let manifest = copied.sorted { $0.order.lexicographicallyPrecedes($1.order) }.map(\.line).joined()
        return SFTPFolderTransferResult(
            manifestHash: SHA256.hash(data: Data(manifest.utf8)).hexString,
            filesTransferred: copied.count,
            bytesTransferred: bytes,
            skipped: skipped.sorted { $0.path < $1.path },
            failed: failed.sorted { $0.path < $1.path }
        )
    }

    private struct FolderListing: Sendable {
        let entries: [DirectoryEntry]
        /// Paths of entries whose names must not be used on this device.
        let unsafePaths: [String]
    }

    private struct FolderDownload: Sendable {
        /// Place in the listing and in those of the folders above.
        let order: [Int]
        let entry: DirectoryEntry
        let local: URL
    }

    private enum FolderDownloadOutcome: Sendable {
        case listed(FolderDownload, FolderListing)
        case copied(FolderDownload, bytes: UInt64, hash: String)
        case failed(FolderDownload, message: String)
    }

    private func prepareStagedItem(_ item: FolderDownload) throws {
        let expected: FileAttributeType = item.entry.isDirectory ? .typeDirectory : .typeRegular
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: item.local.path)
            if attributes[.type] as? FileAttributeType != expected {
                try removeStagedItem(item.local)
            }
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            // Nothing at this path needs to be replaced before the download.
        }
    }

    /// One item of a folder on this device.
    private struct LocalFolderItem {
        enum Kind: Equatable {
            /// `listingError` says why its contents are unknown.
            case folder(listingError: String?)
            case file
            case symbolicLink
            case unknown
        }

        let url: URL
        let kind: Kind
        /// 0 for anything but a file.
        var byteCount: UInt64 = 0
    }

    private struct FolderUpload: Sendable {
        let order: Int
        let relative: String
        let local: URL
        let remote: String
    }

    private enum FolderUploadOutcome: Sendable {
        case copied(FolderUpload, bytes: UInt64)
        case failed(FolderUpload, message: String)
    }

    /// Same size and modification time as the remote file.
    private static func isUnchangedCopy(_ local: URL, of remote: SFTPFileAttributes) -> Bool {
        guard let size = remote.size, let modified = remote.mtime,
              let attributes = try? FileManager.default.attributesOfItem(atPath: local.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.uint64Value == size,
              let date = attributes[.modificationDate] as? Date
        else { return false }
        return Int64(date.timeIntervalSince1970) == Int64(modified)
    }

    private func sharingRequestLimit() -> SFTPClient {
        var client = self
        client.requestLimiter = SFTPRequestLimiter(limit: Self.defaultInFlightWindow)
        return client
    }

    /// Whether the other items of a folder can still be copied after `error`:
    /// the server refused or lost this one, or its name does not fit here. A
    /// lost connection, a cancellation or a full disk concerns all of them.
    private static func concernsOneItem(_ error: Error) -> Bool {
        if error is SFTPTargetExistsError { return true }
        if let error = error as? SFTPError {
            if case .unexpectedEndOfFile = error { return true }
            return error.isServerReply
        }
        if let error = error as? CocoaError, [.fileWriteInvalidFileName, .fileWriteFileExists].contains(error.code) {
            return true
        }
        var cause = error as NSError
        if cause.domain != NSPOSIXErrorDomain, let underlying = cause.userInfo[NSUnderlyingErrorKey] as? NSError {
            cause = underlying
        }
        guard cause.domain == NSPOSIXErrorDomain else { return false }
        return [ENAMETOOLONG, EILSEQ, EEXIST, EISDIR, ENOTDIR].contains(Int32(cause.code))
    }

    public func chmod(path: String, permissions: UInt32) async throws {
        try await session.chmod(path: path, permissions: permissions)
    }

    public func realpath(_ path: String) async throws -> String {
        try await session.realpath(path)
    }

    public func listDirectory(_ path: String) async throws -> [DirectoryEntry] {
        try await folderListing(session.realpath(path)).entries
    }

    private func folderListing(_ resolvedPath: String) async throws -> FolderListing {
        let items = try await session.listDirectory(path: resolvedPath)
        let entries = items
            .filter { Self.isSafeEntryName($0.filename) }
            .map { item in
                DirectoryEntry(
                    filename: item.filename,
                    path: join(remoteDirectory: resolvedPath, name: item.filename),
                    longname: item.longname,
                    attrs: item.attrs,
                    kind: kind(for: item.attrs)
                )
            }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory {
                    return lhs.isDirectory
                }
                return lhs.filename.localizedStandardCompare(rhs.filename) == .orderedAscending
            }
        let unsafePaths = items
            .map(\.filename)
            .filter { !Self.isSafeEntryName($0) && $0 != "." && $0 != ".." }
            .map { join(remoteDirectory: resolvedPath, name: $0) }
        return FolderListing(entries: entries, unsafePaths: unsafePaths)
    }

    /// Directory entry names come from the server and are later used as local
    /// path components (directory downloads, the file browser). A POSIX
    /// READDIR never yields an empty name or one containing `/` or NUL, so
    /// such entries, along with `.` and `..`, are dropped instead of being
    /// allowed to escape the local destination folder.
    ///
    /// Separators are searched as Unicode scalars: a `Character` search treats
    /// `/` followed by a combining mark as one grapheme cluster that is not
    /// equal to `/`, while the file system still sees the separator.
    public static func isSafeEntryName(_ name: String) -> Bool {
        !name.isEmpty
            && name != "."
            && name != ".."
            && !name.unicodeScalars.contains("/")
            && !name.unicodeScalars.contains("\u{0}")
    }

    public func createDirectory(path: String) async throws {
        try await session.createDirectory(path: path)
    }

    public func removeFile(path: String) async throws {
        try await session.remove(path: path)
    }

    public func removeDirectory(path: String) async throws {
        try await session.removeDirectory(path: path)
    }

    /// Throws `SFTPTargetExistsError` when `newPath` is already taken.
    public func rename(oldPath: String, newPath: String) async throws {
        try await session.renameWithoutReplacing(oldPath: oldPath, newPath: newPath)
    }

    /// `target` is the file to replace, or nil when nothing may be replaced.
    private func moveIntoPlace(_ temporaryPath: String, remotePath: String, target: SFTPReplacementTarget?) async throws {
        if let target {
            try await session.replace(oldPath: temporaryPath, target: target)
        } else {
            try await session.renameWithoutReplacing(oldPath: temporaryPath, newPath: remotePath)
        }
    }

    /// The name of the hidden file that a transfer to or from `filename` is
    /// staged in. File systems limit a name to 255 bytes, so only the first
    /// part of a long one is kept; callers may still add a suffix.
    public static func temporaryFileName(for filename: String, id: UUID = UUID()) -> String {
        hiddenFileName(for: filename, tag: "tmp", id: id)
    }

    private func temporaryRemotePath(for remotePath: String) -> String {
        hiddenSiblingPath(for: remotePath, tag: "tmp")
    }

    private func join(remoteDirectory: String, name: String) -> String {
        if remoteDirectory == "/" {
            return "/\(name)"
        }
        if remoteDirectory.hasSuffix("/") {
            return remoteDirectory + name
        }
        return "\(remoteDirectory)/\(name)"
    }

    private func ensureRemoteDirectory(_ path: String) async throws {
        do {
            try await session.createDirectory(path: path)
        } catch {
            // Many servers do not say why MKDIR failed, so look whether the
            // folder is there. If not, the first error is the one that explains it.
            guard let attrs = try? await session.stat(path: path), kind(for: attrs) == .directory else {
                throw error
            }
        }
    }

    /// What `folder` holds, each folder before its own contents. A folder inside it that cannot be listed
    /// carries the reason, so that nobody takes it for an empty one. Throws when `folder` itself cannot be listed.
    private func localFolderItems(_ folder: URL) throws -> [LocalFolderItem] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var items: [LocalFolderItem] = []
        func contents(of folder: URL) throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        }
        func add(_ urls: [URL]) throws {
            for url in urls {
                try Task.checkCancellation()
                let values = try url.resourceValues(forKeys: keys)
                onLocalFolderItem(url)
                guard values.isDirectory == true else {
                    let kind: LocalFolderItem.Kind = values.isRegularFile == true ? .file
                        : values.isSymbolicLink == true ? .symbolicLink : .unknown
                    var item = LocalFolderItem(url: url, kind: kind)
                    if kind == .file {
                        item.byteCount = try values.fileSize.map { UInt64(max($0, 0)) } ?? localByteCount(url)
                    }
                    items.append(item)
                    continue
                }
                let children: [URL]
                do {
                    children = try contents(of: url)
                } catch {
                    items.append(LocalFolderItem(url: url, kind: .folder(listingError: error.localizedDescription)))
                    continue
                }
                items.append(LocalFolderItem(url: url, kind: .folder(listingError: nil)))
                try add(children)
            }
        }
        try add(contents(of: folder))
        return items
    }

    private func relativePath(of url: URL, root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(rootPath) else { return url.lastPathComponent }
        let start = path.index(path.startIndex, offsetBy: rootPath.count)
        return path[start...].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func kind(for attrs: SFTPFileAttributes) -> DirectoryEntry.Kind {
        guard let permissions = attrs.permissions else { return .unknown }
        switch permissions & 0o170000 {
        case 0o040000: return .directory
        case 0o120000: return .symlink
        case 0o100000: return .file
        default: return .unknown
        }
    }

    private func localByteCount(_ url: URL) throws -> UInt64 {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        if let size = attrs[.size] as? UInt64 {
            return size
        }
        if let size = attrs[.size] as? Int64 {
            return UInt64(max(size, 0))
        }
        if let size = attrs[.size] as? NSNumber {
            return size.uint64Value
        }
        return 0
    }

    /// Reading a large file again can take long, so this stops between two reads
    /// when the transfer is cancelled. Call it only before anything is final.
    private func hashLocalFile(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let chunk = try file.read(upToCount: Self.defaultChunkSize) ?? Data()
            if chunk.isEmpty { break }
            onVerificationRead()
            hasher.update(data: chunk)
        }
        return hasher.finalize().hexString
    }

    private func bestEffort(_ operation: @escaping @Sendable () async throws -> Void) async {
        await sftpBestEffort(timeoutNanoseconds: cleanupTimeoutNanoseconds, operation)
    }
}

/// The remote file a partial download was started from. A nonzero resume
/// offset is only honoured while the opened file still has this size and
/// modification time.
public struct SFTPResumeFingerprint: Equatable, Sendable {
    public let size: UInt64
    public let modifiedTime: UInt32

    public init(size: UInt64, modifiedTime: UInt32) {
        self.size = size
        self.modifiedTime = modifiedTime
    }
}

/// Default bound on waiting for best-effort cleanup replies (5 s).
public let sftpDefaultCleanupTimeoutNanoseconds: UInt64 = 5_000_000_000

/// Best-effort executor for SFTP cleanup work (close handle, remove tmp file,
/// etc.) on the error path. Swallows any thrown error from `operation` so the
/// surrounding `catch` arm can re-throw the original cause unmolested.
///
/// **Deliberately wraps `operation` in a fresh unstructured `Task`.**
/// This is the inverse of A1's orphan-write hazard. Here the cleanup is
/// *server-state critical* (close the SFTP handle, delete the tmp file the
/// transfer left behind). If we propagated the caller's cancellation into
/// `operation`, every cancelled upload would leak its temp file on the
/// remote. The unstructured Task isolates the cleanup from the caller's
/// cancellation, so the cleanup packets reach the server.
///
/// Locked in by `SFTPBestEffortTests` so the next reader doesn't "fix" it
/// back. Internal-not-private so the test can drive it directly without
/// constructing a full SFTPClient + SFTPSession + writer chain.
///
/// The wait for the cleanup is bounded by `timeoutNanoseconds`: the packets
/// still go out, but a reply that never comes (a stalled SFTP subsystem on a
/// live transport) cannot hold the cancelled transfer, and anything queued
/// behind it, forever.
internal func sftpBestEffort(
    timeoutNanoseconds: UInt64 = sftpDefaultCleanupTimeoutNanoseconds,
    _ operation: @escaping @Sendable () async throws -> Void
) async {
    let cleanup = Task { try await operation() }
    let deadline = Task { try? await Task.sleep(nanoseconds: timeoutNanoseconds) }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let resume = ResumeOnce(continuation)
        Task {
            _ = try? await cleanup.value
            resume()
        }
        Task {
            await deadline.value
            resume()
        }
    }
    deadline.cancel()
}

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func callAsFunction() {
        let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { continuation = nil }
            return continuation
        }
        pending?.resume()
    }
}

private extension Digest {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

/// A unique hidden path next to `remotePath`, such as `/dir/.termex-tmp-<uuid>-name`,
/// so a rename between the two stays on one filesystem.
func hiddenSiblingPath(for remotePath: String, tag: String) -> String {
    let filename = remotePath.split(separator: "/").last.map(String.init) ?? "upload"
    let hiddenName = hiddenFileName(for: filename, tag: tag, id: UUID())
    guard let slash = remotePath.lastIndex(of: "/") else {
        return hiddenName
    }
    let directory = String(remotePath[..<slash])
    if directory.isEmpty {
        return "/\(hiddenName)"
    }
    return "\(directory)/\(hiddenName)"
}

private func hiddenFileName(for filename: String, tag: String, id: UUID) -> String {
    var kept = ""
    for character in filename {
        guard kept.utf8.count + character.utf8.count <= 100 else { break }
        kept.append(character)
    }
    return ".termex-\(tag)-\(id.uuidString)-\(kept)"
}
