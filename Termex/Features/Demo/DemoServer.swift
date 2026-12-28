import CryptoKit
import Foundation
import SSHCore

/// The simulated server behind demo mode. It lives in a sandbox folder in the
/// app container, so the terminal, the SFTP browser and transfers all work on
/// the same files without any network connection.
enum DemoServer {
    static let hostname = "demo.termex.app"
    static let username = "demo"
    static let machineName = "demo-server"
    static let remoteHome = "/home/demo"
}

/// The folder that holds the demo server's files. The app has one, tests make
/// their own, so that they never touch it.
struct DemoSandbox: Sendable {
    /// Everything in this folder belongs to the sandbox, which can replace it.
    let rootURL: URL

    private static let version = "1"

    static var app: DemoSandbox {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return DemoSandbox(rootURL: base.appendingPathComponent("TermexDemoServer/root", isDirectory: true))
    }

    var homeURL: URL {
        rootURL.appendingPathComponent("home/demo", isDirectory: true)
    }

    /// Creates the sample filesystem once. Later runs keep whatever the
    /// reviewer created, renamed or uploaded.
    @discardableResult
    func prepare(fileManager: FileManager = .default) -> URL {
        let marker = rootURL.appendingPathComponent(".termex-demo-\(Self.version)")
        if fileManager.fileExists(atPath: marker.path) {
            return homeURL
        }
        try? fileManager.removeItem(at: rootURL)
        for (path, contents) in DemoServerContent.files {
            let url = rootURL.appendingPathComponent(path)
            try? fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fileManager.createFile(atPath: url.path, contents: contents)
        }
        for (path, mode) in DemoServerContent.executables {
            try? fileManager.setAttributes(
                [.posixPermissions: mode],
                ofItemAtPath: rootURL.appendingPathComponent(path).path
            )
        }
        for folder in DemoServerContent.emptyFolders {
            try? fileManager.createDirectory(
                at: rootURL.appendingPathComponent(folder, isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        fileManager.createFile(atPath: marker.path, contents: Data())
        return homeURL
    }

    /// Maps a remote path (`/home/demo/x`, `~/x`, `x`) onto the sandbox.
    func localURL(forRemotePath remotePath: String) throws -> URL {
        let trimmed = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let absolute: String
        if trimmed.isEmpty || trimmed == "." || trimmed == "~" {
            absolute = DemoServer.remoteHome
        } else if trimmed.hasPrefix("~/") {
            absolute = DemoServer.remoteHome + "/" + trimmed.dropFirst(2)
        } else if trimmed.hasPrefix("/") {
            absolute = trimmed
        } else {
            absolute = DemoServer.remoteHome + "/" + trimmed
        }
        let root = rootURL.standardizedFileURL
        let url = root.appendingPathComponent(String(absolute.drop { $0 == "/" })).standardizedFileURL
        guard url.path == root.path || url.path.hasPrefix(root.path + "/") else {
            throw DemoServerError.permissionDenied(remotePath)
        }
        return url
    }

    func remotePath(for url: URL) -> String {
        let root = rootURL.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(root + "/") else { return "/" }
        return "/" + path.dropFirst(root.count + 1)
    }
}

extension DemoServer {
    static func makeTerminalSession(in sandbox: DemoSandbox = .app) -> LocalTerminalTransportSession {
        sandbox.prepare()
        let shell = LocalTerminalSession(
            rootURL: sandbox.rootURL,
            homeURL: sandbox.homeURL,
            username: username,
            shellName: "bash"
        )
        let commands = DemoShellCommands()
        return LocalTerminalTransportSession(
            shell: shell,
            banner: DemoServerContent.banner,
            prompt: { shell in
                "\u{1B}[1;32m\(username)@\(machineName)\u{1B}[0m:\u{1B}[1;34m\(shell.currentDirectoryPath)\u{1B}[0m$ "
            },
            commandHandler: { shell, line in commands.run(line, in: shell) }
        )
    }

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func attributes(for url: URL, fileManager: FileManager = .default) throws -> SFTPFileAttributes {
        let values = try fileManager.attributesOfItem(atPath: url.path)
        let isDirectory = (values[.type] as? FileAttributeType) == .typeDirectory
        let mode = (values[.posixPermissions] as? NSNumber)?.uint32Value ?? (isDirectory ? 0o755 : 0o644)
        let modified = (values[.modificationDate] as? Date) ?? Date()
        return SFTPFileAttributes(
            size: (values[.size] as? NSNumber)?.uint64Value ?? 0,
            uid: 1000,
            gid: 1000,
            permissions: (isDirectory ? 0o040000 : 0o100000) | (mode & 0o7777),
            atime: UInt32(modified.timeIntervalSince1970),
            mtime: UInt32(modified.timeIntervalSince1970)
        )
    }
}

enum DemoServerError: LocalizedError, CustomStringConvertible {
    case noSuchFile(String)
    case permissionDenied(String)
    case notEmpty(String)

    var errorDescription: String? { description }

    var description: String {
        switch self {
        case .noSuchFile(let path):
            return "No such file or directory: \(path)"
        case .permissionDenied(let path):
            return "Permission denied: \(path)"
        case .notEmpty(let path):
            return "Directory not empty: \(path)"
        }
    }
}

// MARK: - SFTP browser

final class DemoRemoteFileBrowserBackend: RemoteFileBrowserBackend, @unchecked Sendable {
    private let sandbox: DemoSandbox
    private let fileManager = FileManager.default

    init(sandbox: DemoSandbox = .app) {
        self.sandbox = sandbox
        sandbox.prepare()
    }

    func homeDirectory() async throws -> String {
        DemoServer.remoteHome
    }

    func listDirectory(_ path: String) async throws -> [SFTPClient.DirectoryEntry] {
        let url = try existingURL(path)
        let remoteBase = sandbox.remotePath(for: url)
        return try fileManager.contentsOfDirectory(atPath: url.path)
            .filter { !$0.hasPrefix(".termex-demo") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { name in
                let childURL = url.appendingPathComponent(name)
                let attrs = try DemoServer.attributes(for: childURL)
                let isDirectory = (attrs.permissions ?? 0) & 0o170000 == 0o040000
                let childPath = remoteBase == "/" ? "/" + name : remoteBase + "/" + name
                return SFTPClient.DirectoryEntry(
                    filename: name,
                    path: childPath,
                    longname: DemoShellCommands.longListingLine(name: name, attrs: attrs),
                    attrs: attrs,
                    kind: isDirectory ? .directory : .file
                )
            }
    }

    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile {
        let data = try Data(contentsOf: try existingURL(path))
        return RemoteEditDraft.LoadedFile(contents: data, hash: DemoServer.sha256Hex(of: data))
    }

    func saveFile(path: String, contents: Data) async throws -> String {
        let url = try sandbox.localURL(forRemotePath: path)
        try contents.write(to: url, options: .atomic)
        return DemoServer.sha256Hex(of: contents)
    }

    func saveNewFile(path: String, contents: Data) async throws -> String {
        let url = try sandbox.localURL(forRemotePath: path)
        guard !fileManager.fileExists(atPath: url.path) else {
            throw RemoteFileAlreadyExistsError(path: path)
        }
        return try await saveFile(path: path, contents: contents)
    }

    func createDirectory(path: String) async throws {
        try fileManager.createDirectory(at: try sandbox.localURL(forRemotePath: path), withIntermediateDirectories: false)
    }

    func rename(oldPath: String, newPath: String) async throws {
        try fileManager.moveItem(
            at: try existingURL(oldPath),
            to: try sandbox.localURL(forRemotePath: newPath)
        )
    }

    func removeFile(path: String) async throws {
        try fileManager.removeItem(at: try existingURL(path))
    }

    func removeDirectory(path: String) async throws {
        let url = try existingURL(path)
        guard try fileManager.contentsOfDirectory(atPath: url.path).isEmpty else {
            throw DemoServerError.notEmpty(path)
        }
        try fileManager.removeItem(at: url)
    }

    func chmod(path: String, permissions: UInt32) async throws {
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: permissions & 0o7777)],
            ofItemAtPath: try existingURL(path).path
        )
    }

    func close() async {}

    private func existingURL(_ path: String) throws -> URL {
        let url = try sandbox.localURL(forRemotePath: path)
        guard fileManager.fileExists(atPath: url.path) else {
            throw DemoServerError.noSuchFile(path)
        }
        return url
    }
}

// MARK: - Transfers

final class DemoTransferBackend: TransferBackend, @unchecked Sendable {
    private let sandbox: DemoSandbox
    private let fileManager = FileManager.default
    /// Small chunks with a pause, so progress stays on screen long enough to
    /// see (about five seconds for the 2 MB sample archive).
    private let chunkSize = 64 * 1024
    private let chunkDelay: UInt64 = 150_000_000

    init(sandbox: DemoSandbox = .app) {
        self.sandbox = sandbox
        sandbox.prepare()
    }

    func homeDirectory() async throws -> String {
        DemoServer.remoteHome
    }

    func remoteExists(_ path: String) async throws -> Bool {
        fileManager.fileExists(atPath: try sandbox.localURL(forRemotePath: path).path)
    }

    func remoteIsDirectory(_ path: String) async throws -> Bool {
        var isDirectory: ObjCBool = false
        let url = try sandbox.localURL(forRemotePath: path)
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw DemoServerError.noSuchFile(path)
        }
        return isDirectory.boolValue
    }

    func remoteFileSize(_ path: String) async throws -> UInt64? {
        let url = try sandbox.localURL(forRemotePath: path)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return try DemoServer.attributes(for: url).size
    }

    func uploadFile(
        local: URL,
        remoteFinal: String,
        temporaryRemote: String,
        resumeOffset: UInt64,
        overwrite: Bool,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> UploadTransferResult {
        let finalURL = try sandbox.localURL(forRemotePath: remoteFinal)
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: local.path, isDirectory: &isDirectory), isDirectory.boolValue {
            if fileManager.fileExists(atPath: finalURL.path) {
                guard overwrite else { throw SFTPTargetExistsError(path: remoteFinal) }
                try fileManager.removeItem(at: finalURL)
            }
            try fileManager.copyItem(at: local, to: finalURL)
            progress(1, 1)
            return UploadTransferResult(localHash: "", verification: .toolUnavailable)
        }

        let temporaryURL = try sandbox.localURL(forRemotePath: temporaryRemote)
        let hash = try await copy(from: local, to: temporaryURL, resumeOffset: resumeOffset, progress: progress)
        if fileManager.fileExists(atPath: finalURL.path) {
            guard overwrite else { throw SFTPTargetExistsError(path: remoteFinal) }
            try fileManager.removeItem(at: finalURL)
        }
        try fileManager.moveItem(at: temporaryURL, to: finalURL)
        return UploadTransferResult(localHash: hash, verification: .verified)
    }

    func downloadFile(
        remote: String,
        localFinal: URL,
        temporaryLocal: URL,
        resumeOffset: UInt64,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> String {
        let source = try sandbox.localURL(forRemotePath: remote)
        guard fileManager.fileExists(atPath: source.path) else {
            throw DemoServerError.noSuchFile(remote)
        }
        if try isSandboxDirectory(remote) {
            if fileManager.fileExists(atPath: localFinal.path) {
                try fileManager.removeItem(at: localFinal)
            }
            try fileManager.copyItem(at: source, to: localFinal)
            progress(1, 1)
            return ""
        }
        let hash = try await copy(from: source, to: temporaryLocal, resumeOffset: resumeOffset, progress: progress)
        if fileManager.fileExists(atPath: localFinal.path) {
            try fileManager.removeItem(at: localFinal)
        }
        try fileManager.moveItem(at: temporaryLocal, to: localFinal)
        return hash
    }

    func verify(remotePath: String, expectedLocalHex: String) async throws -> IntegrityVerifier.Outcome {
        let remoteHash = try DemoServer.sha256Hex(ofFileAt: try sandbox.localURL(forRemotePath: remotePath))
        return remoteHash == expectedLocalHex ? .verified : .mismatch(local: expectedLocalHex, remote: remoteHash)
    }

    func removeRemoteTemporary(_ path: String) async {
        guard let url = try? sandbox.localURL(forRemotePath: path) else { return }
        try? fileManager.removeItem(at: url)
    }

    func close() async {}

    private func isSandboxDirectory(_ path: String) throws -> Bool {
        var isDirectory: ObjCBool = false
        let url = try sandbox.localURL(forRemotePath: path)
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Copies `source` into `destination` from `resumeOffset` and returns the
    /// SHA-256 of the whole file.
    private func copy(
        from source: URL,
        to destination: URL,
        resumeOffset: UInt64,
        progress: @Sendable (UInt64, UInt64) -> Void
    ) async throws -> String {
        let total = (try fileManager.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.uint64Value ?? 0
        let existing = (try? fileManager.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.uint64Value ?? 0
        let offset = resumeOffset > 0 && resumeOffset <= existing ? resumeOffset : 0
        if offset == 0 {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            fileManager.createFile(atPath: destination.path, contents: Data())
        }

        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: destination)
        defer { try? writer.close() }
        try reader.seek(toOffset: offset)
        try writer.truncate(atOffset: offset)

        var transferred = offset
        progress(transferred, total)
        while let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty {
            try Task.checkCancellation()
            try writer.write(contentsOf: chunk)
            transferred += UInt64(chunk.count)
            progress(transferred, total)
            try await Task.sleep(nanoseconds: chunkDelay)
        }
        progress(total, total)
        try writer.close()
        return try DemoServer.sha256Hex(ofFileAt: destination)
    }
}
