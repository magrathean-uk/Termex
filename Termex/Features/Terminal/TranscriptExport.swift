import Foundation

/// The transcript file that the share sheet hands over. It is not redacted, so it stays no longer than needed.
enum TranscriptExport {
    static var folder: URL {
        URL.cachesDirectory.appending(path: "TermexExports", directoryHint: .isDirectory)
    }

    /// The caller deletes the file when the share sheet has closed.
    static func write(_ transcript: Data, fileName: String, in folder: URL = folder) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: fileName, directoryHint: .notDirectory)
        try transcript.write(to: file, options: [.atomic, .completeFileProtection])
        return file
    }

    /// Deletes what is left when the app ended while the share sheet was open. For the start of the app, when no
    /// share sheet can be using a file.
    static func removeLeftovers(in folder: URL = folder) {
        try? FileManager.default.removeItem(at: folder)
    }
}
