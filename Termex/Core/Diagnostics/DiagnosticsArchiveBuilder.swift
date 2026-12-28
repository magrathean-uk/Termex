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

/// What a bundle takes from the main actor, copied so that the slow work can run elsewhere.
private struct DiagnosticsArchiveSnapshot: Sendable {
    let request: DiagnosticsArchiveRequest
    let sessionEvents: [SessionEvent]
    let diagnosticsEntries: [DiagnosticsLogEntry]
    let systemVersion: String
    let deviceModel: String
}

enum DiagnosticsArchiveBuilder {
    private static let bundleDirectoryName = "TermexDiagnostics"
    private static let bundleExtension = "termexdiag"
    private static let bundleRetention: TimeInterval = 7 * 24 * 60 * 60

    /// Blocks the main thread while it redacts; a screen should call `buildArchiveInBackground`.
    /// Tests pass their own `folder` and `now`.
    @MainActor
    static func buildArchive(
        for request: DiagnosticsArchiveRequest,
        in folder: URL? = nil,
        now: Date = Date()
    ) throws -> URL {
        try writeArchive(from: snapshot(for: request), in: folder, now: now)
    }

    /// Redacting a full transcript can take seconds, so only the copy is made on the main actor. When the calling
    /// task is cancelled, no bundle is left behind.
    @MainActor
    static func buildArchiveInBackground(
        for request: DiagnosticsArchiveRequest,
        in folder: URL? = nil,
        now: Date = Date()
    ) async throws -> URL {
        let copied = snapshot(for: request)
        let url = try await Task.detached(priority: .userInitiated) {
            try Self.writeArchive(from: copied, in: folder, now: now)
        }.value
        guard !Task.isCancelled else {
            ExportFolder.remove(url)
            throw CancellationError()
        }
        return url
    }

    @MainActor
    private static func snapshot(for request: DiagnosticsArchiveRequest) -> DiagnosticsArchiveSnapshot {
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
        return DiagnosticsArchiveSnapshot(
            request: request,
            sessionEvents: sessionEvents,
            diagnosticsEntries: diagnosticsEntries,
            systemVersion: UIDevice.current.systemVersion,
            deviceModel: UIDevice.current.model
        )
    }

    private static func writeArchive(from snapshot: DiagnosticsArchiveSnapshot, in base: URL?, now: Date) throws -> URL {
        let base = base ?? archiveBaseURL()
        try cleanupGeneratedArchives(in: base, removeAll: false)
        return try ExportFolder.write(in: base) { folder in
            try writeBundle(from: snapshot, in: folder, now: now)
        }
    }

    private static func writeBundle(from snapshot: DiagnosticsArchiveSnapshot, in folder: URL, now: Date) throws -> URL {
        let request = snapshot.request
        try? Log.flushMirroredLogs()
        let redactedSessionEvents = snapshot.sessionEvents.map(redacted)
        let redactedDiagnosticsEntries = snapshot.diagnosticsEntries.map(redacted)
        let redactedMirroredLogData = redacted(filteredMirroredLogData(serverID: request.serverID))
        let redactedConnectionReport = request.connectionReport.map(redacted)
        let redactedTranscript = redacted(request.transcript)
        let crashDiagnostics = CrashDiagnosticsStore.shared.storedPayloadJSON()
            .compactMap { redactedJSON($0) }
        let manifest = DiagnosticsArchiveManifest(
            generatedAt: now,
            scopeName: redacted(request.scopeName),
            serverID: request.serverID,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown",
            appBuild: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown",
            systemVersion: snapshot.systemVersion,
            deviceModel: snapshot.deviceModel,
            transcriptBytes: redactedTranscript?.count ?? 0,
            sessionEventCount: redactedSessionEvents.count,
            diagnosticsLogCount: redactedDiagnosticsEntries.count,
            mirroredLogBytes: redactedMirroredLogData?.count ?? 0,
            crashDiagnosticCount: crashDiagnostics.count
        )

        let archiveURL = folder
            .appendingPathComponent(archiveName(for: request.scopeName, at: now), isDirectory: true)
        try FileManager.default.createDirectory(at: archiveURL, withIntermediateDirectories: false)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        // Every file goes through one of these two, so that the README lists what is really there.
        var contents: [String] = []
        func add(_ data: Data, as fileName: String, _ description: String) throws {
            try data.write(to: archiveURL.appendingPathComponent(fileName), options: .atomic)
            contents.append("- \(fileName): \(description)")
        }
        func addJSON(_ value: some Encodable, as fileName: String, _ description: String) throws {
            try add(encoder.encode(value), as: fileName, description)
        }

        try addJSON(manifest, as: "manifest.json", "the server or area it is about, app version, device model and system version")
        try addJSON(redactedSessionEvents, as: "session-events.json", "recent session events")
        try addJSON(redactedDiagnosticsEntries, as: "diagnostics-log.json", "recent diagnostics log entries")
        if let redactedMirroredLogData, !redactedMirroredLogData.isEmpty {
            try add(redactedMirroredLogData, as: "app-log.txt", "the app log")
        }

        if let redactedConnectionReport {
            try addJSON(redactedConnectionReport, as: "connection-report.json", "how the connection was set up")
        }

        if let redactedTranscript, !redactedTranscript.isEmpty {
            try add(redactedTranscript, as: "transcript.txt", "what the terminal showed, commands and their output included")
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
            try add(combined, as: "crash-diagnostics.json", "crash and hang reports that the system made for Termex")
        }

        let readme = """
            Termex Diagnostics Bundle

            This bundle stays on this device until you share it. It contains:
            \(contents.joined(separator: "\n"))

            Termex replaces passwords, tokens and private keys that it recognises with a marker.
            Names of servers, host names, addresses and user names are not removed, and a secret in
            an unusual form can remain. Look through the files before you share them.
            """
        try Data(readme.utf8).write(to: archiveURL.appendingPathComponent("README.txt"), options: .atomic)

        return archiveURL
    }

    @MainActor
    static func clearStoredDiagnostics() throws {
        SessionEventStore.shared.clearAll()
        DiagnosticsLogStore.shared.clearAll()
        CrashDiagnosticsStore.shared.clear()
        try? Log.clearMirroredLogs()
        try cleanupGeneratedArchives(in: archiveBaseURL(), removeAll: true)
    }

    private static func archiveBaseURL() -> URL {
        let baseURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return baseURL.appendingPathComponent(bundleDirectoryName, isDirectory: true)
    }

    private static func archiveName(for scopeName: String, at date: Date) -> String {
        let timestamp = ISO8601DateFormatter().string(from: date).replacingOccurrences(of: ":", with: "-")
        return "\(timestamp)-\(safeSlug(scopeName)).\(bundleExtension)"
    }

    private static func safeSlug(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return collapsed.isEmpty ? "diagnostics" : collapsed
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

    /// Redacts a JSON blob as one compact line, so the redactor sees a line that parses as
    /// JSON and stops each value at its string's closing quote; a pretty-printed member line
    /// such as `"reason" : "Cookie: x",` is not JSON on its own and would be masked to its end.
    private static func redactedJSON(_ data: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed),
              let compact = try? JSONSerialization.data(
                  withJSONObject: object, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        else { return redacted(data) }
        return redacted(compact)
    }

    private static func redacted(_ text: String) -> String {
        DiagnosticsRedactor.redact(text)
    }

    private static func filteredMirroredLogData(serverID: UUID?) -> Data? {
        guard let rawData = try? Data(contentsOf: Log.liveLogFileURL),
              !rawData.isEmpty else {
            return nil
        }
        guard let serverID else { return rawData }

        // Decoding never fails. An unreadable byte must not put the lines of other servers in.
        let scopedLines = String(decoding: rawData, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .filter { $0.contains("[server:\(serverID.uuidString)]") }
            .map(String.init)

        guard !scopedLines.isEmpty else { return nil }
        return Data((scopedLines.joined(separator: "\n") + "\n").utf8)
    }

    private static func cleanupGeneratedArchives(in baseURL: URL, removeAll: Bool) throws {
        let fileManager = FileManager.default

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
