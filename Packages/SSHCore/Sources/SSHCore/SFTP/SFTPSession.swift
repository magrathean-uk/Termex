import Foundation
import NIOCore
@preconcurrency import NIOSSH

public protocol SFTPWriter: Sendable {
    func write(_ packet: SFTPPacket) async throws
}

public struct SFTPHandle: Equatable, Sendable {
    public let rawValue: Data

    public init(rawValue: Data) {
        self.rawValue = rawValue
    }
}

/// The file that a replacing write is about to take the place of.
public struct SFTPReplacementTarget: Equatable, Sendable {
    /// The path to replace, with a symbolic link already followed.
    public let path: String
    /// Empty when nothing is there yet.
    let attrs: SFTPFileAttributes

    var permissions: UInt32? { attrs.permissions.map { $0 & 0o7777 } }

    /// Attributes to create the staged file with. Until its owner and group
    /// are set, the group gets no more than every other account may do.
    var stagingAttributes: SFTPFileAttributes {
        guard let permissions else { return .empty }
        let others = permissions & 0o007
        return SFTPFileAttributes(permissions: 0o600 | (permissions & 0o700) | (others << 3) | others)
    }
}

public actor SFTPSession {
    private struct Pending {
        let path: String?
        /// OPEN or OPENDIR: the server answers with a handle that has to be closed.
        let opensHandle: Bool
        let continuation: CheckedContinuation<SFTPPacket, Error>
        // The unstructured Task that flushes the request packet to the writer.
        // Tracked here so a parent cancellation tears the in-flight write down
        // instead of leaving an orphan that still talks to the SFTP server.
        var writeTask: Task<Void, Never>?
    }

    private let writer: SFTPWriter
    private let channel: Channel?
    private let onClose: (@Sendable () async -> Void)?
    private var nextID: UInt32 = 1
    private var initializeContinuation: CheckedContinuation<Void, Error>?
    // The unstructured Task that flushes the INIT packet during initialize().
    // Tracked here so a parent cancellation tears the in-flight init write
    // down rather than leaving an orphan that still INITs the SFTP server.
    private var initializeWriteTask: Task<Void, Never>?
    private var pending: [UInt32: Pending] = [:]
    /// Cancelled requests whose handle may still arrive. It is closed then.
    private var abandonedOpens: Set<UInt32> = []
    private var closed = false
    /// Extensions the server advertised in its VERSION packet.
    private var serverExtensions: [String: String] = [:]

    static let posixRenameExtension = "posix-rename@openssh.com"
    /// READDIR requests that a listing keeps outstanding once a folder has
    /// proved to be large.
    static let maximumReadDirectoryRequests = 8

    public init(writer: SFTPWriter, channel: Channel? = nil, onClose: (@Sendable () async -> Void)? = nil) {
        self.writer = writer
        self.channel = channel
        self.onClose = onClose
    }

    public func initialize() async throws {
        try Task.checkCancellation()
        let writer = self.writer
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                initializeContinuation = continuation
                let writeTask = Task {
                    do {
                        try await writer.write(.initialize(version: 3))
                    } catch {
                        // Task closure inherits actor isolation, so no
                        // explicit `await` for an isolated method call.
                        self.failInitialization(error)
                    }
                }
                initializeWriteTask = writeTask
            }
        } onCancel: {
            Task {
                await self.cancelInitialize()
            }
        }
    }

    private func cancelInitialize() {
        initializeWriteTask?.cancel()
        initializeWriteTask = nil
        let continuation = initializeContinuation
        initializeContinuation = nil
        continuation?.resume(throwing: CancellationError())
    }

    public func receive(_ packet: SFTPPacket) {
        switch packet {
        case .version(let version, let extensions):
            guard let continuation = initializeContinuation else { return }
            initializeContinuation = nil
            initializeWriteTask = nil
            if version == 3 {
                serverExtensions = extensions
                continuation.resume()
            } else {
                continuation.resume(throwing: SFTPError.unsupportedVersion(received: version))
            }
        case .status(let id, let code, let message, _):
            guard let pendingRequest = pending.removeValue(forKey: id) else {
                abandonedOpens.remove(id)
                return
            }
            if let error = SFTPError.status(code, message: message, path: pendingRequest.path) {
                pendingRequest.continuation.resume(throwing: error)
            } else {
                pendingRequest.continuation.resume(returning: packet)
            }
        case .handle(let id, let handle):
            if let pendingRequest = pending.removeValue(forKey: id) {
                pendingRequest.continuation.resume(returning: packet)
            } else if abandonedOpens.remove(id) != nil {
                Task { try? await self.close(handle: handle) }
            }
        case .data(let id, _), .name(let id, _), .attrs(let id, _):
            pending.removeValue(forKey: id)?.continuation.resume(returning: packet)
        default:
            break
        }
    }

    public func fail(_ error: Error) {
        initializeWriteTask?.cancel()
        initializeWriteTask = nil
        initializeContinuation?.resume(throwing: error)
        initializeContinuation = nil
        let pendingRequests = pending
        pending.removeAll()
        abandonedOpens.removeAll()
        for request in pendingRequests.values {
            request.writeTask?.cancel()
            request.continuation.resume(throwing: error)
        }
    }

    public func open(path: String, flags: SFTPOpenFlags, attrs: SFTPFileAttributes = .empty) async throws -> Data {
        try await openHandle(path: path, flags: flags, attrs: attrs).rawValue
    }

    public func openHandle(path: String, flags: SFTPOpenFlags, attrs: SFTPFileAttributes = .empty) async throws -> SFTPHandle {
        let id = allocateRequestID()
        let packet = SFTPPacket.open(requestID: id, path: path, flags: flags, attrs: attrs)
        let response = try await request(packet, id: id, path: path)
        guard case .handle(_, let handle) = response else {
            throw SFTPError.unexpectedPacket
        }
        return SFTPHandle(rawValue: handle)
    }

    public func close(handle: Data) async throws {
        try await close(handle: SFTPHandle(rawValue: handle))
    }

    public func close(handle: SFTPHandle) async throws {
        let id = allocateRequestID()
        _ = try await request(.close(requestID: id, handle: handle.rawValue), id: id, path: nil)
    }

    public func read(handle: Data, offset: UInt64, length: UInt32) async throws -> Data {
        try await read(handle: SFTPHandle(rawValue: handle), offset: offset, length: length)
    }

    public func read(handle: SFTPHandle, offset: UInt64, length: UInt32) async throws -> Data {
        let id = allocateRequestID()
        let response = try await request(
            .read(requestID: id, handle: handle.rawValue, offset: offset, length: length),
            id: id,
            path: nil
        )
        guard case .data(_, let data) = response else {
            throw SFTPError.unexpectedPacket
        }
        return data
    }

    public func write(handle: Data, offset: UInt64, data: Data) async throws {
        try await write(handle: SFTPHandle(rawValue: handle), offset: offset, data: data)
    }

    public func write(handle: SFTPHandle, offset: UInt64, data: Data) async throws {
        let id = allocateRequestID()
        _ = try await request(.write(requestID: id, handle: handle.rawValue, offset: offset, data: data), id: id, path: nil)
    }

    public func stat(path: String) async throws -> SFTPFileAttributes {
        let id = allocateRequestID()
        let response = try await request(.stat(requestID: id, path: path), id: id, path: path)
        guard case .attrs(_, let attrs) = response else {
            throw SFTPError.unexpectedPacket
        }
        return attrs
    }

    public func lstat(path: String) async throws -> SFTPFileAttributes {
        let id = allocateRequestID()
        let response = try await request(.lstat(requestID: id, path: path), id: id, path: path)
        guard case .attrs(_, let attrs) = response else {
            throw SFTPError.unexpectedPacket
        }
        return attrs
    }

    public func fstat(handle: Data) async throws -> SFTPFileAttributes {
        try await fstat(handle: SFTPHandle(rawValue: handle))
    }

    public func fstat(handle: SFTPHandle) async throws -> SFTPFileAttributes {
        let id = allocateRequestID()
        let response = try await request(.fstat(requestID: id, handle: handle.rawValue), id: id, path: nil)
        guard case .attrs(_, let attrs) = response else {
            throw SFTPError.unexpectedPacket
        }
        return attrs
    }

    public func setAttributes(path: String, attrs: SFTPFileAttributes) async throws {
        let id = allocateRequestID()
        _ = try await request(.setstat(requestID: id, path: path, attrs: attrs), id: id, path: path)
    }

    public func chmod(path: String, permissions: UInt32) async throws {
        try await setAttributes(path: path, attrs: SFTPFileAttributes(permissions: permissions))
    }

    public func realpath(_ path: String) async throws -> String {
        let id = allocateRequestID()
        let response = try await request(.realpath(requestID: id, path: path), id: id, path: path)
        guard case .name(_, let items) = response,
              let first = items.first
        else {
            throw SFTPError.unexpectedPacket
        }
        return first.filename
    }

    public func openDirectory(path: String) async throws -> SFTPHandle {
        let id = allocateRequestID()
        let response = try await request(.opendir(requestID: id, path: path), id: id, path: path)
        guard case .handle(_, let handle) = response else {
            throw SFTPError.unexpectedPacket
        }
        return SFTPHandle(rawValue: handle)
    }

    public func readDirectory(handle: SFTPHandle) async throws -> [SFTPNameItem] {
        try await readDirectory(handle: handle, onWriteFinished: nil)
    }

    private func readDirectory(
        handle: SFTPHandle,
        onWriteFinished: (@Sendable () -> Void)?
    ) async throws -> [SFTPNameItem] {
        let id = allocateRequestID()
        let response = try await request(
            .readdir(requestID: id, handle: handle.rawValue), id: id, path: nil, onWriteFinished: onWriteFinished
        )
        guard case .name(_, let items) = response else {
            throw SFTPError.unexpectedPacket
        }
        return items
    }

    public func listDirectory(path: String) async throws -> [SFTPNameItem] {
        let handle = try await openDirectory(path: path)
        do {
            let items = try await readWholeDirectory(handle: handle)
            try await close(handle: handle)
            return items
        } catch {
            // Also after a cancellation, which would stop a plain CLOSE.
            await sftpBestEffort { try await self.close(handle: handle) }
            throw error
        }
    }

    /// Reads until the end of the directory. A server returns about 100 names
    /// per reply, so after the second reply several requests are kept
    /// outstanding. All of them are answered before this returns.
    private func readWholeDirectory(handle: SFTPHandle) async throws -> [SFTPNameItem] {
        typealias Reply = (order: Int, result: Result<[SFTPNameItem], SFTPError>)
        return try await withThrowingTaskGroup(of: Reply.self) { group in
            var items: [SFTPNameItem] = []
            var replies = 0
            var outstanding = 0
            var window = 1
            var nextOrder = 0
            var earliestEOF: Int?
            var earliestFailure: (order: Int, error: SFTPError)?
            while true {
                while earliestEOF == nil, earliestFailure == nil, outstanding < window {
                    let order = nextOrder
                    nextOrder += 1
                    let (writeFinished, finishWrite) = AsyncStream<Void>.makeStream()
                    group.addTask {
                        defer { finishWrite.finish() }
                        do {
                            let names = try await self.readDirectory(handle: handle) { finishWrite.finish() }
                            return (order, .success(names))
                        } catch let error as SFTPError where error.isServerReply {
                            return (order, .failure(error))
                        }
                    }
                    outstanding += 1
                    // Sequence writes to the same handle without waiting for replies.
                    var write = writeFinished.makeAsyncIterator()
                    _ = await write.next()
                    try Task.checkCancellation()
                }
                guard outstanding > 0, let reply = try await group.next() else { break }
                outstanding -= 1
                switch reply.result {
                case .success(let names):
                    items.append(contentsOf: names)
                    replies += 1
                    if replies > 1 {
                        window = min(window * 2, Self.maximumReadDirectoryRequests)
                    }
                case .failure(let error):
                    if error == .endOfFile {
                        earliestEOF = min(earliestEOF ?? reply.order, reply.order)
                    } else if reply.order < (earliestFailure?.order ?? Int.max) {
                        earliestFailure = (reply.order, error)
                    }
                }
            }
            try Task.checkCancellation()
            // Replies may arrive out of order. A refusal only represents a
            // surplus request if it was sent after one that reached EOF.
            if let earliestFailure, earliestFailure.order < (earliestEOF ?? Int.max) {
                throw earliestFailure.error
            }
            return items
        }
    }

    public func createDirectory(path: String, attrs: SFTPFileAttributes = .empty) async throws {
        let id = allocateRequestID()
        _ = try await request(.mkdir(requestID: id, path: path, attrs: attrs), id: id, path: path)
    }

    public func removeDirectory(path: String) async throws {
        let id = allocateRequestID()
        _ = try await request(.rmdir(requestID: id, path: path), id: id, path: path)
    }

    public func remove(path: String) async throws {
        let id = allocateRequestID()
        _ = try await request(.remove(requestID: id, path: path), id: id, path: path)
    }

    public func rename(oldPath: String, newPath: String) async throws {
        let id = allocateRequestID()
        _ = try await request(.rename(requestID: id, oldPath: oldPath, newPath: newPath), id: id, path: oldPath)
    }

    /// Renames `oldPath` onto `newPath`, replacing an existing file there.
    ///
    /// Uses `posix-rename@openssh.com` when the server advertises it. Otherwise
    /// (SFTP v3, where RENAME refuses an existing target) it tries a plain
    /// RENAME and, only if that fails while the target exists as a regular
    /// file, moves the target aside, renames into place and removes the
    /// backup. The original is never deleted before the new file is in place:
    /// if the swap fails it is renamed back, and if that fails too (or a reply
    /// is lost) the error names the backup path.
    public func replace(oldPath: String, newPath: String) async throws {
        if serverExtensions[Self.posixRenameExtension] != nil {
            do {
                try await posixRename(oldPath: oldPath, newPath: newPath)
                return
            } catch SFTPError.operationUnsupported {
                // Advertised but refused: fall back to the v3 sequence.
            }
        }
        do {
            try await rename(oldPath: oldPath, newPath: newPath)
            return
        } catch let error as SFTPError {
            guard case .serverFailure = error,
                  let attrs = try? await lstat(path: newPath),
                  attrs.isRegularFile
            else { throw error }
        }
        // Once the original starts moving it must be finished or restored, so
        // the swap runs unstructured and a caller's cancellation cannot strand
        // the original at the backup path.
        try await Task {
            try await self.swapReplacing(oldPath: oldPath, newPath: newPath)
        }.value
    }

    /// Looks up what a write that replaces `path` has to keep. A symbolic link
    /// is followed, so the write changes the file and leaves the link alone.
    /// Stage the new file beside the returned path, not beside the link.
    public func replacementTarget(for path: String) async throws -> SFTPReplacementTarget {
        let found = try await attributesIfPresent(path)
        guard let link = found, link.isSymbolicLink else {
            return SFTPReplacementTarget(path: path, attrs: found ?? .empty)
        }
        let resolved = try await realpath(path)
        let attrs = try await attributesIfPresent(resolved) ?? .empty
        guard !attrs.isSymbolicLink else {
            throw SFTPError.serverFailure(
                message: "\(path) is a symbolic link and the server did not say where it leads, so it was not changed."
            )
        }
        return SFTPReplacementTarget(path: resolved, attrs: attrs)
    }

    /// Replaces `target` with the finished file at `oldPath`, which first gets
    /// the owner, group and permission bits of the file it replaces.
    public func replace(oldPath: String, target: SFTPReplacementTarget) async throws {
        if target.attrs != .empty {
            try await copyOwnerAndPermissions(of: target, to: oldPath)
        }
        try await replace(oldPath: oldPath, newPath: target.path)
    }

    private func copyOwnerAndPermissions(of target: SFTPReplacementTarget, to path: String) async throws {
        let current = try await lstat(path: path)
        var wanted = target.permissions
        // Owner first: changing it can clear the set-user-ID and set-group-ID bits.
        if let uid = target.attrs.uid, let gid = target.attrs.gid, current.uid != uid || current.gid != gid {
            do {
                try await setAttributes(path: path, attrs: SFTPFileAttributes(uid: uid, gid: gid))
            } catch let error as SFTPError where error.isServerReply {
                // Only root may give a file away, but the group can often still be kept.
                var keepsGroup = current.gid == gid
                if !keepsGroup, let ownUID = current.uid, ownUID != uid {
                    do {
                        try await setAttributes(path: path, attrs: SFTPFileAttributes(uid: ownUID, gid: gid))
                        keepsGroup = true
                    } catch let error as SFTPError where error.isServerReply {}
                }
                if let mode = wanted {
                    // The group's rights would go to another group, and the original group would lose them.
                    guard keepsGroup || (mode >> 3) & 0o7 == mode & 0o7 else {
                        throw SFTPError.serverFailure(
                            message: "The server did not allow the group of \(target.path) to be kept, so the file was not replaced."
                        )
                    }
                    // A program must not run as an owner or a group that it did not have.
                    wanted = mode & ~((current.uid == uid ? 0 : 0o4000) | (keepsGroup ? 0 : 0o2000))
                }
            }
        }
        guard let permissions = wanted, current.permissions.map({ $0 & 0o7777 }) != permissions else { return }
        do {
            try await chmod(path: path, permissions: permissions)
        } catch let error as SFTPError where error.isServerReply {
            throw SFTPError.serverFailure(
                message: "The server did not allow the permissions of \(target.path) to be kept, so the file was not replaced."
            )
        }
    }

    /// LSTAT, or nil when the server says that nothing has this name.
    private func attributesIfPresent(_ path: String) async throws -> SFTPFileAttributes? {
        do {
            return try await lstat(path: path)
        } catch SFTPError.noSuchFile {
            return nil
        }
    }

    /// Renames `oldPath` to `newPath` only if nothing is there. If the target
    /// exists the call throws `SFTPTargetExistsError` and leaves both files
    /// alone.
    public func renameWithoutReplacing(oldPath: String, newPath: String) async throws {
        // Version 3 lets RENAME fail when the target exists, but some servers
        // replace it, so look first.
        if let existing = try await attributesIfPresent(newPath) {
            // Where the server ignores case, a rename that changes only the
            // case of a name finds the file itself.
            guard oldPath != newPath, oldPath.lowercased() == newPath.lowercased(), existing.mtime != nil,
                  try await lstat(path: oldPath) == existing,
                  try await directoryListsOnlyOldName(oldPath: oldPath, newPath: newPath)
            else { throw SFTPTargetExistsError(path: newPath) }
        }
        do {
            try await rename(oldPath: oldPath, newPath: newPath)
        } catch let error as SFTPError {
            guard case .serverFailure = error, (try? await lstat(path: newPath)) != nil else { throw error }
            throw SFTPTargetExistsError(path: newPath)
        }
    }

    /// True when both paths are in one directory that lists the old name but
    /// not the new one. If the new name can still be looked up, the server
    /// ignores case and both names are one file. Equal attributes do not prove
    /// that, because a copy made with `cp -p` has them too.
    private func directoryListsOnlyOldName(oldPath: String, newPath: String) async throws -> Bool {
        func split(_ path: String) -> (directory: String, name: String) {
            guard let slash = path.lastIndex(of: "/") else { return (".", path) }
            let directory = slash == path.startIndex ? "/" : String(path[..<slash])
            return (directory, String(path[path.index(after: slash)...]))
        }
        let old = split(oldPath)
        let new = split(newPath)
        guard old.directory == new.directory else { return false }
        let names = try await listDirectory(path: old.directory).map(\.filename)
        return names.contains(old.name) && !names.contains(new.name)
    }

    /// Finalises an upload: when the user consented to overwrite the target,
    /// `replace` it, keeping its permissions and following a symbolic link;
    /// otherwise `renameWithoutReplacing`.
    public func moveIntoPlace(oldPath: String, newPath: String, replacing: Bool) async throws {
        if replacing {
            try await replace(oldPath: oldPath, target: replacementTarget(for: newPath))
        } else {
            try await renameWithoutReplacing(oldPath: oldPath, newPath: newPath)
        }
    }

    private func posixRename(oldPath: String, newPath: String) async throws {
        let id = allocateRequestID()
        var payload = ByteBufferAllocator().buffer(capacity: oldPath.utf8.count + newPath.utf8.count + 8)
        SFTPPacket.writeString(oldPath, into: &payload)
        SFTPPacket.writeString(newPath, into: &payload)
        let packet = SFTPPacket.extended(requestID: id, name: Self.posixRenameExtension, payload: Data(payload.readableBytesView))
        _ = try await request(packet, id: id, path: oldPath)
    }

    private func swapReplacing(oldPath: String, newPath: String) async throws {
        let backup = hiddenSiblingPath(for: newPath, tag: "bak")
        do {
            try await rename(oldPath: newPath, newPath: backup)
        } catch let error as SFTPError where error.isServerReply {
            throw error
        } catch {
            // No reply: the server may or may not have moved the original.
            throw SFTPError.serverFailure(
                message: "Replace interrupted (\(error)); the original file may have been moved to \(backup)"
            )
        }
        do {
            try await rename(oldPath: oldPath, newPath: newPath)
        } catch {
            do {
                try await rename(oldPath: backup, newPath: newPath)
            } catch let restoreError {
                throw SFTPError.serverFailure(
                    message: "Replace failed (\(error)); restoring the original also failed (\(restoreError)), so it was kept at \(backup)"
                )
            }
            throw error
        }
        try? await remove(path: backup)
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        fail(SFTPError.channelClosed)
        // Sent, not awaited: a server that no longer answers must not hold the
        // caller, nor the lease that `onClose` gives back.
        channel?.close(mode: .all, promise: nil)
        await onClose?()
    }

    private func request(
        _ packet: SFTPPacket,
        id: UInt32,
        path: String?,
        onWriteFinished: (@Sendable () -> Void)? = nil
    ) async throws -> SFTPPacket {
        try Task.checkCancellation()
        let writer = self.writer
        let opensHandle = switch packet {
        case .open, .opendir: true
        default: false
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = Pending(path: path, opensHandle: opensHandle, continuation: continuation)
                let writeTask = Task {
                    defer { onWriteFinished?() }
                    do {
                        try await writer.write(packet)
                    } catch {
                        // Task closure inherits actor isolation, so no
                        // explicit `await` for an isolated method call.
                        self.failRequest(id: id, error: error)
                    }
                }
                // Track the write task so a cancellation can tear it down
                // before the packet reaches the wire.
                pending[id]?.writeTask = writeTask
            }
        } onCancel: {
            // `onCancel` is a synchronous closure (`@Sendable () -> Void`),
            // so a Task hop is the only way to call into the actor's
            // isolated `cancelRequest(id:)`. Fire-and-forget is correct
            // here — `cancelRequest` is idempotent and the parent's
            // cancellation is already terminal for this request.
            Task {
                await self.cancelRequest(id: id)
            }
        }
    }

    private func failRequest(id: UInt32, error: Error) {
        abandonedOpens.remove(id)
        pending.removeValue(forKey: id)?.continuation.resume(throwing: error)
    }

    private func cancelRequest(id: UInt32) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        entry.writeTask?.cancel()
        if entry.opensHandle {
            abandonedOpens.insert(id)
        }
        entry.continuation.resume(throwing: CancellationError())
    }

    private func failInitialization(_ error: Error) {
        initializeWriteTask = nil
        initializeContinuation?.resume(throwing: error)
        initializeContinuation = nil
    }

    private func allocateRequestID() -> UInt32 {
        let id = nextID
        nextID = nextID == UInt32.max ? 1 : nextID + 1
        return id
    }
}
