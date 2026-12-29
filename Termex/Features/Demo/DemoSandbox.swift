import Foundation

/// The folder that holds the demo server's files, and how it is filled.
///
/// Filling only adds what is missing. A marker is written after everything
/// else, so an interrupted run is finished by the next one, and nothing that
/// is already in the folder is replaced or removed.
struct DemoSandbox: Sendable {
    struct Contents {
        var files: [(path: String, data: Data)]
        var permissions: [String: Int] = [:]
        var emptyFolders: [String] = []
    }

    /// The two kinds of write, so that a test can make one of them fail.
    struct Writer: Sendable {
        var createDirectory: @Sendable (URL) throws -> Void = {
            try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true)
        }
        var write: @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1) }
    }

    /// The terminal, the file browser and transfers prepare the same folder.
    private static let lock = NSLock()

    let rootURL: URL
    var version: String = "1"
    /// Only called when something may be missing, because the samples are large.
    var contents: @Sendable () -> Contents = {
        Contents(
            files: DemoServerContent.files.map { (path: $0.0, data: $0.1) },
            permissions: Dictionary(uniqueKeysWithValues: DemoServerContent.executables),
            emptyFolders: DemoServerContent.emptyFolders
        )
    }
    var writer = Writer()

    static var app: DemoSandbox {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return DemoSandbox(rootURL: base.appendingPathComponent("TermexDemoServer/root", isDirectory: true))
    }

    var homeURL: URL {
        rootURL.appendingPathComponent("home/demo", isDirectory: true)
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

    private var markerURL: URL {
        rootURL.appendingPathComponent(".termex-demo-\(version)")
    }

    /// Files are completed here and then moved, so that a half-written one
    /// never looks like a finished one.
    private var stagingURL: URL {
        rootURL.appendingPathExtension("staging")
    }

    func prepare() throws {
        try Self.lock.withLock {
            let fileManager = FileManager.default
            guard !fileManager.fileExists(atPath: markerURL.path) else { return }

            if fileManager.fileExists(atPath: stagingURL.path) {
                try fileManager.removeItem(at: stagingURL)
            }
            try writer.createDirectory(stagingURL)
            defer { try? fileManager.removeItem(at: stagingURL) }

            let contents = contents()
            try writer.createDirectory(rootURL)
            for (path, data) in contents.files where !isTaken(path) {
                let url = rootURL.appendingPathComponent(path)
                try writer.createDirectory(url.deletingLastPathComponent())
                try add(data, permissions: contents.permissions[path], at: url)
            }
            for path in contents.emptyFolders where !isTaken(path) {
                try writer.createDirectory(rootURL.appendingPathComponent(path, isDirectory: true))
            }
            // Later calls stop at the marker, so nothing may be left to clean up. It is empty and needs no staging.
            try fileManager.removeItem(at: stagingURL)
            try writer.write(Data(), markerURL)
        }
    }

    /// Whether something is at `path` already, or a file is where one of its
    /// folders would be. Either is the user's own and stays.
    private func isTaken(_ path: String) -> Bool {
        var url = rootURL
        for component in path.split(separator: "/") {
            url.appendPathComponent(String(component))
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return false }
            if !isDirectory.boolValue { return true }
        }
        return true
    }

    private func add(_ data: Data, permissions: Int?, at url: URL) throws {
        let staged = stagingURL.appendingPathComponent(UUID().uuidString)
        try writer.write(data, staged)
        if let permissions {
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: staged.path)
        }
        try FileManager.default.moveItem(at: staged, to: url)
    }
}
