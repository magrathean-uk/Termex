import Foundation
import UIKit

struct DiagnosticsArchiveRequest {
    var scopeName: String
    var serverID: UUID?
    var connectionReport: ConnectionReport?
    var transcript: Data?
}

private struct DiagnosticsArchiveManifest: Codable {
    var generatedAt: Date
    var scopeName: String
    var serverID: UUID?
    var appVersion: String
    var appBuild: String
    var systemVersion: String
    var deviceModel: String
    var transcriptBytes: Int
    var sessionEventCount: Int
    var diagnosticsLogCount: Int
}

@MainActor
enum DiagnosticsArchiveBuilder {
    private static let bundleDirectoryName = "TermexDiagnostics"
    private static let bundleExtension = "termexdiag"
    private static let bundleRetention: TimeInterval = 7 * 24 * 60 * 60

    static func buildArchive(for request: DiagnosticsArchiveRequest) throws -> URL {
        try cleanupGeneratedArchives(removeAll: false)

        let sessionEvents: [SessionEvent]
        if let serverID = request.serverID {
            sessionEvents = SessionEventStore.shared.events.filter { $0.serverID == serverID }
        } else {
            sessionEvents = SessionEventStore.shared.events
        }

        let diagnosticsEntries: [DiagnosticsLogEntry]
        if let serverID = request.serverID {
            diagnosticsEntries = DiagnosticsLogStore.shared.entries.filter { $0.serverID == serverID }
        } else {
            diagnosticsEntries = DiagnosticsLogStore.shared.entries
        }
        let manifest = DiagnosticsArchiveManifest(
            generatedAt: Date(),
            scopeName: request.scopeName,
            serverID: request.serverID,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown",
            appBuild: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown",
            systemVersion: UIDevice.current.systemVersion,
            deviceModel: UIDevice.current.model,
            transcriptBytes: request.transcript?.count ?? 0,
            sessionEventCount: sessionEvents.count,
            diagnosticsLogCount: diagnosticsEntries.count
        )

        let archiveURL = archiveBaseURL()
            .appendingPathComponent(archiveName(for: request.scopeName), isDirectory: true)
        try FileManager.default.createDirectory(at: archiveURL, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        try write(
            """
            Termex Diagnostics Bundle

            This bundle stays on-device until you explicitly share it.
            It contains bounded local diagnostics captured by the app:
            - connection report snapshot
            - recent session events
            - recent diagnostics log entries
            - terminal transcript, when available
            """
            ,
            to: archiveURL.appendingPathComponent("README.txt")
        )
        try writeJSON(manifest, named: "manifest.json", encoder: encoder, to: archiveURL)
        try writeJSON(sessionEvents, named: "session-events.json", encoder: encoder, to: archiveURL)
        try writeJSON(diagnosticsEntries, named: "diagnostics-log.json", encoder: encoder, to: archiveURL)

        if let connectionReport = request.connectionReport {
            try writeJSON(connectionReport, named: "connection-report.json", encoder: encoder, to: archiveURL)
        }

        if let transcript = request.transcript, !transcript.isEmpty {
            try transcript.write(to: archiveURL.appendingPathComponent("transcript.txt"), options: .atomic)
        }

        return archiveURL
    }

    static func clearStoredDiagnostics() throws {
        SessionEventStore.shared.clearAll()
        DiagnosticsLogStore.shared.clearAll()
        try cleanupGeneratedArchives(removeAll: true)
    }

    private static func archiveBaseURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(bundleDirectoryName, isDirectory: true)
    }

    private static func archiveName(for scopeName: String) -> String {
        let timestamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        return "\(timestamp)-\(safeSlug(scopeName)).\(bundleExtension)"
    }

    private static func safeSlug(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return collapsed.isEmpty ? "diagnostics" : collapsed
    }

    private static func writeJSON<T: Encodable>(
        _ value: T,
        named fileName: String,
        encoder: JSONEncoder,
        to directory: URL
    ) throws {
        let data = try encoder.encode(value)
        try data.write(to: directory.appendingPathComponent(fileName), options: .atomic)
    }

    private static func write(_ contents: String, to destination: URL) throws {
        try contents.write(to: destination, atomically: true, encoding: .utf8)
    }

    private static func cleanupGeneratedArchives(removeAll: Bool) throws {
        let fileManager = FileManager.default
        let baseURL = archiveBaseURL()

        guard fileManager.fileExists(atPath: baseURL.path) else { return }

        let entries = try fileManager.contentsOfDirectory(
            at: baseURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )

        for entry in entries {
            if removeAll {
                try? fileManager.removeItem(at: entry)
                continue
            }

            let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey])
            let modifiedAt = values?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(modifiedAt) > bundleRetention {
                try? fileManager.removeItem(at: entry)
            }
        }
    }
}
