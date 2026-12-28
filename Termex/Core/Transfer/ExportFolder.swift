import Foundation

/// A folder of its own for each file or bundle that waits for a share sheet. Two windows can export at the same
/// moment, so the readable name alone does not keep their files apart.
enum ExportFolder {
    private static let prefix = "export-"

    /// Creates an empty folder in `base` and returns what `body` writes there. The folder goes when `body` throws.
    static func write(in base: URL, _ body: (URL) throws -> URL) throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: base, withIntermediateDirectories: true)
        let folder = base.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        // Fails when the folder exists, so that no export can write into another.
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            return try body(folder)
        } catch {
            try? fileManager.removeItem(at: folder)
            throw error
        }
    }

    /// Deletes one export with its folder. An item that `write` did not make is deleted alone.
    static func remove(_ item: URL) {
        let folder = item.deletingLastPathComponent()
        let name = folder.lastPathComponent
        let ownsFolder = name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
        try? FileManager.default.removeItem(at: ownsFolder ? folder : item)
    }
}
