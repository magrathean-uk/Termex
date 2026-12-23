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
    /// A ProxyCommand that is more than a plain `ssh -W` jump, or a placeholder for the route of a
    /// Match block that may apply. Termex can follow neither, so whoever connects must refuse the
    /// host rather than contact it directly.
    public var proxyCommand: String?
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
        proxyCommand: String? = nil,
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
        self.proxyCommand = proxyCommand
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
    /// IdentityFile. Not part of identityFiles, which stays explicit-only: a key that merely has a
    /// default name must never displace a key chosen for the server. Used only to match imported
    /// keys by filename (#33).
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
    /// The routes of Match blocks by the ProxyCommand that stands for them in `config`.
    private let matchRoutes: [String: MatchRoute]

    /// containsMatchBlock: the source text has a Match block, which SshConfig does not parse and
    /// SSHConfigLoader leaves out. Matching is then ambiguous, so ForwardAgent from the config
    /// resolves to no for every host (#33).
    public init(config: ssh.Config, containsMatchBlock: Bool = false) {
        self.init(config: config, containsMatchBlock: containsMatchBlock, matchRoutes: [:])
    }

    fileprivate init(config: ssh.Config, containsMatchBlock: Bool, matchRoutes: [String: MatchRoute]) {
        self.config = config
        self.containsMatchBlock = containsMatchBlock
        self.matchRoutes = matchRoutes
    }

    /// False when the text held no Host block, so that nothing in it can apply to any host.
    public var hasHostBlocks: Bool { !config.hosts.isEmpty }

    /// `savedPort` is the port of the saved server, which counts where the config sets none. It tells
    /// a host from a jump host with the same name on another port.
    public func resolve(host: String, savedPort: Int? = nil) -> ResolvedHostConfig? {
        guard !host.isEmpty else { return nil }
        let properties = config.resolve(for: host)
        var explicit = explicitOverrides(for: host, savedPort: savedPort)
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
    private func explicitOverrides(for host: String, savedPort: Int?) -> ExplicitHostOverrides {
        var overrides = ExplicitHostOverrides()
        let blocks = matchingBlocks(for: host)
        for (index, candidateProperties) in blocks.enumerated() {
            // First matching block wins, as in OpenSSH and SshConfig's own merge.
            overrides.identityFile = overrides.identityFile ?? candidateProperties.identityFile
            overrides.identitiesOnly = overrides.identitiesOnly ?? candidateProperties.identitiesOnly
            overrides.forwardAgent = overrides.forwardAgent ?? candidateProperties.forwardAgent
            overrides.port = overrides.port ?? candidateProperties.port
            if overrides.proxyJump == nil, overrides.proxyCommand == nil {
                if let route = matchRoutes[candidateProperties.proxyCommand ?? ""],
                   !mayApply(
                       route, to: host, savedPort: savedPort, blocks: blocks, blocksAbove: Array(blocks.prefix(index))
                   ) {
                    continue
                }
                overrides.proxyJump = candidateProperties.proxyJump
                overrides.proxyCommand = candidateProperties.proxyCommand
            }
        }
        return overrides
    }

    /// The settings of the Host blocks that match the host, in file order.
    private func matchingBlocks(for host: String) -> [ssh.Properties] {
        config.hosts.filter { candidate in
            // Host.match is internal to SshConfig; probe it through the public resolve with a
            // sentinel, so matching stays identical to the library's own.
            var probe = candidate.properties
            probe.hostKeyAlias = matchProbeSentinel
            let resolved = ssh.Config(ssh.Host(candidate.alias, probe)).resolve(for: host)
            return resolved.hostKeyAlias == matchProbeSentinel
        }.map { $0.properties }
    }

    /// False only when the route of a Match block certainly leaves the host alone. Its `host` and
    /// `originalhost` lists can be checked here; any other condition may hold.
    private func mayApply(
        _ route: MatchRoute,
        to host: String,
        savedPort: Int?,
        blocks: [ssh.Properties],
        blocksAbove: [ssh.Properties]
    ) -> Bool {
        let finalName = resolvedHostName(for: host, in: blocks)
        // `host` means the HostName set so far, except on the second pass of `canonical` and `final`.
        let isSecondPass = route.conditions.contains { ["canonical", "final"].contains($0.lowercased()) }
        let targetName = isSecondPass ? finalName : resolvedHostName(for: host, in: blocksAbove)

        var conditions = route.conditions[...]
        while let condition = conditions.popFirst() {
            let parts = condition.split(separator: "=", maxSplits: 1).map(String.init)
            var keyword = (parts.first ?? "").lowercased()
            let isNegated = keyword.hasPrefix("!")
            if isNegated {
                keyword.removeFirst()
            }
            if ["all", "canonical", "final"].contains(keyword) { continue }
            let argument = parts.count == 2 ? parts[1] : conditions.popFirst()
            guard let patterns = argument, keyword == "host" || keyword == "originalhost" else { continue }
            let name = keyword == "host" ? targetName : host
            if matchesPatternList(patterns, value: name) == isNegated { return false }
        }

        // `Match host *.example` with `ProxyJump bastion.example` also names the bastion for itself.
        // It is reached without that route, or no server could use it as its saved jump host.
        guard let login = route.firstJump?.split(separator: "@").last else { return true }
        let jump = parseBindAddress(String(login))
        guard let jumpAlias = jump.address else { return true }
        let jumpBlocks = matchingBlocks(for: jumpAlias)
        let jumpName = resolvedHostName(for: jumpAlias, in: jumpBlocks)
        let jumpPort = jump.port ?? configuredPort(in: jumpBlocks) ?? 22
        let isItself = jumpName.caseInsensitiveCompare(finalName) == .orderedSame
            && (configuredPort(in: blocks) ?? savedPort ?? jumpPort) == jumpPort
        return !isItself
    }

    public func resolveAllHosts() -> [ResolvedHostConfig] {
        let hostAliases = resolveHostAliases(from: config)
        return hostAliases.compactMap { resolve(host: $0) }
    }
}

public struct SSHConfigLoader {
    public init() {}

    public func load(from url: URL) throws -> SSHConfigResolver {
        try load(expandedContents: expandedContents(from: url))
    }

    /// Parses text that `expandedContents(from:)` returned, without a file in between.
    public func load(expandedContents: String) throws -> SSHConfigResolver {
        let parsable = parsableContents(expandedContents)
        if let line = lineWithLoneQuote(in: parsable.text) {
            throw SSHConfigError.invalidConfig("A quotation mark has no end in the SSH config line \"\(line)\".")
        }
        let config = try ssh.Config.parse(parsable.text)
        return SSHConfigResolver(
            config: config,
            containsMatchBlock: containsMatchBlock(expandedContents),
            matchRoutes: parsable.matchRoutes
        )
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

/// SshConfig rejects a Host block without a directive, which OpenSSH allows. It keeps an unknown
/// keyword without using it.
private let hostBlockFiller = "  TermexHostBlock yes"

/// Rewrites what SshConfig reads differently from OpenSSH:
/// - It splits Host patterns only on spaces, so a tab would make the list one pattern (#33). A tab
///   in another value (a quoted IdentityFile path) is kept as written.
/// - It reads a comment line as a directive.
/// - It adds the directives of a Match block to the Host block above. `Match all` means `Host *`;
///   the conditions of any other Match cannot be checked here, so its directives are left out. Only
///   its route stays, as a placeholder: dropping it would contact the host directly without a word.
/// - It loses the order of ProxyJump and ProxyCommand, of which only the first in a block counts.
private func parsableContents(_ contents: String) -> (text: String, matchRoutes: [String: MatchRoute]) {
    var lines: [String] = []
    var matchRoutes: [String: MatchRoute] = [:]
    var matchConditions: [String] = []
    var isSkipping = false
    var hasProxy = false
    for line in contents.components(separatedBy: "\n") {
        guard let keyword = configKeyword(in: line) else { continue }
        switch keyword {
        case "host":
            let patterns = line.drop(while: { $0 == " " || $0 == "\t" }).dropFirst(keyword.count)
            lines += ["Host" + patterns.replacingOccurrences(of: "\t", with: " "), hostBlockFiller]
            isSkipping = false
            hasProxy = false
        case "match":
            matchConditions = Array(configTokens(in: line).dropFirst())
            isSkipping = matchConditions.map { $0.lowercased() } != ["all"]
            hasProxy = false
            if !isSkipping {
                lines += ["Host *", hostBlockFiller]
            }
        case "proxyjump", "proxycommand":
            if !hasProxy {
                if !isSkipping {
                    lines.append(line)
                } else if let route = matchRoute(in: line, keyword: keyword, conditions: matchConditions) {
                    let placeholder = "termex.configkit.match-route.\(matchRoutes.count)"
                    lines += ["Host *", "  ProxyCommand \(placeholder)"]
                    matchRoutes[placeholder] = route
                }
            }
            hasProxy = true
        default:
            if !isSkipping {
                lines.append(line)
            }
        }
    }
    return (lines.joined(separator: "\n"), matchRoutes)
}

/// A ProxyJump or ProxyCommand in a Match block other than `Match all`.
private struct MatchRoute {
    var conditions: [String]
    /// The first jump host, nil for a command that is not a plain jump.
    var firstJump: String?
}

/// Nil for `none`: it names no route, so leaving it out loses none.
private func matchRoute(in line: String, keyword: String, conditions: [String]) -> MatchRoute? {
    let value = line.drop(while: { $0 == " " || $0 == "\t" }).dropFirst(keyword.count)
        .trimmingCharacters(in: CharacterSet(charactersIn: " \t="))
    let tokens = configTokens(in: value)
    guard tokens.map({ $0.lowercased() }) != ["none"] else { return nil }
    let firstJump = keyword == "proxyjump"
        ? tokens.first?.split(separator: ",").first.map { String($0) }
        : jumpHost(inProxyCommand: value)
    return MatchRoute(conditions: conditions, firstJump: firstJump)
}

/// The HostName that the first of the blocks sets, else the host itself.
private func resolvedHostName(for host: String, in blocks: [ssh.Properties]) -> String {
    let hostName = blocks.compactMap { $0.hostname }.first
    return hostName.map { expandTokens(in: $0, ["%": "%", "h": host]) } ?? host
}

private func configuredPort(in blocks: [ssh.Properties]) -> Int? {
    blocks.compactMap { $0.port }.first.map { Int($0) }
}

/// A comma-separated pattern list as in OpenSSH: a negated pattern that matches rules the value out.
private func matchesPatternList(_ list: String, value: String) -> Bool {
    var isMatch = false
    for pattern in list.lowercased().split(separator: ",") {
        let isNegated = pattern.hasPrefix("!")
        guard wildcardMatch(pattern: String(isNegated ? pattern.dropFirst() : pattern), value: value.lowercased()) else {
            continue
        }
        if isNegated { return false }
        isMatch = true
    }
    return isMatch
}

/// SshConfig traps on a value that is only one quotation mark.
private func lineWithLoneQuote(in contents: String) -> String? {
    contents.split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .first { line in
            var value = line.drop { $0 != " " && $0 != "\t" && $0 != "=" }.drop { $0 == " " || $0 == "\t" }
            if value.first == "=" {
                value = value.dropFirst()
            }
            return value.trimmingCharacters(in: .whitespaces) == "\""
        }
}

/// The lower-case keyword of a config line, nil for an empty line or a comment.
private func configKeyword(in line: String) -> String? {
    guard let keyword = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).first,
          !keyword.hasPrefix("#") else {
        return nil
    }
    return keyword.lowercased()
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
    var proxyJump: [String]?
    var proxyCommand: String?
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

    let hostName = properties.hostname.map { expandTokens(in: $0, ["%": "%", "h": host]) } ?? host
    // %r and %p stay when the config sets no User or Port; the saved server may.
    var identityFileTokens: [Character: String] = ["%": "%", "d": expandTilde("~"), "h": hostName, "n": host]
    identityFileTokens["r"] = properties.user
    identityFileTokens["p"] = explicit.port.map { String($0) }
    let proxy = proxyRoute(explicit)

    return ResolvedHostConfig(
        hostAlias: host,
        hostName: hostName,
        isExplicitHostAlias: isExplicitHostAlias,
        user: properties.user,
        port: explicit.port.map { Int($0) },
        identityFiles: (explicit.identityFile ?? []).map { expandTilde(expandTokens(in: $0, identityFileTokens)) },
        identitiesOnly: explicit.identitiesOnly.map { $0 == .yes },
        forwardAgent: forwardAgent,
        proxyJump: proxy.jump,
        proxyCommand: proxy.command,
        localForwards: localForwards,
        remoteForwards: remoteForwards,
        dynamicForwards: dynamicForwards,
        hostKeyAlgorithms: properties.hostKeyAlgorithms ?? [],
        pubkeyAcceptedAlgorithms: properties.pubkeyAcceptedAlgorithms ?? [],
        serverAliveInterval: properties.serverAliveInterval.map { Int($0) },
        serverAliveCountMax: properties.serverAliveCountMax.map { Int($0) }
    )
}

/// Expands the given `%` tokens. Any other stays as written, so that the error shows it.
private func expandTokens(in value: String, _ tokens: [Character: String]) -> String {
    var result = ""
    var isToken = false
    for character in value {
        if isToken {
            result += tokens[character] ?? "%\(character)"
            isToken = false
        } else if character == "%" {
            isToken = true
        } else {
            result.append(character)
        }
    }
    return isToken ? result + "%" : result
}

/// The jump hosts, or the command that Termex cannot run. `none` means a direct connection.
private func proxyRoute(_ explicit: ExplicitHostOverrides) -> (jump: [String], command: String?) {
    if let command = explicit.proxyCommand {
        if command.lowercased() == "none" { return ([], nil) }
        if let token = jumpHost(inProxyCommand: command) { return ([token], nil) }
        return ([], command)
    }
    let jump = explicit.proxyJump ?? []
    return (jump.map { $0.lowercased() } == ["none"] ? [] : jump, nil)
}

/// The ProxyJump token that does the same as `ssh -W %h:%p [user@]host`. Nil for any other command,
/// including an ssh option that ProxyJump has no place for.
private func jumpHost(inProxyCommand command: String) -> String? {
    let tokens = configTokens(in: command)
    guard let program = tokens.first, program == "ssh" || program.hasSuffix("/ssh") else { return nil }

    var arguments = tokens.dropFirst()
    var forwardsToTarget = false
    var destination: String?
    var user: String?
    var port: String?
    while let argument = arguments.popFirst() {
        switch argument {
        case "-q", "-T", "-x", "-a":
            break
        case "-W":
            guard let target = arguments.popFirst(), target == "%h:%p" || target == "[%h]:%p" else { return nil }
            forwardsToTarget = true
        case "-l":
            user = arguments.popFirst()
        case "-p":
            guard let value = arguments.popFirst(), UInt16(value) != nil else { return nil }
            port = value
        default:
            guard destination == nil, !argument.hasPrefix("-") else { return nil }
            destination = argument
        }
    }

    guard forwardsToTarget, let host = destination else { return nil }
    let login = (user.map { $0 + "@" } ?? "") + host
    // Shell syntax and `%` tokens mean something else here than in a ProxyJump.
    guard login.split(separator: "@", omittingEmptySubsequences: false).count <= 2,
          login.allSatisfy({ $0.isLetter || $0.isNumber || "@._-".contains($0) }) else { return nil }
    return login + (port.map { ":" + $0 } ?? "")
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

    // Not split(separator: "\n"): a CR LF pair is one Character, so a Windows file would be one line.
    for rawLine in contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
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
