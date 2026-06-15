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
    var mirroredLogBytes: Int
    var crashDiagnosticCount: Int
}

@MainActor
enum DiagnosticsArchiveBuilder {
    private static let bundleDirectoryName = "TermexDiagnostics"
    private static let bundleExtension = "termexdiag"
    private static let bundleRetention: TimeInterval = 7 * 24 * 60 * 60
    private static let genericRedaction = "<redacted>"
    private static let privateKeyRedaction = "<redacted-private-key>"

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
        try? Log.flushMirroredLogs()
        let redactedSessionEvents = sessionEvents.map(redacted)
        let redactedDiagnosticsEntries = diagnosticsEntries.map(redacted)
        let redactedMirroredLogData = redacted(filteredMirroredLogData(serverID: request.serverID))
        let redactedConnectionReport = request.connectionReport.map(redacted)
        let redactedTranscript = redacted(request.transcript)
        let crashDiagnostics = CrashDiagnosticsStore.shared.storedPayloadJSON()
            .compactMap { redacted($0) }
        let manifest = DiagnosticsArchiveManifest(
            generatedAt: Date(),
            scopeName: request.scopeName,
            serverID: request.serverID,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown",
            appBuild: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown",
            systemVersion: UIDevice.current.systemVersion,
            deviceModel: UIDevice.current.model,
            transcriptBytes: redactedTranscript?.count ?? 0,
            sessionEventCount: redactedSessionEvents.count,
            diagnosticsLogCount: redactedDiagnosticsEntries.count,
            mirroredLogBytes: redactedMirroredLogData?.count ?? 0,
            crashDiagnosticCount: crashDiagnostics.count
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
        try writeJSON(redactedSessionEvents, named: "session-events.json", encoder: encoder, to: archiveURL)
        try writeJSON(redactedDiagnosticsEntries, named: "diagnostics-log.json", encoder: encoder, to: archiveURL)
        if let redactedMirroredLogData, !redactedMirroredLogData.isEmpty {
            try redactedMirroredLogData.write(to: archiveURL.appendingPathComponent("app-log.txt"), options: .atomic)
        }

        if let redactedConnectionReport {
            try writeJSON(redactedConnectionReport, named: "connection-report.json", encoder: encoder, to: archiveURL)
        }

        if let redactedTranscript, !redactedTranscript.isEmpty {
            try redactedTranscript.write(to: archiveURL.appendingPathComponent("transcript.txt"), options: .atomic)
        }

        if !crashDiagnostics.isEmpty {
            // Wrap the per-payload JSON blobs into one array document.
            var combined = Data("[\n".utf8)
            for (index, blob) in crashDiagnostics.enumerated() {
                combined.append(blob)
                let separator = index == crashDiagnostics.count - 1 ? "\n" : ",\n"
                combined.append(Data(separator.utf8))
            }
            combined.append(Data("]\n".utf8))
            try combined.write(to: archiveURL.appendingPathComponent("crash-diagnostics.json"), options: .atomic)
        }

        return archiveURL
    }

    static func clearStoredDiagnostics() throws {
        SessionEventStore.shared.clearAll()
        DiagnosticsLogStore.shared.clearAll()
        CrashDiagnosticsStore.shared.clear()
        try? Log.clearMirroredLogs()
        try cleanupGeneratedArchives(removeAll: true)
    }

    private static func archiveBaseURL() -> URL {
        let baseURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return baseURL.appendingPathComponent(bundleDirectoryName, isDirectory: true)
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

    private static func redacted(_ event: SessionEvent) -> SessionEvent {
        var copy = event
        copy.message = redacted(copy.message)
        return copy
    }

    private static func redacted(_ entry: DiagnosticsLogEntry) -> DiagnosticsLogEntry {
        var copy = entry
        copy.message = redacted(copy.message)
        return copy
    }

    private static func redacted(_ report: ConnectionReport) -> ConnectionReport {
        ConnectionReport(
            serverName: redacted(report.serverName),
            effectiveHost: redacted(report.effectiveHost),
            authSummary: redacted(report.authSummary),
            proxySummary: redacted(report.proxySummary),
            configSummary: redacted(report.configSummary),
            identitySummary: redacted(report.identitySummary),
            keepAliveSummary: redacted(report.keepAliveSummary),
            lastStatus: redacted(report.lastStatus),
            lastError: report.lastError.map(redacted)
        )
    }

    private static func redacted(_ data: Data?) -> Data? {
        guard let data, !data.isEmpty else { return data }
        let text = String(decoding: data, as: UTF8.self)
        return Data(redacted(text).utf8)
    }

    private static func redacted(_ text: String) -> String {
        var output = text
        output = replacing(
            pattern: #"(?is)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
            template: privateKeyRedaction,
            in: output
        )
        output = replacing(
            pattern: #"(?i)(authorization:\s*(?:bearer|basic)\s+)\S+"#,
            template: "$1\(genericRedaction)",
            in: output
        )
        output = replacing(
            pattern: #"(?im)\b(cookie|set-cookie|x-api-key)(\s*:\s*)([^\r\n]+)"#,
            template: "$1$2\(genericRedaction)",
            in: output
        )
        output = replacing(
            pattern: #"(?i)\b(password|passphrase|token|secret|api[-_]?key)(\s*[:=]\s*)([^\s]+)"#,
            template: "$1$2\(genericRedaction)",
            in: output
        )
        return output
    }

    private static func replacing(pattern: String, template: String, in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func filteredMirroredLogData(serverID: UUID?) -> Data? {
        guard let rawData = try? Data(contentsOf: Log.liveLogFileURL),
              !rawData.isEmpty else {
            return nil
        }
        guard let serverID else { return rawData }
        guard let rawText = String(data: rawData, encoding: .utf8) else { return rawData }

        let scopedLines = rawText
            .split(whereSeparator: \.isNewline)
            .filter { $0.contains("[server:\(serverID.uuidString)]") }
            .map(String.init)

        guard !scopedLines.isEmpty else { return nil }
        return Data((scopedLines.joined(separator: "\n") + "\n").utf8)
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
                do {
                    try fileManager.removeItem(at: entry)
                } catch {
                    Log.diagnosticsError("Failed to remove diagnostics bundle \(entry.lastPathComponent): \(error.localizedDescription)")
                }
                continue
            }

            let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey])
            let modifiedAt = values?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(modifiedAt) > bundleRetention {
                do {
                    try fileManager.removeItem(at: entry)
                } catch {
                    Log.diagnosticsError("Failed to prune diagnostics bundle \(entry.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
    }
}
