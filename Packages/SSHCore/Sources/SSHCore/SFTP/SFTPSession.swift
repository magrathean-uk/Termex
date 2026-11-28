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

public actor SFTPSession {
    private struct Pending {
        let path: String?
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
    private var closed = false
    /// Extensions the server advertised in its VERSION packet.
    private var serverExtensions: [String: String] = [:]

    static let posixRenameExtension = "posix-rename@openssh.com"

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
            guard let pendingRequest = pending.removeValue(forKey: id) else { return }
            if let error = SFTPError.status(code, message: message, path: pendingRequest.path) {
                pendingRequest.continuation.resume(throwing: error)
            } else {
                pendingRequest.continuation.resume(returning: packet)
            }
        case .handle(let id, _), .data(let id, _), .name(let id, _), .attrs(let id, _):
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
        let id = allocateRequestID()
        let response = try await request(.readdir(requestID: id, handle: handle.rawValue), id: id, path: nil)
        guard case .name(_, let items) = response else {
            throw SFTPError.unexpectedPacket
        }
        return items
    }

    public func listDirectory(path: String) async throws -> [SFTPNameItem] {
        let handle = try await openDirectory(path: path)
        var items: [SFTPNameItem] = []
        do {
            while true {
                do {
                    items.append(contentsOf: try await readDirectory(handle: handle))
                } catch SFTPError.endOfFile {
                    break
                }
            }
            try await close(handle: handle)
            return items
        } catch {
            try? await close(handle: handle)
            throw error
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

    /// Renames `oldPath` onto `newPath` only if nothing is there (plain v3
    /// RENAME, which refuses an existing target). If the target exists the
    /// call throws `SFTPTargetExistsError` and leaves both files alone.
    public func renameWithoutReplacing(oldPath: String, newPath: String) async throws {
        do {
            try await rename(oldPath: oldPath, newPath: newPath)
        } catch let error as SFTPError {
            guard case .serverFailure = error, (try? await lstat(path: newPath)) != nil else { throw error }
            throw SFTPTargetExistsError(path: newPath)
        }
    }

    /// Finalises an upload: `replace` when the user consented to overwrite
    /// the target, otherwise `renameWithoutReplacing`.
    public func moveIntoPlace(oldPath: String, newPath: String, replacing: Bool) async throws {
        if replacing {
            try await replace(oldPath: oldPath, newPath: newPath)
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
        try? await channel?.close(mode: .all).get()
        await onClose?()
    }

    private func request(_ packet: SFTPPacket, id: UInt32, path: String?) async throws -> SFTPPacket {
        try Task.checkCancellation()
        let writer = self.writer
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = Pending(path: path, continuation: continuation)
                let writeTask = Task {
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
        pending.removeValue(forKey: id)?.continuation.resume(throwing: error)
    }

    private func cancelRequest(id: UInt32) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        entry.writeTask?.cancel()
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
