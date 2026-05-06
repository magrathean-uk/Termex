import Crypto
import Foundation

public struct SFTPClient: Sendable {
    public static let defaultChunkSize = 32 * 1024
    public static let defaultInFlightWindow = 32

    public struct Progress: Equatable, Sendable {
        public let bytesTransferred: UInt64
        public let bytesTotal: UInt64

        public init(bytesTransferred: UInt64, bytesTotal: UInt64) {
            self.bytesTransferred = bytesTransferred
            self.bytesTotal = bytesTotal
        }
    }

    private let session: SFTPSession

    public init(session: SFTPSession) {
        self.session = session
    }

    @discardableResult
    public func upload(
        localURL: URL,
        remotePath: String,
        chunkSize: Int = Self.defaultChunkSize,
        inFlightWindow: Int = Self.defaultInFlightWindow,
        progress: (Progress) -> Void = { _ in }
    ) async throws -> String {
        let tmpPath = temporaryRemotePath(for: remotePath)
        let handle = try await session.openHandle(path: tmpPath, flags: [.write, .create, .truncate])
        let file = try FileHandle(forReadingFrom: localURL)
        let total = try localByteCount(localURL)
        var hasher = SHA256()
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
                    hasher.update(data: chunk)
                    group.addTask { [session] in
                        try await session.write(handle: handle, offset: chunkOffset, data: chunk)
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
            try await session.rename(oldPath: tmpPath, newPath: remotePath)
            return hasher.finalize().hexString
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

    @discardableResult
    public func uploadResumable(
        localURL: URL,
        remotePath: String,
        temporaryRemotePath: String,
        resumeOffset: UInt64,
        chunkSize: Int = Self.defaultChunkSize,
        progress: (Progress) -> Void = { _ in }
    ) async throws -> String {
        let flags: SFTPOpenFlags = resumeOffset > 0 ? [.write, .create] : [.write, .create, .truncate]
        let handle = try await session.openHandle(path: temporaryRemotePath, flags: flags)
        let file = try FileHandle(forReadingFrom: localURL)
        let total = try localByteCount(localURL)
        var offset = resumeOffset
        var closedHandle = false

        do {
            if resumeOffset > 0 {
                try file.seek(toOffset: resumeOffset)
            }
            while true {
                try Task.checkCancellation()
                let chunk = try file.read(upToCount: chunkSize) ?? Data()
                if chunk.isEmpty { break }
                try await session.write(handle: handle, offset: offset, data: chunk)
                offset += UInt64(chunk.count)
                progress(.init(bytesTransferred: offset, bytesTotal: total))
            }
            try? file.close()
            try await session.close(handle: handle)
            closedHandle = true
            try await session.rename(oldPath: temporaryRemotePath, newPath: remotePath)
            return try hashLocalFile(localURL)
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
    public func upload(
        local: URL,
        remoteFinal: String,
        chunkSize: Int = Self.defaultChunkSize,
        inFlightWindow: Int = Self.defaultInFlightWindow,
        progress: (Progress) -> Void = { _ in }
    ) async throws -> String {
        try await upload(
            localURL: local,
            remotePath: remoteFinal,
            chunkSize: chunkSize,
            inFlightWindow: inFlightWindow,
            progress: progress
        )
    }

    @discardableResult
    public func download(
        remotePath: String,
        localURL: URL,
        chunkSize: Int = Self.defaultChunkSize,
        progress: (Progress) -> Void = { _ in }
    ) async throws -> String {
        let attrs = try await session.stat(path: remotePath)
        let total = attrs.size ?? 0
        let handle = try await session.openHandle(path: remotePath, flags: [.read])
        let tmpURL = localURL.deletingLastPathComponent()
            .appendingPathComponent(".termex-tmp-\(UUID().uuidString)-\(localURL.lastPathComponent)")
        FileManager.default.createFile(atPath: tmpURL.path, contents: nil)
        let file = try FileHandle(forWritingTo: tmpURL)
        var hasher = SHA256()
        var offset: UInt64 = 0
        var closedHandle = false

        do {
            while true {
                do {
                    try Task.checkCancellation()
                    let chunk = try await session.read(handle: handle, offset: offset, length: UInt32(chunkSize))
                    if chunk.isEmpty { break }
                    try file.write(contentsOf: chunk)
                    hasher.update(data: chunk)
                    offset += UInt64(chunk.count)
                    progress(.init(bytesTransferred: offset, bytesTotal: total))
                } catch SFTPError.endOfFile {
                    break
                }
            }
            try? file.close()
            try await session.close(handle: handle)
            closedHandle = true
            if FileManager.default.fileExists(atPath: localURL.path) {
                try FileManager.default.removeItem(at: localURL)
            }
            try FileManager.default.moveItem(at: tmpURL, to: localURL)
            return hasher.finalize().hexString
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

    @discardableResult
    public func downloadResumable(
        remotePath: String,
        localURL: URL,
        temporaryLocalURL: URL,
        resumeOffset: UInt64,
        chunkSize: Int = Self.defaultChunkSize,
        progress: (Progress) -> Void = { _ in }
    ) async throws -> String {
        let attrs = try await session.stat(path: remotePath)
        let total = attrs.size ?? 0
        let handle = try await session.openHandle(path: remotePath, flags: [.read])
        if !FileManager.default.fileExists(atPath: temporaryLocalURL.path) {
            FileManager.default.createFile(atPath: temporaryLocalURL.path, contents: nil)
        }
        let file = try FileHandle(forWritingTo: temporaryLocalURL)
        var offset = resumeOffset
        var closedHandle = false

        do {
            try file.seekToEnd()
            while true {
                do {
                    try Task.checkCancellation()
                    let chunk = try await session.read(handle: handle, offset: offset, length: UInt32(chunkSize))
                    if chunk.isEmpty { break }
                    try file.write(contentsOf: chunk)
                    offset += UInt64(chunk.count)
                    progress(.init(bytesTransferred: offset, bytesTotal: total))
                } catch SFTPError.endOfFile {
                    break
                }
            }
            try? file.close()
            try await session.close(handle: handle)
            closedHandle = true
            if FileManager.default.fileExists(atPath: localURL.path) {
                try FileManager.default.removeItem(at: localURL)
            }
            try FileManager.default.moveItem(at: temporaryLocalURL, to: localURL)
            return try hashLocalFile(localURL)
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
        remote: String,
        localFinal: URL,
        chunkSize: Int = Self.defaultChunkSize,
        progress: (Progress) -> Void = { _ in }
    ) async throws -> String {
        try await download(remotePath: remote, localURL: localFinal, chunkSize: chunkSize, progress: progress)
    }

    public func stat(path: String) async throws -> SFTPFileAttributes {
        try await session.stat(path: path)
    }

    public func realpath(_ path: String) async throws -> String {
        try await session.realpath(path)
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

    private func hashLocalFile(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hasher = SHA256()
        while true {
            let chunk = try file.read(upToCount: Self.defaultChunkSize) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().hexString
    }

    private func bestEffort(_ operation: @escaping @Sendable () async throws -> Void) async {
        _ = try? await Task {
            try await operation()
        }.value
    }
}

private extension Digest {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
