import Foundation
import CryptoKit
import Observation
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
            parts.append("\(key)=\(value)")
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
            command: parts.map(shellSingleQuoteIfNeeded).joined(separator: " "),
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

    private static func shellSingleQuoteIfNeeded(_ value: String) -> String {
        guard value.contains(where: { $0.isWhitespace || $0 == "'" }) else {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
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
            .split(separator: "\n", omittingEmptySubsequences: false)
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
    case recentCommand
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
        return items
            .map { ($0, score(item: $0, query: normalizedQuery, now: now)) }
            .filter { $0.1 > 0 }
            .sorted {
                if $0.1 != $1.1 { return $0.1 > $1.1 }
                return $0.0.title.localizedStandardCompare($1.0.title) == .orderedAscending
            }
            .map(\.0)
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
        case .recentCommand: categoryWeight = 40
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
        recentCommands: [DiagnosticsEvent],
        transfers: [TransferRecord],
        forwards: [PortForwardConfig]
    ) -> [CommandPaletteItem] {
        let serverItems = servers.map {
            CommandPaletteItem(
                id: "server:\($0.id.uuidString)",
                title: $0.displayName,
                subtitle: "\($0.username)@\($0.hostname):\($0.port)",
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
        let commandItems = recentCommands.map {
            CommandPaletteItem(
                id: "recent:\($0.id.uuidString)",
                title: $0.message,
                subtitle: $0.state,
                category: .recentCommand,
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
            CommandPaletteItem(id: "setting:theme", title: "Terminal Theme", subtitle: "Settings", category: .setting, keywords: ["color", "appearance"]),
            CommandPaletteItem(id: "setting:keys", title: "Keys", subtitle: "Settings", category: .setting, keywords: ["ssh", "identity"]),
            CommandPaletteItem(id: "setting:known-hosts", title: "Known Hosts", subtitle: "Settings", category: .setting, keywords: ["trust", "host"]),
        ]
        return serverItems + snippetItems + commandItems + transferItems + forwardItems + settingsItems
    }
}

enum KnownHostsImportExport {
    struct Summary: Equatable, Sendable {
        var imported: Int = 0
        var updated: Int = 0
        var skipped: Int = 0
    }

    static func importKnownHosts(text: String, context: ModelContext) throws -> Summary {
        var summary = Summary()
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            guard let parsed = parseKnownHostLine(line) else {
                if !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !line.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#") {
                    summary.skipped += 1
                }
                continue
            }
            let hostname = parsed.hostname
            let port = parsed.port
            let descriptor = FetchDescriptor<KnownHostRecord>(
                predicate: #Predicate { $0.hostname == hostname && $0.port == port }
            )
            if let existing = try context.fetch(descriptor).first {
                existing.keyType = parsed.keyType
                existing.keyFingerprint = parsed.fingerprint
                existing.publicKeyLine = parsed.publicKeyLine
                summary.updated += 1
            } else {
                context.insert(
                    KnownHostRecord(
                        hostname: parsed.hostname,
                        port: parsed.port,
                        keyFingerprint: parsed.fingerprint,
                        keyType: parsed.keyType,
                        publicKeyLine: parsed.publicKeyLine
                    )
                )
                summary.imported += 1
            }
        }
        try context.save()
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

    private static func parseKnownHostLine(_ line: String) -> (hostname: String, port: Int, keyType: String, fingerprint: String, publicKeyLine: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
        let parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count >= 3,
              !parts[0].hasPrefix("|"),
              let endpoint = parseEndpoint(parts[0]),
              Data(base64Encoded: parts[2]) != nil
        else {
            return nil
        }
        let publicBlob = Data(base64Encoded: parts[2]) ?? Data()
        let fingerprint = "SHA256:\(Data(SHA256.hash(data: publicBlob)).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "=")))"
        let keyLine = "\(parts[1]) \(parts[2])" + (parts.count > 3 ? " \(parts.dropFirst(3).joined(separator: " "))" : "")
        return (endpoint.hostname, endpoint.port, parts[1], fingerprint, keyLine)
    }

    private static func parseEndpoint(_ value: String) -> (hostname: String, port: Int)? {
        let firstHost = value.split(separator: ",").first.map(String.init) ?? value
        if firstHost.hasPrefix("["),
           let end = firstHost.firstIndex(of: "]") {
            let host = String(firstHost[firstHost.index(after: firstHost.startIndex)..<end])
            let suffix = firstHost[firstHost.index(after: end)...]
            let port = suffix.hasPrefix(":") ? Int(suffix.dropFirst()) : nil
            return host.isEmpty ? nil : (host, port ?? 22)
        }
        return firstHost.isEmpty ? nil : (firstHost, 22)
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
        case partial
        case blocked

        var label: String {
            switch self {
            case .ready:
                return "Ready"
            case .partial:
                return "Partial"
            case .blocked:
                return "Blocked"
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
                availability: .ready,
                detail: "Tailscale API import stores tokens in secure storage."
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
        let ready = statuses.filter { $0.availability == .ready }.count
        let blocked = statuses.filter { $0.availability == .blocked }.count
        return "\(ready) ready, \(blocked) blocked"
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
        guard let originalHash, let currentHash else { return false }
        return originalHash != currentHash
    }
}

protocol RemoteFileEditorBackend: AnyObject {
    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile
    func saveFile(path: String, contents: Data) async throws -> String
}

@MainActor @Observable
final class RemoteFileEditorViewModel: Identifiable {
    enum EditorError: LocalizedError {
        case nonUTF8

        var errorDescription: String? {
            switch self {
            case .nonUTF8:
                return "This file is not UTF-8 text."
            }
        }
    }

    let id = UUID()
    private let backend: any RemoteFileEditorBackend
    private(set) var draft: RemoteEditDraft
    private(set) var isLoading = false
    private(set) var isSaving = false
    var text: String
    var errorMessage: String?

    init(draft: RemoteEditDraft, backend: any RemoteFileEditorBackend) {
        self.draft = draft
        self.backend = backend
        self.text = String(data: draft.contents, encoding: .utf8) ?? ""
    }

    var title: String {
        draft.displayName
    }

    var hasUnsavedChanges: Bool {
        Data(text.utf8) != draft.contents
    }

    func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let loaded = try await backend.loadFile(path: draft.remotePath)
            guard let decoded = String(data: loaded.contents, encoding: .utf8) else {
                throw EditorError.nonUTF8
            }
            draft.contents = loaded.contents
            draft.originalHash = loaded.hash
            text = decoded
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        do {
            let contents = Data(text.utf8)
            let current = try await backend.loadFile(path: draft.remotePath)
            if draft.hasConflict(currentHash: current.hash) {
                errorMessage = "Remote file changed since it was opened. Reload before saving."
                return
            }
            let hash = try await backend.saveFile(path: draft.remotePath, contents: contents)
            draft.contents = contents
            draft.originalHash = hash
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct OfflineRemoteFileCacheKey: Equatable, Sendable {
    var serverID: UUID
    var remotePath: String

    var relativePath: String {
        "\(serverID.uuidString)/\(safeRemotePath)"
    }

    private var safeRemotePath: String {
        let trimmed = remotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let scalars = trimmed.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar)
                || scalar == "."
                || scalar == "-"
            {
                return Character(scalar)
            }
            return "_"
        }
        let value = String(scalars)
        return value.isEmpty ? "root" : value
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
        return try JSONDecoder().decode(OfflineRemoteDirectorySnapshot.self, from: data)
    }

    private func directorySnapshotURL(serverID: UUID, remotePath: String) -> URL {
        let key = OfflineRemoteFileCacheKey(serverID: serverID, remotePath: remotePath)
        return rootURL.appendingPathComponent(key.relativePath).appendingPathExtension("json")
    }
}

enum AuthorizedKeysInstallPlan {
    static func command(publicKey: String) -> String {
        let key = shellSingleQuote(publicKey.trimmingCharacters(in: .whitespacesAndNewlines))
        return [
            "mkdir -p ~/.ssh",
            "chmod 700 ~/.ssh",
            "touch ~/.ssh/authorized_keys",
            "(grep -qxF \(key) ~/.ssh/authorized_keys || printf '%s\\n' \(key) >> ~/.ssh/authorized_keys)",
            "chmod 600 ~/.ssh/authorized_keys",
        ].joined(separator: " && ")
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

struct TermexActivitySnapshot: Equatable, Sendable {
    var activeSessions: Int
    var runningTransfers: Int
    var latestRenderHealth: String?
    var activeServerName: String? = nil
    var transferFileName: String? = nil
    var transferBytesTransferred: Int64? = nil
    var transferBytesTotal: Int64? = nil
    var transferDirection: String? = nil

    var shouldSurface: Bool {
        activeSessions > 0 || runningTransfers > 0
    }

    var summary: String {
        var parts = [
            activeServerName ?? "\(activeSessions) \(activeSessions == 1 ? "session" : "sessions")",
            "\(runningTransfers) \(runningTransfers == 1 ? "transfer" : "transfers")",
        ]
        if let latestRenderHealth, !latestRenderHealth.isEmpty {
            parts.append(latestRenderHealth)
        }
        return parts.joined(separator: ", ")
    }
}
