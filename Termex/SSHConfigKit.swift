import Foundation

// MARK: - Public API

struct ResolvedHostConfig: Identifiable, Codable, Equatable {
    var id: UUID
    var hostAlias: String
    var hostName: String
    var user: String?
    var port: Int?
    var identityFiles: [String]
    var identitiesOnly: Bool?
    var forwardAgent: Bool?
    var proxyJump: [String]
    var localForwards: [SSHForwardSpec]
    var remoteForwards: [SSHForwardSpec]
    var dynamicForwards: [SSHForwardSpec]
    var hostKeyAlgorithms: [String]
    var pubkeyAcceptedAlgorithms: [String]
    var serverAliveInterval: Int?
    var serverAliveCountMax: Int?

    init(
        id: UUID = UUID(),
        hostAlias: String,
        hostName: String,
        user: String? = nil,
        port: Int? = nil,
        identityFiles: [String] = [],
        identitiesOnly: Bool? = nil,
        forwardAgent: Bool? = nil,
        proxyJump: [String] = [],
        localForwards: [SSHForwardSpec] = [],
        remoteForwards: [SSHForwardSpec] = [],
        dynamicForwards: [SSHForwardSpec] = [],
        hostKeyAlgorithms: [String] = [],
        pubkeyAcceptedAlgorithms: [String] = [],
        serverAliveInterval: Int? = nil,
        serverAliveCountMax: Int? = nil
    ) {
        self.id = id
        self.hostAlias = hostAlias
        self.hostName = hostName
        self.user = user
        self.port = port
        self.identityFiles = identityFiles
        self.identitiesOnly = identitiesOnly
        self.forwardAgent = forwardAgent
        self.proxyJump = proxyJump
        self.localForwards = localForwards
        self.remoteForwards = remoteForwards
        self.dynamicForwards = dynamicForwards
        self.hostKeyAlgorithms = hostKeyAlgorithms
        self.pubkeyAcceptedAlgorithms = pubkeyAcceptedAlgorithms
        self.serverAliveInterval = serverAliveInterval
        self.serverAliveCountMax = serverAliveCountMax
    }
}

struct SSHForwardSpec: Identifiable, Codable, Equatable {
    enum Kind: String, Codable {
        case local
        case remote
        case dynamic
    }

    var id: UUID
    var kind: Kind
    var bindAddress: String
    var bindPort: Int
    var targetHost: String?
    var targetPort: Int?

    init(
        id: UUID = UUID(),
        kind: Kind,
        bindAddress: String,
        bindPort: Int,
        targetHost: String? = nil,
        targetPort: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.bindAddress = bindAddress
        self.bindPort = bindPort
        self.targetHost = targetHost
        self.targetPort = targetPort
    }
}

enum SSHConfigError: Error, LocalizedError {
    case invalidConfig(String)

    var errorDescription: String? {
        switch self {
        case .invalidConfig(let message):
            return message
        }
    }
}

struct SSHConfigResolver {
    private let entries: [SSHConfigEntry]

    init(entries: [SSHConfigEntry]) {
        self.entries = entries
    }

    func resolve(host: String) -> ResolvedHostConfig? {
        var resolved = SSHConfigOptions()
        var matched = false

        for entry in entries {
            if entry.matches(host: host) {
                matched = true
                resolved.merge(with: entry.options)
            }
        }

        guard matched else { return nil }

        return ResolvedHostConfig(
            hostAlias: host,
            hostName: resolved.hostName ?? host,
            user: resolved.user,
            port: resolved.port,
            identityFiles: resolved.identityFiles,
            identitiesOnly: resolved.identitiesOnly,
            forwardAgent: resolved.forwardAgent,
            proxyJump: resolved.proxyJump,
            localForwards: resolved.localForwards,
            remoteForwards: resolved.remoteForwards,
            dynamicForwards: resolved.dynamicForwards,
            hostKeyAlgorithms: resolved.hostKeyAlgorithms,
            pubkeyAcceptedAlgorithms: resolved.pubkeyAcceptedAlgorithms,
            serverAliveInterval: resolved.serverAliveInterval,
            serverAliveCountMax: resolved.serverAliveCountMax
        )
    }

    func resolveAllHosts() -> [ResolvedHostConfig] {
        let hostAliases = entries
            .flatMap { $0.hostAliases }
            .filter { $0 != "*" }
        let uniqueHosts = Array(Set(hostAliases)).sorted()
        return uniqueHosts.compactMap { resolve(host: $0) }
    }
}

struct SSHConfigLoader {
    func load(from url: URL) throws -> SSHConfigResolver {
        let parser = SSHConfigParser()
        let entries = try parser.parse(url: url)
        return SSHConfigResolver(entries: entries)
    }
}

// MARK: - Private Helpers

private struct SSHConfigEntry {
    let hostAliases: [String]
    let patterns: [HostPattern]
    var options: SSHConfigOptions

    func matches(host: String) -> Bool {
        guard !patterns.isEmpty else { return false }
        var matched = false
        for pattern in patterns {
            if pattern.isMatch(host: host) {
                matched = true
            }
            if pattern.isNegated, pattern.isMatch(host: host) {
                return false
            }
        }
        return matched
    }
}

private struct SSHConfigOptions: Equatable {
    var hostName: String?
    var user: String?
    var port: Int?
    var identityFiles: [String] = []
    var identitiesOnly: Bool?
    var forwardAgent: Bool?
    var proxyJump: [String] = []
    var localForwards: [SSHForwardSpec] = []
    var remoteForwards: [SSHForwardSpec] = []
    var dynamicForwards: [SSHForwardSpec] = []
    var hostKeyAlgorithms: [String] = []
    var pubkeyAcceptedAlgorithms: [String] = []
    var serverAliveInterval: Int?
    var serverAliveCountMax: Int?

    mutating func merge(with other: SSHConfigOptions) {
        if hostName == nil { hostName = other.hostName }
        if user == nil { user = other.user }
        if port == nil { port = other.port }
        if identitiesOnly == nil { identitiesOnly = other.identitiesOnly }
        if forwardAgent == nil { forwardAgent = other.forwardAgent }
        if serverAliveInterval == nil { serverAliveInterval = other.serverAliveInterval }
        if serverAliveCountMax == nil { serverAliveCountMax = other.serverAliveCountMax }

        identityFiles.append(contentsOf: other.identityFiles)
        proxyJump.append(contentsOf: other.proxyJump)
        localForwards.append(contentsOf: other.localForwards)
        remoteForwards.append(contentsOf: other.remoteForwards)
        dynamicForwards.append(contentsOf: other.dynamicForwards)
        hostKeyAlgorithms.append(contentsOf: other.hostKeyAlgorithms)
        pubkeyAcceptedAlgorithms.append(contentsOf: other.pubkeyAcceptedAlgorithms)
    }
}

private struct HostPattern {
    let rawValue: String
    let isNegated: Bool

    init(_ value: String) {
        if value.hasPrefix("!") {
            isNegated = true
            rawValue = String(value.dropFirst())
        } else {
            isNegated = false
            rawValue = value
        }
    }

    func isMatch(host: String) -> Bool {
        wildcardMatch(pattern: rawValue.lowercased(), value: host.lowercased())
    }
}

private struct SSHConfigParser {
    func parse(url: URL) throws -> [SSHConfigEntry] {
        let contents = try String(contentsOf: url, encoding: .utf8)
        let baseURL = url.deletingLastPathComponent()
        return try parse(contents: contents, baseURL: baseURL)
    }

    private func parse(contents: String, baseURL: URL) throws -> [SSHConfigEntry] {
        var entries: [SSHConfigEntry] = []
        var current = SSHConfigEntry(hostAliases: ["*"], patterns: [HostPattern("*")], options: SSHConfigOptions())

        for rawLine in contents.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = stripComments(from: String(rawLine)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let keyword = parts.first?.lowercased() else { continue }
            let value = parts.dropFirst().joined(separator: " ")

            switch keyword {
            case "host":
                if current.options != SSHConfigOptions() || !entries.isEmpty {
                    entries.append(current)
                }
                let hostValues = parts.dropFirst().map(String.init)
                let patterns = hostValues.map(HostPattern.init)
                current = SSHConfigEntry(hostAliases: hostValues, patterns: patterns, options: SSHConfigOptions())
            case "include":
                let includePaths = value.split(separator: " ").map(String.init)
                let expanded = try resolveIncludes(includePaths, baseURL: baseURL)
                for includeURL in expanded {
                    let included = try parse(url: includeURL)
                    entries.append(contentsOf: included)
                }
            default:
                apply(keyword: keyword, value: value, to: &current.options)
            }
        }

        entries.append(current)
        return entries
    }

    private func stripComments(from line: String) -> String {
        guard let hashIndex = line.firstIndex(of: "#") else { return line }
        return String(line[..<hashIndex])
    }

    private func resolveIncludes(_ paths: [String], baseURL: URL) throws -> [URL] {
        var results: [URL] = []
        let fileManager = FileManager.default

        for path in paths {
            let resolvedPath = (path as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: resolvedPath, relativeTo: baseURL)
            let standardized = url.standardizedFileURL

            if standardized.path.contains("*") || standardized.path.contains("?") {
                let matches = try globMatch(patternURL: standardized)
                results.append(contentsOf: matches)
            } else if fileManager.fileExists(atPath: standardized.path) {
                results.append(standardized)
            }
        }
        return results
    }

    private func globMatch(patternURL: URL) throws -> [URL] {
        let fileManager = FileManager.default
        let directory = patternURL.deletingLastPathComponent()
        let pattern = patternURL.lastPathComponent
        let files = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return files.filter { wildcardMatch(pattern: pattern, value: $0.lastPathComponent) }
    }

    private func apply(keyword: String, value: String, to options: inout SSHConfigOptions) {
        switch keyword {
        case "hostname":
            options.hostName = value
        case "user":
            options.user = value
        case "port":
            options.port = Int(value)
        case "identityfile":
            options.identityFiles.append(expandTilde(in: value))
        case "identitiesonly":
            options.identitiesOnly = parseBool(value)
        case "forwardagent":
            options.forwardAgent = parseBool(value)
        case "proxyjump":
            options.proxyJump.append(contentsOf: value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        case "localforward":
            if let spec = parseForward(kind: .local, value: value) {
                options.localForwards.append(spec)
            }
        case "remoteforward":
            if let spec = parseForward(kind: .remote, value: value) {
                options.remoteForwards.append(spec)
            }
        case "dynamicforward":
            if let spec = parseDynamicForward(value: value) {
                options.dynamicForwards.append(spec)
            }
        case "hostkeyalgorithms":
            options.hostKeyAlgorithms.append(contentsOf: splitList(value))
        case "pubkeyacceptedalgorithms", "pubkeyacceptedkeytypes":
            options.pubkeyAcceptedAlgorithms.append(contentsOf: splitList(value))
        case "serveraliveinterval":
            options.serverAliveInterval = Int(value)
        case "serveralivecountmax":
            options.serverAliveCountMax = Int(value)
        default:
            break
        }
    }

    private func splitList(_ value: String) -> [String] {
        value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private func expandTilde(in value: String) -> String {
        (value as NSString).expandingTildeInPath
    }

    private func parseBool(_ value: String) -> Bool? {
        switch value.lowercased() {
        case "yes", "true", "on":
            return true
        case "no", "false", "off":
            return false
        default:
            return nil
        }
    }

    private func parseForward(kind: SSHForwardSpec.Kind, value: String) -> SSHForwardSpec? {
        let parts = value.split(separator: " ").map(String.init)
        guard parts.count >= 2 else { return nil }
        let bind = parseBindAddress(parts[0])
        let target = parseTarget(parts[1])
        guard let bindPort = bind.port, let targetHost = target.host, let targetPort = target.port else { return nil }
        return SSHForwardSpec(
            kind: kind,
            bindAddress: bind.address ?? "127.0.0.1",
            bindPort: bindPort,
            targetHost: targetHost,
            targetPort: targetPort
        )
    }

    private func parseDynamicForward(value: String) -> SSHForwardSpec? {
        let parts = value.split(separator: " ").map(String.init)
        guard let bind = parts.first else { return nil }
        let bindInfo = parseBindAddress(bind)
        guard let bindPort = bindInfo.port else { return nil }
        return SSHForwardSpec(
            kind: .dynamic,
            bindAddress: bindInfo.address ?? "127.0.0.1",
            bindPort: bindPort
        )
    }

    private func parseBindAddress(_ value: String) -> (address: String?, port: Int?) {
        let parts = value.split(separator: ":").map(String.init)
        if parts.count == 1 {
            return (nil, Int(parts[0]))
        }
        if parts.count == 2 {
            return (parts[0], Int(parts[1]))
        }
        return (nil, nil)
    }

    private func parseTarget(_ value: String) -> (host: String?, port: Int?) {
        let parts = value.split(separator: ":").map(String.init)
        if parts.count == 2 {
            return (parts[0], Int(parts[1]))
        }
        return (nil, nil)
    }
}

private func wildcardMatch(pattern: String, value: String) -> Bool {
    let patternChars = Array(pattern)
    let valueChars = Array(value)
    var patternIndex = 0
    var valueIndex = 0
    var starIndex: Int?
    var matchIndex = 0

    while valueIndex < valueChars.count {
        if patternIndex < patternChars.count,
           (patternChars[patternIndex] == "?" || patternChars[patternIndex] == valueChars[valueIndex]) {
            patternIndex += 1
            valueIndex += 1
        } else if patternIndex < patternChars.count, patternChars[patternIndex] == "*" {
            starIndex = patternIndex
            matchIndex = valueIndex
            patternIndex += 1
        } else if let star = starIndex {
            patternIndex = star + 1
            matchIndex += 1
            valueIndex = matchIndex
        } else {
            return false
        }
    }

    while patternIndex < patternChars.count, patternChars[patternIndex] == "*" {
        patternIndex += 1
    }

    return patternIndex == patternChars.count
}
