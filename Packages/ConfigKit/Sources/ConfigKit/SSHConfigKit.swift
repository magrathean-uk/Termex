import Foundation
import SshConfig

// MARK: - Public API

public struct ResolvedHostConfig: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var hostAlias: String
    public var hostName: String
    public var user: String?
    public var port: Int?
    public var identityFiles: [String]
    public var identitiesOnly: Bool?
    public var forwardAgent: Bool?
    public var proxyJump: [String]
    public var localForwards: [SSHForwardSpec]
    public var remoteForwards: [SSHForwardSpec]
    public var dynamicForwards: [SSHForwardSpec]
    public var hostKeyAlgorithms: [String]
    public var pubkeyAcceptedAlgorithms: [String]
    public var serverAliveInterval: Int?
    public var serverAliveCountMax: Int?

    public init(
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

public struct SSHForwardSpec: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case local
        case remote
        case dynamic
    }

    public var id: UUID
    public var kind: Kind
    public var bindAddress: String
    public var bindPort: Int
    public var targetHost: String?
    public var targetPort: Int?

    public init(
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

public enum SSHConfigError: Error, LocalizedError {
    case invalidConfig(String)
    case missingConfigFile

    public var errorDescription: String? {
        switch self {
        case .invalidConfig(let message):
            return message
        case .missingConfigFile:
            return "SSH config file not found."
        }
    }
}

public struct SSHConfigResolver {
    private let config: ssh.Config

    public init(config: ssh.Config) {
        self.config = config
    }

    public func resolve(host: String) -> ResolvedHostConfig? {
        guard !host.isEmpty else { return nil }
        let properties = config.resolve(for: host)
        return resolvedHostConfig(host: host, properties: properties)
    }

    public func resolveAllHosts() -> [ResolvedHostConfig] {
        let hostAliases = resolveHostAliases(from: config)
        return hostAliases.compactMap { resolve(host: $0) }
    }
}

public struct SSHConfigLoader {
    public init() {}

    public func load(from url: URL) throws -> SSHConfigResolver {
        let expanded = try expandedContents(from: url)
        let config = try ssh.Config.parse(expanded)
        return SSHConfigResolver(config: config)
    }

    public func expandedContents(from url: URL) throws -> String {
        let contents = try String(contentsOf: url, encoding: .utf8)
        let canonicalURL = canonicalFileURL(url)
        return try expandIncludes(
            in: contents,
            baseURL: canonicalURL.deletingLastPathComponent(),
            activeIncludes: [canonicalURL]
        )
    }
}

// MARK: - Private Helpers

private func resolvedHostConfig(host: String, properties: ssh.Properties) -> ResolvedHostConfig {
    let forwardAgent: Bool? = {
        switch properties.forwardAgent {
        case .yes?, .socket?, .environmentVariable?:
            return true
        case .no?:
            return false
        default:
            return nil
        }
    }()

    let localForwards = (properties.localForward ?? []).compactMap {
        parseForward(kind: .local, forwarding: $0)
    }
    let remoteForwards = (properties.remoteForward ?? []).compactMap {
        parseForward(kind: .remote, forwarding: $0)
    }

    var dynamicForwards: [SSHForwardSpec] = []
    if let dynamic = properties.dynamicForward,
       let spec = parseDynamicForward(value: dynamic) {
        dynamicForwards = [spec]
    }

    return ResolvedHostConfig(
        hostAlias: host,
        hostName: properties.hostname ?? host,
        user: properties.user,
        port: properties.port.map { Int($0) },
        identityFiles: (properties.identityFile ?? []).map(expandTilde),
        identitiesOnly: properties.identitiesOnly.map { $0 == .yes },
        forwardAgent: forwardAgent,
        proxyJump: properties.proxyJump ?? [],
        localForwards: localForwards,
        remoteForwards: remoteForwards,
        dynamicForwards: dynamicForwards,
        hostKeyAlgorithms: properties.hostKeyAlgorithms ?? [],
        pubkeyAcceptedAlgorithms: properties.pubkeyAcceptedAlgorithms ?? [],
        serverAliveInterval: properties.serverAliveInterval.map { Int($0) },
        serverAliveCountMax: properties.serverAliveCountMax.map { Int($0) }
    )
}

private func resolveHostAliases(from config: ssh.Config) -> [String] {
    let aliases = config.hosts.flatMap { host in
        host.alias
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .map(String.init)
    }

    let filtered = aliases.filter { isConcreteHostAlias($0) }
    return Array(Set(filtered)).sorted()
}

private func isConcreteHostAlias(_ value: String) -> Bool {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    if trimmed.hasPrefix("!") { return false }
    return !trimmed.contains("*") && !trimmed.contains("?")
}

private func parseForward(kind: SSHForwardSpec.Kind, forwarding: ssh.Forwarding) -> SSHForwardSpec? {
    let bind = parseBindAddress(forwarding.bind)
    let target = forwarding.host.flatMap(parseTarget)
    guard let bindPort = bind.port else { return nil }
    return SSHForwardSpec(
        kind: kind,
        bindAddress: bind.address ?? "127.0.0.1",
        bindPort: bindPort,
        targetHost: target?.host,
        targetPort: target?.port
    )
}

private func parseDynamicForward(value: String) -> SSHForwardSpec? {
    let bindInfo = parseBindAddress(value)
    guard let bindPort = bindInfo.port else { return nil }
    return SSHForwardSpec(
        kind: .dynamic,
        bindAddress: bindInfo.address ?? "127.0.0.1",
        bindPort: bindPort
    )
}

private func parseBindAddress(_ value: String) -> (address: String?, port: Int?) {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return (nil, nil) }

    if trimmed.hasPrefix("["),
       let closingBracket = trimmed.firstIndex(of: "]") {
        let addressStart = trimmed.index(after: trimmed.startIndex)
        let address = String(trimmed[addressStart..<closingBracket])
        let remainder = trimmed[trimmed.index(after: closingBracket)...]
        guard remainder.first == ":" else {
            return (address, nil)
        }
        let portString = String(remainder.dropFirst())
        return (address, Int(portString))
    }

    if let port = Int(trimmed) {
        return (nil, port)
    }

    let parts = trimmed.split(separator: ":", maxSplits: 1).map(String.init)
    guard parts.count == 2 else {
        return (trimmed, nil)
    }
    return (parts[0], Int(parts[1]))
}

private func parseTarget(_ value: String) -> (host: String?, port: Int?) {
    let parts = value.split(separator: ":").map(String.init)
    if parts.count == 2 {
        return (parts[0], Int(parts[1]))
    }
    return (nil, nil)
}

private func expandTilde(_ value: String) -> String {
    (value as NSString).expandingTildeInPath
}

private let maximumIncludeDepth = 64

private func canonicalFileURL(_ url: URL) -> URL {
    url.standardizedFileURL.resolvingSymlinksInPath()
}

private func expandIncludes(
    in contents: String,
    baseURL: URL,
    activeIncludes: Set<URL>
) throws -> String {
    var expandedLines: [String] = []

    for rawLine in contents.split(separator: "\n", omittingEmptySubsequences: false) {
        let line = String(rawLine)
        let stripped = stripComments(from: line).trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = stripped.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        if tokens.first?.lowercased() == "include" {
            let includePaths = Array(tokens.dropFirst())
            let resolved = try resolveIncludes(includePaths, baseURL: baseURL)
            for includeURL in resolved {
                guard !activeIncludes.contains(includeURL) else {
                    throw SSHConfigError.invalidConfig("SSH config Include cycle: \(includeURL.path)")
                }
                guard activeIncludes.count < maximumIncludeDepth else {
                    throw SSHConfigError.invalidConfig("SSH config Include depth exceeds \(maximumIncludeDepth).")
                }
                let content = try String(contentsOf: includeURL, encoding: .utf8)
                var nestedActiveIncludes = activeIncludes
                nestedActiveIncludes.insert(includeURL)
                let nested = try expandIncludes(
                    in: content,
                    baseURL: includeURL.deletingLastPathComponent(),
                    activeIncludes: nestedActiveIncludes
                )
                expandedLines.append(nested)
            }
        } else {
            expandedLines.append(line)
        }
    }

    return expandedLines.joined(separator: "\n")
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
        let standardized = canonicalFileURL(url)

        if standardized.path.contains("*") || standardized.path.contains("?") {
            let matches = try globMatch(patternURL: standardized)
            results.append(contentsOf: matches)
        } else {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: standardized.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                results.append(standardized)
            }
        }
    }
    return results
}

private func globMatch(patternURL: URL) throws -> [URL] {
    let fileManager = FileManager.default
    let directory = patternURL.deletingLastPathComponent()
    let pattern = patternURL.lastPathComponent
    // Like OpenSSH glob(3): a missing or unreadable directory simply has no matches.
    guard let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
        return []
    }
    return files
        .filter { url in
            let name = url.lastPathComponent
            // Wildcards never match a leading "." unless the pattern itself starts with one.
            if name.hasPrefix(".") && !pattern.hasPrefix(".") { return false }
            guard wildcardMatch(pattern: pattern, value: name) else { return false }
            // fileExists follows symlinks, so links to regular files still count.
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
        .map(canonicalFileURL)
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
