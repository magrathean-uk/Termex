import Foundation
import CryptoKit
import Observation
import SSHCore
import SwiftData

enum MoshReadiness {
    enum Blocker: Equatable, Sendable {
        case requiresUTF8
        case clientCoreUnavailable
    }

    enum Result: Equatable, Sendable {
        case ready
        case blocked(Blocker)
    }

    static func evaluate(
        textEncoding: TerminalTextEncoding,
        clientCoreAvailable: Bool
    ) -> Result {
        guard textEncoding == .utf8 else {
            return .blocked(.requiresUTF8)
        }
        guard clientCoreAvailable else {
            return .blocked(.clientCoreUnavailable)
        }
        return .ready
    }
}

struct MoshConnectInfo: Equatable, Sendable {
    var serverAddress: String
    var udpPort: Int
    var sessionKey: String
}

enum MoshBootstrapError: Equatable, LocalizedError {
    case missingMoshServer
    case nonUTF8Locale
    case invalidPort(String)
    case unexpectedOutput(String)

    var errorDescription: String? {
        switch self {
        case .missingMoshServer:
            return "mosh-server was not found on the remote host."
        case .nonUTF8Locale:
            return "mosh-server needs a UTF-8 locale on the remote host."
        case .invalidPort(let value):
            return "mosh-server returned an invalid UDP port: \(value)."
        case .unexpectedOutput(let value):
            return "mosh-server returned unexpected output: \(value)."
        }
    }
}

struct MoshBootstrapPlan: Equatable, Sendable {
    var command: String
    var expectsUTF8: Bool
    var usesPersistentTmux: Bool
    var udpPortRange: ClosedRange<Int>
    var environment: [String: String]

    static func make(
        serverID: UUID,
        usePersistentTmux: Bool,
        terminalColors: Int = 256,
        udpPortRange: ClosedRange<Int> = 60000...61000,
        environment: [String: String] = [:]
    ) -> MoshBootstrapPlan {
        let portRange = "\(udpPortRange.lowerBound):\(udpPortRange.upperBound)"
        var parts = [
            "mosh-server",
            "new",
            "-s",
            "-c",
            "\(terminalColors)",
            "-p",
            portRange,
            "-l",
            "LANG=en_US.UTF-8",
            "-l",
            "LC_CTYPE=en_US.UTF-8",
        ]
        for (key, value) in environment.filter({ StartupCommandPlan.isValidEnvironmentName($0.key) }).sorted(by: { $0.key < $1.key }) {
            parts.append("-l")
            parts.append(shellSingleQuote("\(key)=\(value)"))
        }

        if usePersistentTmux {
            parts.append("--")
            parts.append("tmux")
            parts.append("-u")
            parts.append("new-session")
            parts.append("-A")
            parts.append("-s")
            parts.append(managedTmuxSessionName(for: serverID))
        }

        return MoshBootstrapPlan(
            command: parts.joined(separator: " "),
            expectsUTF8: true,
            usesPersistentTmux: usePersistentTmux,
            udpPortRange: udpPortRange,
            environment: environment
        )
    }

    private static func managedTmuxSessionName(for serverID: UUID) -> String {
        let compact = serverID.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return "termex_\(compact.prefix(12))"
    }

    private static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}

enum MoshBootstrapParser {
    static func parse(
        stdout: Data,
        stderr: Data,
        exitStatus: Int32,
        serverAddress: String
    ) throws -> MoshConnectInfo {
        let output = [
            String(data: stdout, encoding: .utf8),
            String(data: stderr, encoding: .utf8),
        ]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let match = connectLine(in: output) {
            guard let port = Int(match.port), (1...65535).contains(port) else {
                throw MoshBootstrapError.invalidPort(match.port)
            }
            return MoshConnectInfo(serverAddress: serverAddress, udpPort: port, sessionKey: match.key)
        }

        if isMissingMoshServer(output: output, exitStatus: exitStatus) {
            throw MoshBootstrapError.missingMoshServer
        }
        if isNonUTF8Locale(output: output) {
            throw MoshBootstrapError.nonUTF8Locale
        }

        throw MoshBootstrapError.unexpectedOutput(truncated(output.isEmpty ? "No output." : output))
    }

    private static func connectLine(in output: String) -> (port: String, key: String)? {
        let pattern = #"(?m)^MOSH CONNECT ([0-9]+) ([A-Za-z0-9+/=]+)\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsRange = NSRange(output.startIndex..<output.endIndex, in: output)
        guard let match = regex.firstMatch(in: output, range: nsRange),
              match.numberOfRanges == 3,
              let portRange = Range(match.range(at: 1), in: output),
              let keyRange = Range(match.range(at: 2), in: output)
        else {
            return nil
        }
        return (String(output[portRange]), String(output[keyRange]))
    }

    private static func isMissingMoshServer(output: String, exitStatus: Int32) -> Bool {
        if exitStatus == 127 { return true }
        let lower = output.lowercased()
        return lower.contains("mosh-server: command not found")
            || lower.contains("mosh-server: not found")
            || lower.contains("command not found")
            || lower.contains("no such file or directory")
    }

    private static func isNonUTF8Locale(output: String) -> Bool {
        let lower = output.lowercased()
        return lower.contains("locale") && (lower.contains("utf-8") || lower.contains("utf8"))
    }

    private static func truncated(_ value: String, limit: Int = 200) -> String {
        guard value.count > limit else { return value }
        let end = value.index(value.startIndex, offsetBy: limit)
        return String(value[..<end])
    }
}

enum StartupCommandPlan {
    static func script(
        environmentVariables: [ServerEnvironmentVariable],
        startupCommands: [String]
    ) -> String? {
        let exports = environmentVariables
            .filter { $0.enabled && isValidEnvironmentName($0.key) }
            .sorted { $0.key < $1.key }
            .map { "export \($0.key)=\(shellSingleQuote($0.value))" }
        let commands = startupCommands
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let lines = exports + commands
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func joinCommands(_ commands: [String]) -> String? {
        let normalized = commands
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return normalized.isEmpty ? nil : normalized.joined(separator: "\n")
    }

    static func environmentDictionary(from variables: [ServerEnvironmentVariable]) -> [String: String] {
        variables
            .filter { $0.enabled && isValidEnvironmentName($0.key) }
            .reduce(into: [String: String]()) { result, variable in
                result[variable.key.trimmingCharacters(in: .whitespacesAndNewlines)] = variable.value
            }
    }

    static func parseEnvironmentLines(_ text: String) -> [ServerEnvironmentVariable] {
        text
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .compactMap { rawLine -> ServerEnvironmentVariable? in
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty, !line.hasPrefix("#"),
                      let separator = line.firstIndex(of: "=")
                else {
                    return nil
                }
                let key = String(line[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard isValidEnvironmentName(key) else { return nil }
                let value = String(line[line.index(after: separator)...])
                return ServerEnvironmentVariable(key: key, value: value)
            }
    }

    static func isValidEnvironmentName(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.unicodeScalars.first,
              CharacterSet.letters.contains(first) || first == "_"
        else {
            return false
        }
        return trimmed.unicodeScalars.dropFirst().allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "_"
        }
    }

    private static func shellSingleQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }
}

extension ServerProfile {
    var startupExecutionScript: String? {
        StartupCommandPlan.script(
            environmentVariables: environmentVariables,
            startupCommands: startupSnippetCommands + [startupCommand].compactMap { $0 }
        )
    }
}

struct SessionLogRetentionSettings: Codable, Equatable, Sendable {
    var maxEntriesPerHost: Int
    var maxAgeDays: Int
    var keepBookmarked: Bool

    init(maxEntriesPerHost: Int = 100, maxAgeDays: Int = 30, keepBookmarked: Bool = true) {
        self.maxEntriesPerHost = max(1, maxEntriesPerHost)
        self.maxAgeDays = max(1, maxAgeDays)
        self.keepBookmarked = keepBookmarked
    }
}

enum SessionLogRetentionPolicy {
    static func entriesToDelete(
        from entries: [SessionLogEntry],
        settings: SessionLogRetentionSettings,
        now: Date = Date()
    ) -> [SessionLogEntry] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -settings.maxAgeDays, to: now) ?? now
        var deleteIDs = Set<UUID>()
        for entry in entries where entry.createdAt < cutoff && !(settings.keepBookmarked && entry.isBookmarked) {
            deleteIDs.insert(entry.id)
        }

        let grouped = Dictionary(grouping: entries) { $0.serverID }
        for group in grouped.values {
            let sorted = group.sorted { $0.createdAt > $1.createdAt }
            for entry in sorted.dropFirst(settings.maxEntriesPerHost) where !(settings.keepBookmarked && entry.isBookmarked) {
                deleteIDs.insert(entry.id)
            }
        }
        return entries.filter { deleteIDs.contains($0.id) }
    }
}

@MainActor
enum SessionLogWriter {
    @discardableResult
    static func save(
        server: ServerProfile,
        transcript: String,
        title: String? = nil,
        comment: String = "",
        bookmarked: Bool = false,
        context: ModelContext,
        settings: SessionLogRetentionSettings = .init()
    ) throws -> SessionLogEntry {
        let entry = SessionLogEntry(
            serverID: server.id,
            hostname: server.hostname,
            title: title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? server.displayName,
            transcript: transcript,
            comment: comment,
            isBookmarked: bookmarked
        )
        context.insert(entry)
        try applyRetention(settings: settings, context: context)
        try context.save()
        return entry
    }

    static func bookmark(_ entry: SessionLogEntry, comment: String? = nil, context: ModelContext) throws {
        entry.isBookmarked = true
        if let comment {
            entry.comment = comment
        }
        entry.updatedAt = Date()
        try context.save()
    }

    static func applyRetention(settings: SessionLogRetentionSettings, context: ModelContext) throws {
        let entries = try context.fetch(FetchDescriptor<SessionLogEntry>())
        for entry in SessionLogRetentionPolicy.entriesToDelete(from: entries, settings: settings) {
            context.delete(entry)
        }
    }
}

enum CommandPaletteCategory: String, Codable, CaseIterable, Sendable {
    case server
    case snippet
    case sessionEvent
    case transfer
    case forward
    case setting
}

struct CommandPaletteItem: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var subtitle: String
    var category: CommandPaletteCategory
    var keywords: [String]
    var recency: Date?
}

enum CommandPaletteRanker {
    static func rankedItems(query: String, items: [CommandPaletteItem], now: Date = Date()) -> [CommandPaletteItem] {
        let normalizedQuery = query.normalizedPaletteToken
        guard !normalizedQuery.isEmpty else {
            return items.sorted { itemSortKey($0, now: now) > itemSortKey($1, now: now) }
        }
        var seen = Set<String>()
        return items
            .filter { seen.insert($0.id).inserted }
            .compactMap { item -> (CommandPaletteItem, Double)? in
                guard matches(item: item, query: normalizedQuery) else { return nil }
                return (item, score(item: item, query: normalizedQuery, now: now))
            }
            .sorted {
                if $0.1 != $1.1 { return $0.1 > $1.1 }
                return $0.0.title.localizedStandardCompare($1.0.title) == .orderedAscending
            }
            .map(\.0)
    }

    /// A non-empty query must appear in the title, subtitle or a keyword
    /// before category and recency weights are allowed to rank the item.
    static func matches(item: CommandPaletteItem, query: String) -> Bool {
        ([item.title, item.subtitle] + item.keywords)
            .contains { $0.normalizedPaletteToken.contains(query) }
    }

    private static func score(item: CommandPaletteItem, query: String, now: Date) -> Double {
        let haystack = ([item.title, item.subtitle] + item.keywords).map(\.normalizedPaletteToken)
        var score = 0.0
        if haystack.contains(query) { score += 100 }
        if haystack.contains(where: { $0.hasPrefix(query) }) { score += 60 }
        if haystack.contains(where: { $0.contains(query) }) { score += 25 }
        score += itemSortKey(item, now: now) / 100
        return score
    }

    private static func itemSortKey(_ item: CommandPaletteItem, now: Date) -> Double {
        let categoryWeight: Double
        switch item.category {
        case .server: categoryWeight = 60
        case .snippet: categoryWeight = 50
        case .sessionEvent: categoryWeight = 40
        case .transfer: categoryWeight = 30
        case .forward: categoryWeight = 20
        case .setting: categoryWeight = 10
        }
        let recencyWindow: TimeInterval = 7 * 24 * 60 * 60
        let recencyWeight: Double
        if let recency = item.recency {
            let age = now.timeIntervalSince(recency)
            recencyWeight = max(0, recencyWindow - age) / 10_000
        } else {
            recencyWeight = 0
        }
        return categoryWeight + recencyWeight
    }
}

enum CommandPaletteIndex {
    static func build(
        servers: [ServerProfile],
        snippets: [Snippet],
        sessionEvents: [DiagnosticsEvent],
        transfers: [TransferRecord],
        forwards: [PortForwardConfig],
        currentServerID: UUID? = nil,
        currentServerConnected: Bool = false
    ) -> [CommandPaletteItem] {
        // Only the open session can be acted on from here, so when a current
        // server is known no other server is advertised.
        let serverItems = servers.filter { currentServerID == nil || $0.id == currentServerID }.map {
            CommandPaletteItem(
                id: "server:\($0.id.uuidString)",
                title: $0.displayName,
                subtitle: "\($0.username)@\($0.hostname):\($0.port)" + (currentServerID == nil ? "" : (currentServerConnected ? " · This session, connected" : " · This session, reconnect")),
                category: .server,
                keywords: [$0.hostname, $0.username]
            )
        }
        let snippetItems = snippets.map {
            CommandPaletteItem(
                id: "snippet:\($0.id.uuidString)",
                title: $0.displayName,
                subtitle: $0.command,
                category: .snippet,
                keywords: [$0.command],
                recency: $0.createdAt
            )
        }
        let eventItems = sessionEvents.map {
            CommandPaletteItem(
                id: "event:\($0.id.uuidString)",
                title: $0.message,
                subtitle: "Session event · \($0.state)",
                category: .sessionEvent,
                keywords: [$0.state],
                recency: $0.timestamp
            )
        }
        let transferItems = transfers.map {
            CommandPaletteItem(
                id: "transfer:\($0.id.uuidString)",
                title: $0.remotePath,
                subtitle: $0.kind.rawValue,
                category: .transfer,
                keywords: [$0.localPath, $0.state.rawValue],
                recency: $0.createdAt
            )
        }
        let forwardItems = forwards.map {
            CommandPaletteItem(
                id: "forward:\($0.id.uuidString)",
                title: $0.summary,
                subtitle: $0.type.label,
                category: .forward,
                keywords: [$0.bindAddress, $0.targetAddress]
            )
        }
        let settingsItems = [
            CommandPaletteItem(id: "setting:theme", title: "Colour Scheme", subtitle: "Settings", category: .setting, keywords: ["color", "colour", "theme", "terminal theme", "appearance"]),
            CommandPaletteItem(id: "setting:keys", title: "Keys", subtitle: "Settings", category: .setting, keywords: ["ssh", "identity"]),
            CommandPaletteItem(id: "setting:known-hosts", title: "Known Hosts", subtitle: "Settings", category: .setting, keywords: ["trust", "host"]),
        ]
        return serverItems + snippetItems + eventItems + transferItems + forwardItems + settingsItems
    }
}

enum KnownHostsImportExport {
    struct Summary: Equatable, Sendable {
        var imported: Int = 0
        var unchanged: Int = 0
        var skipped: Int = 0
        /// One "host:port" label per line whose key (fingerprint or key type) differs from the
        /// trusted key; never applied.
        var conflicts: [String] = []
        /// The host field of each line refused for a malformed host or port; never guessed.
        var refused: [String] = []
        /// One "host:port" label per line whose key the same file marks as revoked; never applied.
        var revoked: [String] = []
        /// "host:port" of each trusted key that the file marks as revoked; reported, never removed.
        var trustedRevoked: [String] = []

        var message: String {
            var text = "Imported \(imported), unchanged \(unchanged), skipped \(skipped)."
            if !conflicts.isEmpty {
                let noun = conflicts.count == 1 ? "conflict" : "conflicts"
                text += " \(conflicts.count) \(noun) not applied, the key differs from the trusted key: \(Self.uniqueHosts(conflicts))."
            }
            if !refused.isEmpty {
                let noun = refused.count == 1 ? "line" : "lines"
                text += " \(refused.count) \(noun) refused, malformed host or port: \(Self.uniqueHosts(refused))."
            }
            if !revoked.isEmpty {
                let noun = revoked.count == 1 ? "line" : "lines"
                text += " \(revoked.count) \(noun) refused, the file marks the key as revoked: \(Self.uniqueHosts(revoked))."
            }
            if !trustedRevoked.isEmpty {
                text += " The file marks a key you already trust as revoked: \(Self.uniqueHosts(trustedRevoked)). Delete the host here if you no longer trust its key."
            }
            return text
        }

        private static func uniqueHosts(_ labels: [String]) -> String {
            var seen = Set<String>()
            return labels.filter { seen.insert($0.lowercased()).inserted }.joined(separator: ", ")
        }
    }

    private struct ParsedEntry {
        var hostname: String
        var port: Int
        var keyType: String
        var fingerprint: String
        var publicKeyLine: String
    }

    private enum ParsedLine {
        /// Blank line or comment.
        case ignored
        /// Hashed host, marker, pattern or undecodable key: names no single importable endpoint.
        case unsupported
        /// A host field whose bracketed form or port is malformed.
        case malformedEndpoint(String)
        case entry(ParsedEntry)
    }

    /// Applies the archive restore rule (`TermexArchiveRestorePolicy.resolveKnownHost`): a trusted
    /// key is never replaced. The same key for a trusted endpoint (any hostname case) is a no-op,
    /// a different key or key type is reported as a conflict and skipped, and a new endpoint is added.
    /// A key that an `@revoked` line of the same text names is not added for any host.
    /// `save` is injectable so tests can force a failed save; on failure nothing stays pending.
    static func importKnownHosts(
        text: String,
        context: ModelContext,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws -> Summary {
        let policy = TermexArchiveRestorePolicy()
        let stored = try context.fetch(FetchDescriptor<KnownHostRecord>())
        var trusted = policy.prepareKnownHosts(stored).state
        let storedByID = Dictionary(stored.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var inserted: [KnownHostRecord] = []
        var migrated: [(record: KnownHostRecord, fingerprint: String)] = []
        var summary = Summary()
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        let revokedFingerprints = Set(lines.compactMap(revokedFingerprint).map(ImportPlan.canonicalFingerprint))
        func isRevoked(_ fingerprint: String) -> Bool {
            revokedFingerprints.contains(ImportPlan.canonicalFingerprint(fingerprint))
        }
        summary.trustedRevoked = Set(
            stored.filter { isRevoked($0.keyFingerprint) }.map { "\($0.hostname):\($0.port)" }
        ).sorted()
        for line in lines {
            let parsed: ParsedEntry
            switch parseKnownHostLine(line) {
            case .ignored:
                continue
            case .unsupported:
                summary.skipped += 1
                continue
            case .malformedEndpoint(let hostField):
                summary.refused.append(hostField)
                continue
            case .entry(let entry):
                parsed = entry
            }
            let incoming = ArchivedKnownHost(
                id: UUID(),
                hostname: parsed.hostname,
                port: parsed.port,
                keyFingerprint: parsed.fingerprint,
                keyType: parsed.keyType,
                createdAt: Date()
            )
            let label = "\(parsed.hostname):\(parsed.port)"
            if isRevoked(parsed.fingerprint) {
                summary.revoked.append(label)
                continue
            }
            switch policy.resolveKnownHost(incoming, state: trusted) {
            case .insert:
                let record = KnownHostRecord(
                    id: incoming.id,
                    hostname: parsed.hostname,
                    port: parsed.port,
                    keyFingerprint: parsed.fingerprint,
                    keyType: parsed.keyType,
                    publicKeyLine: parsed.publicKeyLine,
                    createdAt: incoming.createdAt
                )
                context.insert(record)
                inserted.append(record)
                trusted.recordTrusted(TermexArchiveTrustedHost(record))
                summary.imported += 1
            case .unchanged(let host):
                // A legacy pin stored as unpadded base64 is the same key: store it in the padded
                // form KnownHostsStore compares at connect, so the pin works again.
                if let record = storedByID[host.id], record.keyFingerprint != parsed.fingerprint {
                    migrated.append((record, record.keyFingerprint))
                    record.keyFingerprint = parsed.fingerprint
                    var updated = host
                    updated.keyFingerprint = parsed.fingerprint
                    trusted.recordTrusted(updated)
                }
                summary.unchanged += 1
            case .skipConflict:
                // A different fingerprint, including another key type for a pinned endpoint (#25).
                summary.conflicts.append(label)
            }
        }
        do {
            try save(context)
        } catch {
            // Undo only this import's changes; a full rollback would drop unrelated pending edits.
            inserted.forEach { context.delete($0) }
            for (record, fingerprint) in migrated {
                record.keyFingerprint = fingerprint
            }
            throw error
        }
        return summary
    }

    static func exportKnownHosts(_ records: [KnownHostRecord]) -> String {
        records
            .sorted {
                if $0.hostname != $1.hostname { return $0.hostname < $1.hostname }
                return $0.port < $1.port
            }
            .map { record in
                let host = record.port == 22 ? record.hostname : "[\(record.hostname)]:\(record.port)"
                if let publicKeyLine = record.publicKeyLine, !publicKeyLine.isEmpty {
                    return "\(host) \(publicKeyLine)"
                }
                return "# \(host) \(record.keyType) \(record.keyFingerprint)"
            }
            .joined(separator: "\n")
    }

    private static func parseKnownHostLine(_ line: String) -> ParsedLine {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return .ignored }
        let parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        // Hashed hosts, @cert-authority/@revoked markers and host patterns name no single endpoint.
        guard parts.count >= 3,
              !parts[0].hasPrefix("|"),
              !parts[0].hasPrefix("@"),
              !parts[0].contains(where: { "*?!".contains($0) })
        else {
            return .unsupported
        }
        guard let endpoint = parseEndpoint(parts[0]) else {
            return .malformedEndpoint(parts[0])
        }
        guard let publicBlob = Data(base64Encoded: parts[2]) else {
            return .unsupported
        }
        let keyLine = "\(parts[1]) \(parts[2])" + (parts.count > 3 ? " \(parts.dropFirst(3).joined(separator: " "))" : "")
        return .entry(ParsedEntry(
            hostname: endpoint.hostname,
            port: endpoint.port,
            keyType: parts[1],
            fingerprint: fingerprint(of: publicBlob),
            publicKeyLine: keyLine
        ))
    }

    /// The key that an `@revoked` line names. Its host field is not read: it is mostly `*`, another
    /// pattern or a hashed host, and a compromised key is not safe to add for any host.
    private static func revokedFingerprint(_ line: String) -> String? {
        let parts = line.split(whereSeparator: \.isWhitespace)
        guard parts.count >= 4, parts[0] == "@revoked",
              let publicBlob = Data(base64Encoded: String(parts[3]))
        else {
            return nil
        }
        return fingerprint(of: publicBlob)
    }

    /// Same format as KnownHostsStore (padded base64), so the trust check matches imported keys.
    private static func fingerprint(of publicBlob: Data) -> String {
        "SHA256:\(Data(SHA256.hash(data: publicBlob)).base64EncodedString())"
    }

    /// The first host of the field. `[host]:port` must carry a decimal port from 1 to 65535;
    /// any other bracketed form, or stray brackets, is malformed (nil) rather than port 22.
    private static func parseEndpoint(_ value: String) -> (hostname: String, port: Int)? {
        let firstHost = value.split(separator: ",", omittingEmptySubsequences: false).first.map(String.init) ?? value
        if firstHost.hasPrefix("[") {
            guard let end = firstHost.firstIndex(of: "]") else { return nil }
            let host = String(firstHost[firstHost.index(after: firstHost.startIndex)..<end])
            let suffix = firstHost[firstHost.index(after: end)...]
            guard !host.isEmpty, !host.contains("["), suffix.hasPrefix(":") else { return nil }
            let digits = suffix.dropFirst()
            guard !digits.isEmpty, digits.count <= 5,
                  digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let port = Int(digits), (1...65535).contains(port)
            else {
                return nil
            }
            return (host, port)
        }
        // A bare "host:port" is not known_hosts syntax (IPv6 literals carry two or more colons).
        guard !firstHost.isEmpty, !firstHost.contains("["), !firstHost.contains("]"),
              firstHost.filter({ $0 == ":" }).count != 1
        else {
            return nil
        }
        return (firstHost, 22)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }

    var normalizedPaletteToken: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}

enum SecurityKeySSHSupport {
    enum Algorithm: String, CaseIterable, Sendable {
        case ecdsaP256 = "sk-ecdsa-sha2-nistp256@openssh.com"
        case ed25519 = "sk-ssh-ed25519@openssh.com"
    }

    enum Status: Equatable, Sendable {
        case supported(Algorithm)
        case unsupportedAlgorithm(String)
        case notSecurityKey
    }

    static func detectPublicKeyLine(_ line: String) -> Status {
        let keyType = line
            .split(whereSeparator: \.isWhitespace)
            .first
            .map(String.init) ?? ""
        return detectKeyType(keyType)
    }

    static func detectKeyType(_ keyType: String) -> Status {
        guard keyType.hasPrefix("sk-") else {
            return .notSecurityKey
        }
        guard let algorithm = Algorithm(rawValue: keyType) else {
            return .unsupportedAlgorithm(keyType)
        }
        return .supported(algorithm)
    }
}

enum SecurityKeyImportPolicy {
    static func rejectionMessage(
        keyType: String,
        availability: NativeCoreAvailability = .current
    ) -> String? {
        guard case .supported = SecurityKeySSHSupport.detectKeyType(keyType) else {
            return nil
        }
        return availability.fidoCTAPAvailable
            ? nil
            : "FIDO/security-key SSH keys are recognized, but this build cannot sign SSH challenges through CTAP yet. Use a Secure Enclave key or Ed25519 key."
    }
}

struct NativeCoreAvailability: Equatable, Sendable {
    var moshClientCoreAvailable: Bool
    var eternalTerminalClientCoreAvailable: Bool
    var fidoCTAPAvailable: Bool
    var secureEnclaveAvailable: Bool

    static var current: NativeCoreAvailability {
        NativeCoreAvailability(
            moshClientCoreAvailable: MoshClientCoreProviderFactory.isBundled,
            eternalTerminalClientCoreAvailable: false,
            fidoCTAPAvailable: SecurityKeySignProviderFactory.isCTAPAvailable,
            secureEnclaveAvailable: SecureEnclave.isAvailable
        )
    }
}

extension ConnectionTransport {
    func unavailableReason(in availability: NativeCoreAvailability = .current) -> String? {
        switch self {
        case .ssh, .local:
            return nil
        case .mosh:
            return availability.moshClientCoreAvailable
                ? nil
                : "Mosh needs a bundled UDP client core before it can be used."
        case .eternalTerminal:
            return availability.eternalTerminalClientCoreAvailable
                ? nil
                : "Eternal Terminal needs a bundled client core before it can be used."
        }
    }

    func isSelectable(in availability: NativeCoreAvailability = .current) -> Bool {
        unavailableReason(in: availability) == nil
    }
}

struct AdvancedCapabilityStatus: Equatable, Identifiable, Sendable {
    enum Capability: String, CaseIterable, Sendable {
        case mosh
        case remoteFiles
        case tailnetImport
        case remoteEditor
        case keyDeployment
        case secureEnclaveKeys
        case securityKeySSH
        case liveActivity
        case shortcuts
        case eternalTerminal
    }

    enum Availability: Equatable, Sendable {
        case ready
        /// Works once the user supplies something (a token, a setting).
        case needsConfiguration
        /// Present, but limited in this build.
        case partial
        /// Cannot work on this device or in this build.
        case blocked

        var label: String {
            switch self {
            case .ready:
                return "Ready"
            case .needsConfiguration:
                return "Needs configuration"
            case .partial:
                return "Limited in this build"
            case .blocked:
                return "Unavailable on this device"
            }
        }
    }

    var id: Capability { capability }
    var capability: Capability
    var title: String
    var availability: Availability
    var detail: String
}

enum AdvancedCapabilityCatalog {
    static func statuses(
        availability: NativeCoreAvailability = .current
    ) -> [AdvancedCapabilityStatus] {
        [
            AdvancedCapabilityStatus(
                capability: .mosh,
                title: "Mosh",
                availability: availability.moshClientCoreAvailable ? .ready : .partial,
                detail: availability.moshClientCoreAvailable
                    ? "SSH bootstrap and UDP client core are available."
                    : "GPL Mosh path is selected. SSH bootstrap is ready; bundled libmoshios/protobuf bridge is still required before enabling."
            ),
            AdvancedCapabilityStatus(
                capability: .remoteFiles,
                title: "Remote Files",
                availability: .ready,
                detail: "SFTP browser keeps cached folders for offline recall."
            ),
            AdvancedCapabilityStatus(
                capability: .tailnetImport,
                title: "Tailnet Import",
                availability: .needsConfiguration,
                detail: "Needs a Tailscale API token before it can import. Tokens are stored in secure storage."
            ),
            AdvancedCapabilityStatus(
                capability: .remoteEditor,
                title: "Remote Editor",
                availability: .ready,
                detail: "Text files load and save through SFTP."
            ),
            AdvancedCapabilityStatus(
                capability: .keyDeployment,
                title: "Key Deployment",
                availability: .ready,
                detail: "Public keys can be installed idempotently."
            ),
            AdvancedCapabilityStatus(
                capability: .secureEnclaveKeys,
                title: "Secure Enclave Keys",
                availability: availability.secureEnclaveAvailable ? .ready : .blocked,
                detail: availability.secureEnclaveAvailable
                    ? "Device-backed P-256 SSH keys can be generated."
                    : "Secure Enclave is not available on this device."
            ),
            AdvancedCapabilityStatus(
                capability: .securityKeySSH,
                title: "FIDO SSH Keys",
                availability: availability.fidoCTAPAvailable ? .ready : .partial,
                detail: availability.fidoCTAPAvailable
                    ? "Hardware-backed FIDO SSH signing is bundled for OpenSSH sk-* agent signatures."
                    : "Hardware-backed FIDO SSH signing is not bundled in this App Store build."
            ),
            AdvancedCapabilityStatus(
                capability: .liveActivity,
                title: "Live Activity",
                availability: .ready,
                detail: "Session and transfer counts can surface outside the app."
            ),
            AdvancedCapabilityStatus(
                capability: .shortcuts,
                title: "Shortcuts",
                availability: .ready,
                detail: "Shortcuts can open servers and run saved snippets."
            ),
            AdvancedCapabilityStatus(
                capability: .eternalTerminal,
                title: "Eternal Terminal",
                availability: availability.eternalTerminalClientCoreAvailable ? .ready : .blocked,
                detail: availability.eternalTerminalClientCoreAvailable
                    ? "Client core is available."
                    : "Client core is not bundled."
            ),
        ]
    }

    static func summary(
        statuses: [AdvancedCapabilityStatus]
    ) -> String {
        func count(_ availability: AdvancedCapabilityStatus.Availability) -> Int {
            statuses.filter { $0.availability == availability }.count
        }
        var parts = ["\(count(.ready)) ready"]
        if count(.needsConfiguration) > 0 { parts.append("\(count(.needsConfiguration)) need configuration") }
        if count(.partial) > 0 { parts.append("\(count(.partial)) limited") }
        if count(.blocked) > 0 { parts.append("\(count(.blocked)) unavailable") }
        return parts.joined(separator: ", ")
    }
}

struct TailnetHostCandidate: Equatable, Sendable {
    var username: String?
    var hostname: String
    var port: Int

    var isLikelyTailnet: Bool {
        let value = hostname.lowercased()
        return value.hasSuffix(".ts.net")
            || value.contains(".tailnet.")
            || value.hasSuffix(".beta.tailscale.net")
    }

    static func parse(_ rawValue: String) -> TailnetHostCandidate? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let url = URL(string: trimmed),
           let scheme = url.scheme,
           scheme == "ssh",
           let host = url.host(),
           !host.isEmpty
        {
            return TailnetHostCandidate(
                username: url.user,
                hostname: host,
                port: url.port ?? 22
            )
        }

        let quickConnect = QuickConnectParser.parse(trimmed)
        guard let hostname = quickConnect?.hostname, !hostname.isEmpty else {
            return nil
        }
        return TailnetHostCandidate(
            username: quickConnect?.username,
            hostname: hostname,
            port: quickConnect?.port ?? 22
        )
    }
}

struct RemoteEditDraft: Equatable, Sendable {
    struct LoadedFile: Equatable, Sendable {
        var contents: Data
        var hash: String?
    }

    var serverID: UUID
    var remotePath: String
    var originalHash: String?
    var contents: Data

    var displayName: String {
        URL(fileURLWithPath: remotePath).lastPathComponent
    }

    func hasConflict(currentHash: String?) -> Bool {
        // An unknown version on either side is never treated as "unchanged".
        guard let originalHash, let currentHash else { return true }
        return originalHash != currentHash
    }
}

protocol RemoteFileEditorBackend: AnyObject {
    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile
    func saveFile(path: String, contents: Data) async throws -> String
    /// Writes a new file and never replaces one. Throws `RemoteFileAlreadyExistsError`
    /// when something is already at `path`, leaving it untouched.
    func saveNewFile(path: String, contents: Data) async throws -> String
}

struct RemoteFileAlreadyExistsError: LocalizedError, Equatable, Sendable {
    let path: String

    var errorDescription: String? {
        "\(path) already exists."
    }
}

@MainActor @Observable
final class RemoteFileEditorViewModel: Identifiable {
    enum ConflictReason: Equatable, Sendable {
        case changedRemotely
        case missingRemotely
        case unknownOriginal

        var message: String {
            switch self {
            case .changedRemotely:
                return "The remote file has changed since it was opened."
            case .missingRemotely:
                return "The remote file no longer exists."
            case .unknownOriginal:
                return "The original version of this file is not known."
            }
        }
    }

    enum State: Equatable, Sendable {
        case loading
        case loaded
        case unsupported
        case failed(String)
        case saving
        case conflict(ConflictReason)
    }

    enum EditorError: LocalizedError {
        case nonUTF8
        case unverifiableVersion
        case noFreeCopyName

        var errorDescription: String? {
            switch self {
            case .nonUTF8:
                return "This file is not UTF-8 text, so it cannot be edited here."
            case .unverifiableVersion:
                return "The server did not report a version for this file, so it cannot be saved safely."
            case .noFreeCopyName:
                return "Could not find an unused name for a copy."
            }
        }
    }

    let id = UUID()
    private let backend: any RemoteFileEditorBackend
    private(set) var draft: RemoteEditDraft
    private(set) var state: State = .loading
    /// Message from the last failed save or copy. The draft and baseline are untouched.
    var errorMessage: String?
    /// Set after Keep a Copy succeeds.
    private(set) var copyNotice: String?
    var text: String = ""

    private var generation = 0
    private var copiedText: String?
    private var stateBeforeSave: State = .loaded

    init(draft: RemoteEditDraft, backend: any RemoteFileEditorBackend) {
        self.draft = draft
        self.backend = backend
    }

    var title: String {
        draft.displayName
    }

    var isLoading: Bool { state == .loading }
    var isSaving: Bool { state == .saving }

    /// Editing is allowed only once a version of the file has been read.
    var isEditable: Bool {
        switch state {
        case .loaded, .saving, .conflict: return true
        case .loading, .unsupported, .failed: return false
        }
    }

    var canSave: Bool {
        state == .loaded && draft.originalHash != nil && hasUnsavedChanges
    }

    var hasUnsavedChanges: Bool {
        guard isEditable else { return false }
        if let copiedText, copiedText == text { return false }
        return Data(text.utf8) != draft.contents
    }

    /// Invalidates in-flight loads and saves. Call when the sheet goes away.
    func invalidate() {
        generation += 1
    }

    func load() async {
        if state == .saving { return }
        generation += 1
        let token = generation
        state = .loading
        errorMessage = nil
        copyNotice = nil

        do {
            let loaded = try await backend.loadFile(path: draft.remotePath)
            guard token == generation else { return }
            guard let decoded = String(data: loaded.contents, encoding: .utf8) else {
                throw EditorError.nonUTF8
            }
            guard let hash = loaded.hash, !hash.isEmpty else {
                throw EditorError.unverifiableVersion
            }
            draft.contents = loaded.contents
            draft.originalHash = hash
            text = decoded
            copiedText = nil
            state = .loaded
        } catch {
            guard token == generation else { return }
            draft.originalHash = nil
            if case EditorError.nonUTF8 = error {
                state = .unsupported
            } else {
                state = .failed(error.localizedDescription)
            }
        }
    }

    @discardableResult
    func save() async -> Bool {
        guard state == .loaded else { return false }
        guard let original = draft.originalHash else {
            state = .conflict(.unknownOriginal)
            return false
        }
        generation += 1
        let token = generation
        stateBeforeSave = .loaded
        state = .saving
        errorMessage = nil

        let current: RemoteEditDraft.LoadedFile
        do {
            current = try await backend.loadFile(path: draft.remotePath)
        } catch SFTPError.noSuchFile {
            guard token == generation else { return false }
            state = .conflict(.missingRemotely)
            return false
        } catch DemoServerError.noSuchFile {
            guard token == generation else { return false }
            state = .conflict(.missingRemotely)
            return false
        } catch {
            guard token == generation else { return false }
            errorMessage = "Could not check the remote file before saving: \(error.localizedDescription)"
            state = .loaded
            return false
        }
        guard token == generation else { return false }
        guard let currentHash = current.hash, currentHash == original else {
            state = .conflict(current.hash == nil ? .unknownOriginal : .changedRemotely)
            return false
        }
        return await write(token: token, failureState: .loaded)
    }

    /// Writes over the remote file without comparing versions. The caller must have confirmed.
    @discardableResult
    func overwriteAnyway() async -> Bool {
        guard case .conflict = state else { return false }
        let previous = state
        generation += 1
        let token = generation
        state = .saving
        errorMessage = nil
        return await write(token: token, failureState: previous)
    }

    private func write(token: Int, failureState: State) async -> Bool {
        let contents = Data(text.utf8)
        do {
            let hash = try await backend.saveFile(path: draft.remotePath, contents: contents)
            guard token == generation else { return false }
            draft.contents = contents
            draft.originalHash = hash
            copiedText = nil
            state = .loaded
            return true
        } catch {
            guard token == generation else { return false }
            errorMessage = error.localizedDescription
            state = failureState
            return false
        }
    }

    /// Saves the edited text next to the original under an unused name. Never overwrites.
    @discardableResult
    func keepACopy() async -> String? {
        guard case .conflict = state else { return nil }
        let previous = state
        generation += 1
        let token = generation
        state = .saving
        errorMessage = nil
        let contents = Data(text.utf8)
        let savedText = text
        do {
            var chosen: String?
            for index in 1...100 {
                let candidate = Self.copyPath(for: draft.remotePath, index: index)
                do {
                    // Create-only write: a name taken in the meantime is skipped, never replaced.
                    _ = try await backend.saveNewFile(path: candidate, contents: contents)
                    chosen = candidate
                    break
                } catch is RemoteFileAlreadyExistsError {
                    continue
                }
            }
            guard let path = chosen else { throw EditorError.noFreeCopyName }
            guard token == generation else { return nil }
            copiedText = savedText
            copyNotice = "Saved a copy as \(path)."
            state = previous
            return path
        } catch {
            guard token == generation else { return nil }
            errorMessage = error.localizedDescription
            state = previous
            return nil
        }
    }

    func dismissCopyNotice() {
        copyNotice = nil
    }

    /// `name.ext` becomes `name (Termex copy).ext`; later attempts use `name (Termex copy 2).ext`.
    nonisolated static func copyPath(for path: String, index: Int) -> String {
        let ns = path as NSString
        let directory = ns.deletingLastPathComponent
        let last = ns.lastPathComponent
        let ext = (last as NSString).pathExtension
        let stem = (last as NSString).deletingPathExtension
        let suffix = index <= 1 ? " (Termex copy)" : " (Termex copy \(index))"
        let name = ext.isEmpty ? stem + suffix : stem + suffix + "." + ext
        if directory.isEmpty { return name }
        return directory == "/" ? "/" + name : directory + "/" + name
    }
}

struct OfflineRemoteFileCacheKey: Equatable, Sendable {
    var serverID: UUID
    var remotePath: String

    var relativePath: String {
        "\(serverID.uuidString)/\(remotePathDigest)"
    }

    /// A digest names every path uniquely and stays below the file name limit for long paths.
    private var remotePathDigest: String {
        SHA256.hash(data: Data(remotePath.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct OfflineRemoteDirectoryEntry: Codable, Equatable, Sendable {
    var filename: String
    var path: String
    var kindRaw: String
    var size: UInt64?
}

struct OfflineRemoteDirectorySnapshot: Codable, Equatable, Sendable {
    var serverID: UUID
    var remotePath: String
    var capturedAt: Date
    var entries: [OfflineRemoteDirectoryEntry]
}

struct OfflineRemoteFileCache {
    static var live: OfflineRemoteFileCache {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return OfflineRemoteFileCache(rootURL: base.appendingPathComponent("RemoteFileCache", isDirectory: true))
    }

    var rootURL: URL

    func save(_ snapshot: OfflineRemoteDirectorySnapshot) throws {
        let url = directorySnapshotURL(serverID: snapshot.serverID, remotePath: snapshot.remotePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: url, options: .atomic)
    }

    func loadDirectory(serverID: UUID, remotePath: String) throws -> OfflineRemoteDirectorySnapshot? {
        let url = directorySnapshotURL(serverID: serverID, remotePath: remotePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        let data = try Data(contentsOf: url)
        let snapshot = try JSONDecoder().decode(OfflineRemoteDirectorySnapshot.self, from: data)
        guard snapshot.serverID == serverID, snapshot.remotePath == remotePath else {
            return nil
        }
        return snapshot
    }

    private func directorySnapshotURL(serverID: UUID, remotePath: String) -> URL {
        let key = OfflineRemoteFileCacheKey(serverID: serverID, remotePath: remotePath)
        return rootURL.appendingPathComponent(key.relativePath).appendingPathExtension("json")
    }
}

enum AuthorizedKeysInstallPlan {
    /// Runs under `sh` whatever the login shell is. The key is the script's first argument, so it
    /// is quoted once and never read as shell code.
    static func command(publicKey: String) -> String {
        let key = shellSingleQuote(publicKey.trimmingCharacters(in: .whitespacesAndNewlines))
        // The substitution is empty when the file is empty or its last byte is a line end.
        let endLastLine = "{ [ -z \"$(tail -c 1 ~/.ssh/authorized_keys)\" ] || echo >> ~/.ssh/authorized_keys; }"
        let append = "printf \"%s\\n\" \"$1\" >> ~/.ssh/authorized_keys"
        let isInstalled = "grep -qxF \"$1\" ~/.ssh/authorized_keys"
        let script = [
            "mkdir -p ~/.ssh",
            "chmod 700 ~/.ssh",
            "touch ~/.ssh/authorized_keys",
            "{ \(isInstalled) || { \(endLastLine) && \(append); }; }",
            "chmod 600 ~/.ssh/authorized_keys",
            isInstalled,
        ].joined(separator: " && ")
        return "sh -c \(shellSingleQuote(script)) sh \(key)"
    }

    private static func shellSingleQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }
}

struct AuthorizedKeysInstaller: Sendable {
    enum InstallError: LocalizedError, Equatable {
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .failed(let message):
                return message
            }
        }
    }

    let commandExecutor: any RemoteCommandExecuting

    init(commandExecutor: any RemoteCommandExecuting) {
        self.commandExecutor = commandExecutor
    }

    func install(publicKey: String) async throws -> String {
        let result = try await commandExecutor.execute(AuthorizedKeysInstallPlan.command(publicKey: publicKey))
        let stdout = String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let stderr = String(data: result.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.exitStatus == 0 else {
            throw InstallError.failed((stderr?.isEmpty == false ? stderr : nil) ?? "Key deployment failed.")
        }
        return stdout?.isEmpty == false ? stdout! : "Key installed."
    }
}

/// One transfer as seen by the Live Activity. Carries no server or file name.
struct TermexActivityTransfer: Equatable, Sendable {
    enum Phase: String, Sendable { case running, retrying }
    var id: String
    var phase: Phase
    var isUpload: Bool
    var bytesTransferred: Int64
    var bytesTotal: Int64
}

/// Coherent, name-free snapshot: aggregate counts plus, when work is in
/// flight, the progress of exactly one transfer (the first running one, else
/// the first retrying one). No server is ever attributed to it.
struct TermexActivitySnapshot: Equatable, Sendable {
    static let progressBucketBytes: Int64 = 5 * 1024 * 1024

    var activeSessions: Int
    var runningTransfers: Int
    var retryingTransfers: Int = 0
    var operationID: String? = nil
    var transferPhase: String? = nil
    var transferBytesTransferred: Int64? = nil
    var transferBytesTotal: Int64? = nil
    var transferDirection: String? = nil

    init(
        activeSessions: Int,
        runningTransfers: Int,
        retryingTransfers: Int = 0,
        operationID: String? = nil,
        transferPhase: String? = nil,
        transferBytesTransferred: Int64? = nil,
        transferBytesTotal: Int64? = nil,
        transferDirection: String? = nil
    ) {
        self.activeSessions = activeSessions
        self.runningTransfers = runningTransfers
        self.retryingTransfers = retryingTransfers
        self.operationID = operationID
        self.transferPhase = transferPhase
        self.transferBytesTransferred = transferBytesTransferred
        self.transferBytesTotal = transferBytesTotal
        self.transferDirection = transferDirection
    }

    /// `transfers` must be ordered; non-running/retrying entries are ignored.
    init(activeSessions: Int, transfers: [TermexActivityTransfer]) {
        let live = transfers.filter { $0.phase == .running || $0.phase == .retrying }
        let chosen = live.first { $0.phase == .running } ?? live.first
        self.init(
            activeSessions: activeSessions,
            runningTransfers: live.filter { $0.phase == .running }.count,
            retryingTransfers: live.filter { $0.phase == .retrying }.count,
            operationID: chosen?.id,
            transferPhase: chosen?.phase.rawValue,
            transferBytesTransferred: chosen?.bytesTransferred,
            transferBytesTotal: chosen?.bytesTotal,
            transferDirection: chosen.map { $0.isUpload ? "up" : "down" }
        )
    }

    var totalTransfers: Int { runningTransfers + retryingTransfers }

    var shouldSurface: Bool {
        activeSessions > 0 || totalTransfers > 0
    }

    /// Changes on identity/state transitions always; byte progress only per bucket.
    var updateKey: [String] {
        let bucket = (transferBytesTransferred ?? 0) / Self.progressBucketBytes
        return [
            "\(activeSessions)", "\(runningTransfers)", "\(retryingTransfers)",
            operationID ?? "-", transferPhase ?? "-", transferDirection ?? "-", "\(bucket)",
        ]
    }
}
