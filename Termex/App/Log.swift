import Foundation
import os

/// Centralized logging for Termex
enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "com.magrathean.Termex"
    private static let mirrorQueue = DispatchQueue(label: "com.magrathean.Termex.LogMirror", qos: .utility)
    private static let mirrorSizeLimit = 512 * 1024
    private static let mirrorTrimTarget = 384 * 1024

    static let keyImport = Logger(subsystem: subsystem, category: "KeyImport")
    static let certImport = Logger(subsystem: subsystem, category: "CertImport")
    static let ssh = Logger(subsystem: subsystem, category: "SSH")
    static let session = Logger(subsystem: subsystem, category: "Session")
    static let forward = Logger(subsystem: subsystem, category: "Forward")
    static let diagnostics = Logger(subsystem: subsystem, category: "Diagnostics")
    static let picker = Logger(subsystem: subsystem, category: "DocumentPicker")
    static let general = Logger(subsystem: subsystem, category: "General")

    static var liveLogFileURL: URL {
        let baseURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return baseURL
            .appendingPathComponent("TermexDiagnostics", isDirectory: true)
            .appendingPathComponent("app-log.txt", isDirectory: false)
    }

    /// Takes every line of the app's log. Tests replace it, so that theirs stay out of the app's log.
    static let sink = OSAllocatedUnfairLock<@Sendable (Logger, String, String, String, UUID?) -> Void>(
        initialState: deliver
    )

    static func sshDebug(_ message: String, serverID: UUID? = nil) {
        capture(ssh, category: "SSH", level: "debug", message: message, serverID: serverID)
    }

    static func sshInfo(_ message: String, serverID: UUID? = nil) {
        capture(ssh, category: "SSH", level: "info", message: message, serverID: serverID)
    }

    static func sshError(_ message: String, serverID: UUID? = nil) {
        capture(ssh, category: "SSH", level: "error", message: message, serverID: serverID)
    }

    static func sessionDebug(_ message: String, serverID: UUID? = nil) {
        capture(session, category: "Session", level: "debug", message: message, serverID: serverID)
    }

    static func sessionInfo(_ message: String, serverID: UUID? = nil) {
        capture(session, category: "Session", level: "info", message: message, serverID: serverID)
    }

    static func forwardInfo(_ message: String, serverID: UUID? = nil) {
        capture(forward, category: "Forward", level: "info", message: message, serverID: serverID)
    }

    static func forwardError(_ message: String, serverID: UUID? = nil) {
        capture(forward, category: "Forward", level: "error", message: message, serverID: serverID)
    }

    static func diagnosticsInfo(_ message: String, serverID: UUID? = nil) {
        capture(diagnostics, category: "Diagnostics", level: "info", message: message, serverID: serverID)
    }

    static func diagnosticsError(_ message: String, serverID: UUID? = nil) {
        capture(diagnostics, category: "Diagnostics", level: "error", message: message, serverID: serverID)
    }

    /// Returns when every line that was logged before the call is in the file: the queue writes
    /// them one after the other.
    static func flushMirroredLogs(at fileURL: URL = liveLogFileURL) throws {
        var flushError: Error?
        mirrorQueue.sync {
            do {
                try FileManager.default.createDirectory(
                    at: fileURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
            } catch {
                flushError = error
            }
        }
        if let flushError {
            throw flushError
        }
    }

    static func clearMirroredLogs() throws {
        var clearError: Error?
        mirrorQueue.sync {
            do {
                let fileURL = liveLogFileURL
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    try FileManager.default.removeItem(at: fileURL)
                }
            } catch {
                clearError = error
            }
        }
        if let clearError {
            throw clearError
        }
    }

    private static func capture(_ logger: Logger, category: String, level: String, message: String, serverID: UUID?) {
        let write = sink.withLock { $0 }
        write(logger, category, level, message, serverID)
    }

    private static func deliver(_ logger: Logger, category: String, level: String, message: String, serverID: UUID?) {
        Task { @MainActor in
            DiagnosticsLogStore.shared.record(category: category, level: level, message: message, serverID: serverID)
        }
        mirror(category: category, level: level, message: message, serverID: serverID)
        switch level {
        case "debug":
            logger.debug("\(message, privacy: .public)")
        case "error":
            logger.error("\(message, privacy: .public)")
        default:
            logger.info("\(message, privacy: .public)")
        }
    }

    static func mirror(
        category: String, level: String, message: String, serverID: UUID?, at fileURL: URL = liveLogFileURL
    ) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let serverFragment = serverID?.uuidString ?? "-"
        let line = "[\(timestamp)] [\(level.uppercased())] [\(category)] [server:\(serverFragment)] \(message)\n"
        let lineData = Data(line.utf8)

        mirrorQueue.async {
            do {
                try FileManager.default.createDirectory(
                    at: fileURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if !FileManager.default.fileExists(atPath: fileURL.path) {
                    try Data().write(to: fileURL, options: .atomic)
                }

                let handle = try FileHandle(forWritingTo: fileURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: lineData)
                try trimMirrorIfNeeded(at: fileURL)
            } catch {
                loggerFallback(category: category, message: error.localizedDescription)
            }
        }
    }

    private static func trimMirrorIfNeeded(at url: URL) throws {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard let fileSize = values.fileSize, fileSize > mirrorSizeLimit else { return }

        let data = try Data(contentsOf: url)
        try newestLines(of: data, limit: mirrorTrimTarget).write(to: url, options: .atomic)
    }

    /// The end of the log, from the start of a line. A cut inside a line would leave text without
    /// its server, and one inside a character leaves bytes that are no text.
    static func newestLines(of data: Data, limit: Int) -> Data {
        guard limit > 0 else { return Data() }
        guard data.count > limit else { return data }
        let tail = data.suffix(limit)
        let newline = UInt8(ascii: "\n")
        if data[data.index(before: tail.startIndex)] == newline { return Data(tail) }
        guard let lineEnd = tail.firstIndex(of: newline) else { return Data() }
        return Data(tail[tail.index(after: lineEnd)...])
    }

    private static func loggerFallback(category: String, message: String) {
        general.error("Failed to mirror \(category, privacy: .public) log: \(message, privacy: .public)")
    }
}
