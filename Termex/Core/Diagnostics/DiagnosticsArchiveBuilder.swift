import Foundation
import os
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
    let readMirroredLog: @Sendable () -> Data?
    let readCrashDiagnostics: @Sendable () -> [Data]
    let systemVersion: String
    let deviceModel: String
    /// How often the diagnostics had been deleted when this was copied.
    let deletionCount: Int
    let deletions: OSAllocatedUnfairLock<Int>
}

/// A redacted bundle that is still in memory only.
private struct PreparedDiagnosticsArchive: Sendable {
    struct File: Sendable {
        let name: String
        let data: Data
    }

    let name: String
    let files: [File]
    let deletionCount: Int
    let deletions: OSAllocatedUnfairLock<Int>
}

/// The user deleted the diagnostics while a bundle with a copy of them was being made.
struct DiagnosticsDeletedMeanwhileError: LocalizedError {
    var errorDescription: String? {
        "The local diagnostics were deleted while the bundle was being prepared. Share them again to make a new one."
    }
}

/// Some of the stored diagnostics are still there. Everything else is deleted.
struct DiagnosticsDeletionError: LocalizedError {
    let reasons: [String]

    var errorDescription: String? {
        "Some files are still there. Try again. " + reasons.joined(separator: " ")
    }
}

enum DiagnosticsArchiveBuilder {
    private static let bundleDirectoryName = "TermexDiagnostics"
    private static let bundleExtension = "termexdiag"
    private static let bundleRetention: TimeInterval = 7 * 24 * 60 * 60
    /// Goes up with every deletion, so that a bundle made from an older copy is not handed out.
    private static let liveDeletions = OSAllocatedUnfairLock(initialState: 0)

    /// Isolated inputs for bundles built from an independent diagnostic fixture.
    struct Inputs: Sendable {
        var sessionEvents: [SessionEvent] = []
        var diagnosticsEntries: [DiagnosticsLogEntry] = []
        var readMirroredLog: @Sendable () -> Data? = { nil }
        var readCrashDiagnostics: @Sendable () -> [Data] = { [] }

        /// Copies of the same inputs share a deletion history. Independent stores do not.
        var deletions = OSAllocatedUnfairLock(initialState: 0)

        /// Use the same readers for the app and for a private log and crash store.
        static func stored(
            logURL: URL = Log.liveLogFileURL,
            crashes: CrashDiagnosticsStore = .shared
        ) -> Self {
            Self(
                readMirroredLog: {
                    try? Log.flushMirroredLogs(at: logURL)
                    return try? Data(contentsOf: logURL)
                },
                readCrashDiagnostics: { crashes.storedPayloadJSON() }
            )
        }
    }

    @MainActor
    private static var liveInputs: Inputs {
        var inputs = Inputs.stored()
        inputs.deletions = liveDeletions
        inputs.sessionEvents = SessionEventStore.shared.events
        inputs.diagnosticsEntries = DiagnosticsLogStore.shared.entries
        return inputs
    }

    /// Where tests can hold a bundle that is made in the background.
    enum BuildStep: Sendable {
        case redacted
        case written
    }

    /// Blocks the main thread while it redacts; a screen should call `buildArchiveInBackground`.
    /// Tests pass their own `folder` and `now`.
    @MainActor
    static func buildArchive(
        for request: DiagnosticsArchiveRequest,
        in folder: URL? = nil,
        now: Date = Date()
    ) throws -> URL {
        try write(prepareArchive(from: snapshot(for: request), now: now), in: folder ?? archiveBaseURL())
    }

    @MainActor
    static func buildArchive(
        for request: DiagnosticsArchiveRequest,
        in folder: URL,
        inputs: Inputs,
        now: Date = Date()
    ) throws -> URL {
        try write(prepareArchive(from: snapshot(for: request, inputs: inputs), now: now), in: folder)
    }

    /// Redacting a full transcript can take seconds, so only the copy is made on the main actor. No bundle is left
    /// behind when the calling task is cancelled or the diagnostics are deleted meanwhile. Each deletion applies only
    /// to the inputs whose stores were cleared.
    @MainActor
    static func buildArchiveInBackground(
        for request: DiagnosticsArchiveRequest,
        in folder: URL? = nil,
        inputs: Inputs? = nil,
        now: Date = Date(),
        after: @escaping @Sendable (BuildStep) async -> Void = { _ in }
    ) async throws -> URL {
        let copied = snapshot(for: request, inputs: inputs)
        let url = try await Task.detached(priority: .userInitiated) {
            let prepared = try Self.prepareArchive(from: copied, now: now)
            await after(.redacted)
            let url = try Self.write(prepared, in: folder ?? Self.archiveBaseURL())
            await after(.written)
            return url
        }.value
        do {
            try Task.checkCancellation()
            // Diagnostics are deleted on the main actor, so nothing can come between this and the caller.
            // A deletion after the write has removed the files already.
            if copied.deletions.withLock({ $0 }) != copied.deletionCount {
                throw DiagnosticsDeletedMeanwhileError()
            }
        } catch {
            ExportFolder.remove(url)
            throw error
        }
        return url
    }

    /// A deletion waits for a write that has begun, and removes its files. One that came first stops the write, so
    /// deleted diagnostics never reach the disk again, also when the app ends right after.
    private static func write(_ archive: PreparedDiagnosticsArchive, in base: URL) throws -> URL {
        @Sendable func writeBundle() throws -> URL {
            try removeOldArchives(in: base)
            return try ExportFolder.write(in: base) { folder in
                let bundle = folder.appendingPathComponent(archive.name, isDirectory: true)
                try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
                for file in archive.files {
                    try file.data.write(to: bundle.appendingPathComponent(file.name), options: .atomic)
                }
                return bundle
            }
        }
        return try archive.deletions.withLock { count in
            guard count == archive.deletionCount else { throw DiagnosticsDeletedMeanwhileError() }
            return try writeBundle()
        }
    }

    @MainActor
    private static func snapshot(for request: DiagnosticsArchiveRequest, inputs: Inputs? = nil) -> DiagnosticsArchiveSnapshot {
        let sources = inputs ?? liveInputs
        return DiagnosticsArchiveSnapshot(
            request: request,
            sessionEvents: request.serverID.map { id in sources.sessionEvents.filter { $0.serverID == id } } ?? sources.sessionEvents,
            diagnosticsEntries: request.serverID.map { id in sources.diagnosticsEntries.filter { $0.serverID == id } } ?? sources.diagnosticsEntries,
            readMirroredLog: sources.readMirroredLog,
            readCrashDiagnostics: sources.readCrashDiagnostics,
            systemVersion: UIDevice.current.systemVersion,
            deviceModel: UIDevice.current.model,
            deletionCount: sources.deletions.withLock { $0 },
            deletions: sources.deletions
        )
    }

    private static func prepareArchive(from snapshot: DiagnosticsArchiveSnapshot, now: Date) throws -> PreparedDiagnosticsArchive {
        let request = snapshot.request
        let redactedSessionEvents = snapshot.sessionEvents.map(redacted)
        let redactedDiagnosticsEntries = snapshot.diagnosticsEntries.map(redacted)
        let redactedMirroredLogData = redacted(filteredMirroredLogData(snapshot.readMirroredLog(), serverID: request.serverID))
        let redactedConnectionReport = request.connectionReport.map(redacted)
        let redactedTranscript = redacted(request.transcript)
        let crashDiagnostics = snapshot.readCrashDiagnostics()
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

        let name = archiveName(for: request.scopeName, at: now)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        // Every file goes through one of these two, so that the README lists what is really there.
        var contents: [String] = []
        var files: [PreparedDiagnosticsArchive.File] = []
        func add(_ data: Data, as fileName: String, _ description: String) {
            files.append(.init(name: fileName, data: data))
            contents.append("- \(fileName): \(description)")
        }
        func addJSON(_ value: some Encodable, as fileName: String, _ description: String) throws {
            add(try encoder.encode(value), as: fileName, description)
        }

        try addJSON(manifest, as: "manifest.json", "the server or area it is about, app version, device model and system version")
        try addJSON(redactedSessionEvents, as: "session-events.json", "recent session events")
        try addJSON(redactedDiagnosticsEntries, as: "diagnostics-log.json", "recent diagnostics log entries")
        if let redactedMirroredLogData, !redactedMirroredLogData.isEmpty {
            add(redactedMirroredLogData, as: "app-log.txt", "the app log")
        }

        if let redactedConnectionReport {
            try addJSON(redactedConnectionReport, as: "connection-report.json", "how the connection was set up")
        }

        if let redactedTranscript, !redactedTranscript.isEmpty {
            add(redactedTranscript, as: "transcript.txt", "what the terminal showed, commands and their output included")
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
            add(combined, as: "crash-diagnostics.json", "crash and hang reports that the system made for Termex")
        }

        let readme = """
            Termex Diagnostics Bundle

            This bundle stays on this device until you share it. It contains:
            \(contents.joined(separator: "\n"))

            Termex replaces passwords, tokens and private keys that it recognises with a marker.
            Names of servers, host names, addresses and user names are not removed, and a secret in
            an unusual form can remain. Look through the files before you share them.
            """
        files.append(.init(name: "README.txt", data: Data(readme.utf8)))

        return PreparedDiagnosticsArchive(
            name: name, files: files, deletionCount: snapshot.deletionCount, deletions: snapshot.deletions
        )
    }

    /// Deletes everything it can and then throws when something is left. Tests pass their own values, so that they
    /// leave the diagnostics of the app alone.
    @MainActor
    static func clearStoredDiagnostics(
        in folder: URL? = nil,
        inputs: Inputs? = nil,
        clearStores: @MainActor () -> Void = {
            SessionEventStore.shared.clearAll()
            DiagnosticsLogStore.shared.clearAll()
            CrashDiagnosticsStore.shared.clear()
        },
        clearLog: () throws -> Void = { try Log.clearMirroredLogs() },
        removeItem: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) throws {
        // First, so that a bundle that is being made now is not handed out later.
        (inputs?.deletions ?? liveDeletions).withLock { $0 += 1 }
        clearStores()
        var reasons: [String] = []
        do {
            try clearLog()
        } catch {
            reasons.append("The app log: \(error.localizedDescription)")
        }
        do {
            try removeAllArchives(in: folder ?? archiveBaseURL(), removeItem: removeItem, reasons: &reasons)
        } catch {
            reasons.append("The bundles: \(error.localizedDescription)")
        }
        guard reasons.isEmpty else { throw DiagnosticsDeletionError(reasons: reasons) }
    }

    private static func removeAllArchives(
        in baseURL: URL,
        removeItem: (URL) throws -> Void,
        reasons: inout [String]
    ) throws {
        guard FileManager.default.fileExists(atPath: baseURL.path) else { return }
        let logName = Log.liveLogFileURL.lastPathComponent
        for entry in try FileManager.default.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: nil)
        // The log is in the same folder and has been dealt with.
        where entry.lastPathComponent != logName {
            do {
                try removeItem(entry)
            } catch {
                reasons.append("A bundle: \(error.localizedDescription)")
            }
        }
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

    private static func filteredMirroredLogData(_ rawData: Data?, serverID: UUID?) -> Data? {
        guard let rawData, !rawData.isEmpty else {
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

    private static func removeOldArchives(in baseURL: URL) throws {
        let fileManager = FileManager.default

        guard fileManager.fileExists(atPath: baseURL.path) else { return }

        let entries = try fileManager.contentsOfDirectory(
            at: baseURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )

        for entry in entries where entry != Log.liveLogFileURL {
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
