import Foundation
import SshConfig

// MARK: - Public API

public struct ResolvedHostConfig: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var hostAlias: String
    public var hostName: String
    /// True when a concrete Host alias explicitly resolves to a HostName.
    public var isExplicitHostAlias: Bool?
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
        isExplicitHostAlias: Bool? = nil,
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
        self.isExplicitHostAlias = isExplicitHostAlias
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

public extension ResolvedHostConfig {
    /// OpenSSH's default IdentityFile list (ssh_config(5)), tried when no matching block sets
    /// IdentityFile. Not part of identityFiles, which stays explicit-only so password servers are
    /// not forced to key auth; used only to match imported keys by filename (#33).
    static let openSSHDefaultIdentityFiles: [String] = [
        "~/.ssh/id_rsa", "~/.ssh/id_ecdsa", "~/.ssh/id_ecdsa_sk",
        "~/.ssh/id_ed25519", "~/.ssh/id_ed25519_sk", "~/.ssh/id_dsa"
    ].map { ($0 as NSString).expandingTildeInPath }

    /// Explicit IdentityFile entries when present, else OpenSSH's defaults. Key matching only.
    var identityFilesForKeyMatching: [String] {
        identityFiles.isEmpty ? Self.openSSHDefaultIdentityFiles : identityFiles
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
    private let containsMatchBlock: Bool

    /// containsMatchBlock: the source text has a Match block, which SshConfig does not parse
    /// (it folds Match and its directives into the preceding Host). Matching is then ambiguous,
    /// so ForwardAgent from the config resolves to no for every host (#33).
    public init(config: ssh.Config, containsMatchBlock: Bool = false) {
        self.config = config
        self.containsMatchBlock = containsMatchBlock
    }

    public func resolve(host: String) -> ResolvedHostConfig? {
        guard !host.isEmpty else { return nil }
        let properties = config.resolve(for: host)
        var explicit = explicitOverrides(for: host)
        if containsMatchBlock {
            explicit.forwardAgent = .no
        }
        return resolvedHostConfig(
            host: host,
            properties: properties,
            explicit: explicit,
            isExplicitHostAlias: hasConcreteAlias(host)
        )
    }

    private func hasConcreteAlias(_ host: String) -> Bool {
        for candidate in config.hosts where candidate.properties.hostname != nil {
            var probe = candidate.properties
            probe.hostKeyAlias = matchProbeSentinel
            guard ssh.Config(ssh.Host(candidate.alias, probe)).resolve(for: host).hostKeyAlias == matchProbeSentinel else { continue }
            let aliases = candidate.alias.split(whereSeparator: { $0 == " " || $0 == "\t" })
            return aliases.contains(where: {
                isConcreteHostAlias(String($0)) && $0.caseInsensitiveCompare(host) == .orderedSame
            })
        }
        return false
    }

    /// SshConfig merges every lookup over `ssh.Properties.defaults` (IdentitiesOnly no,
    /// ForwardAgent no, six default IdentityFile paths), so a host that never sets them looks as
    /// if it did. Termex treats these as optional overrides of the server profile and the app
    /// defaults, so read them only from the Host blocks that actually match (#33).
    private func explicitOverrides(for host: String) -> ExplicitHostOverrides {
        var overrides = ExplicitHostOverrides()
        for candidate in config.hosts {
            let candidateProperties = candidate.properties
            guard candidateProperties.identityFile != nil
                || candidateProperties.identitiesOnly != nil
                || candidateProperties.forwardAgent != nil
                || candidateProperties.port != nil
            else { continue }
            // Host.match is internal to SshConfig; probe it through the public resolve with a
            // sentinel, so matching stays identical to the library's own.
            var probe = candidateProperties
            probe.hostKeyAlias = matchProbeSentinel
            let resolved = ssh.Config(ssh.Host(candidate.alias, probe)).resolve(for: host)
            guard resolved.hostKeyAlias == matchProbeSentinel else { continue }
            // First matching block wins, as in OpenSSH and SshConfig's own merge.
            overrides.identityFile = overrides.identityFile ?? candidateProperties.identityFile
            overrides.identitiesOnly = overrides.identitiesOnly ?? candidateProperties.identitiesOnly
            overrides.forwardAgent = overrides.forwardAgent ?? candidateProperties.forwardAgent
            overrides.port = overrides.port ?? candidateProperties.port
        }
        return overrides
    }

    public func resolveAllHosts() -> [ResolvedHostConfig] {
        let hostAliases = resolveHostAliases(from: config)
        return hostAliases.compactMap { resolve(host: $0) }
    }
}

public struct SSHConfigLoader {
    public init() {}

    public func load(from url: URL) throws -> SSHConfigResolver {
        let expanded = normalizedWhitespace(try expandedContents(from: url))
        let config = try ssh.Config.parse(expanded)
        return SSHConfigResolver(config: config, containsMatchBlock: containsMatchBlock(expanded))
    }

    public func expandedContents(from url: URL) throws -> String {
        let contents = try String(contentsOf: url, encoding: .utf8)
        let canonicalURL = canonicalFileURL(url)
        var budget = IncludeBudget()
        return try expandIncludes(
            in: contents,
            baseURL: canonicalURL.deletingLastPathComponent(),
            activeIncludes: [canonicalURL],
            depth: 0,
            budget: &budget
        )
    }
}

// MARK: - Private Helpers

private let matchProbeSentinel = "termex.configkit.match-probe"

/// OpenSSH splits keywords and arguments on spaces and tabs; SshConfig only on spaces, so a
/// tab between Host patterns would make the whole list one pattern (#33). Only Host lines are
/// rewritten: a tab inside another value (a quoted IdentityFile path) is kept as written.
private func normalizedWhitespace(_ contents: String) -> String {
    contents.components(separatedBy: "\n").map { line in
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let keyword = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).first,
              keyword.lowercased() == "host" else {
            return line
        }
        return line.replacingOccurrences(of: "\t", with: " ")
    }.joined(separator: "\n")
}

private func containsMatchBlock(_ contents: String) -> Bool {
    contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).contains { rawLine in
        let stripped = stripComments(from: String(rawLine)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let keyword = stripped.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).first else {
            return false
        }
        return keyword.lowercased() == "match"
    }
}

private struct ExplicitHostOverrides {
    var identityFile: [String]?
    var identitiesOnly: ssh.YesNo?
    var forwardAgent: ssh.ForwardAgent?
    var port: UInt16?
}

private func resolvedHostConfig(
    host: String,
    properties: ssh.Properties,
    explicit: ExplicitHostOverrides,
    isExplicitHostAlias: Bool
) -> ResolvedHostConfig {
    let forwardAgent: Bool? = {
        switch explicit.forwardAgent {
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
        isExplicitHostAlias: isExplicitHostAlias,
        user: properties.user,
        port: explicit.port.map { Int($0) },
        identityFiles: (explicit.identityFile ?? []).map(expandTilde),
        identitiesOnly: explicit.identitiesOnly.map { $0 == .yes },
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

/// Include fan-out limits (#47): nesting depth and the total number of files read per load.
let maximumIncludeDepth = 8
let maximumIncludeFiles = 256

private struct IncludeBudget {
    var filesRead = 0
}

private func canonicalFileURL(_ url: URL) -> URL {
    url.standardizedFileURL.resolvingSymlinksInPath()
}

private func expandIncludes(
    in contents: String,
    baseURL: URL,
    activeIncludes: Set<URL>,
    depth: Int,
    budget: inout IncludeBudget
) throws -> String {
    var expandedLines: [String] = []

    for rawLine in contents.split(separator: "\n", omittingEmptySubsequences: false) {
        let line = String(rawLine)
        let tokens = configTokens(in: line)
        if tokens.first?.lowercased() == "include" {
            let includePaths = Array(tokens.dropFirst())
            let resolved = try resolveIncludes(includePaths, baseURL: baseURL)
            for includeURL in resolved {
                guard !activeIncludes.contains(includeURL) else {
                    throw SSHConfigError.invalidConfig("SSH config Include cycle: \(includeURL.path)")
                }
                guard depth < maximumIncludeDepth else {
                    throw SSHConfigError.invalidConfig("SSH config Include depth exceeds \(maximumIncludeDepth).")
                }
                guard budget.filesRead < maximumIncludeFiles else {
                    throw SSHConfigError.invalidConfig("SSH config Include count exceeds \(maximumIncludeFiles) files.")
                }
                budget.filesRead += 1
                let content = try String(contentsOf: includeURL, encoding: .utf8)
                var nestedActiveIncludes = activeIncludes
                nestedActiveIncludes.insert(includeURL)
                let nested = try expandIncludes(
                    in: content,
                    baseURL: includeURL.deletingLastPathComponent(),
                    activeIncludes: nestedActiveIncludes,
                    depth: depth + 1,
                    budget: &budget
                )
                expandedLines.append(nested)
            }
        } else {
            expandedLines.append(line)
        }
    }

    return expandedLines.joined(separator: "\n")
}

/// Splits a config line into arguments on spaces and tabs. Double quotes group a token (and are
/// removed); an unquoted `#` starts a comment, a quoted one is data (#47).
private func configTokens(in line: String) -> [String] {
    var tokens: [String] = []
    var current = ""
    var hasToken = false
    var inQuotes = false
    for character in line {
        if inQuotes {
            if character == "\"" { inQuotes = false } else { current.append(character) }
        } else if character == "\"" {
            inQuotes = true
            hasToken = true
        } else if character == "#" {
            break
        } else if character == " " || character == "\t" || character == "\r" {
            if hasToken { tokens.append(current) }
            current = ""
            hasToken = false
        } else {
            current.append(character)
            hasToken = true
        }
    }
    if hasToken { tokens.append(current) }
    return tokens
}

/// Removes a trailing comment, leaving a `#` inside double quotes alone.
private func stripComments(from line: String) -> String {
    var inQuotes = false
    for index in line.indices {
        let character = line[index]
        if character == "\"" {
            inQuotes.toggle()
        } else if character == "#" && !inQuotes {
            return String(line[..<index])
        }
    }
    return line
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
