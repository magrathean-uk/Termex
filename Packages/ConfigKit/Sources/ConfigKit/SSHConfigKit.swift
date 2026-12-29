import Foundation

// MARK: - Public API

public struct ResolvedHostConfig: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var hostAlias: String
    public var hostName: String
    /// True when a concrete Host alias explicitly resolves to a HostName.
    public var isExplicitHostAlias: Bool?
    public var user: String?
    public var port: Int?
    public var identityFiles: [String] {
        didSet { pendingIdentityFileTemplates = nil }
    }
    /// Original paths for deferred expansion when the server supplies a missing login value.
    fileprivate var pendingIdentityFileTemplates: [String]?
    public var identitiesOnly: Bool?
    public var forwardAgent: Bool?
    public var proxyJump: [String]
    /// A ProxyCommand that is more than a plain `ssh -W` jump, or a placeholder for the route of a
    /// Match block that may apply. Termex can follow neither, so whoever connects must refuse the
    /// host rather than contact it directly.
    public var proxyCommand: String?
    /// A HostName, User, Port or IdentityFile line of a Match block that may apply, which Termex
    /// cannot read for sure. `proxyCommand` then names it too.
    public var matchSetting: String?
    public var localForwards: [SSHForwardSpec]
    public var remoteForwards: [SSHForwardSpec]
    public var dynamicForwards: [SSHForwardSpec]
    /// Seconds between keepalives. 0 means none.
    public var serverAliveInterval: Int?
    /// False when PasswordAuthentication or PreferredAuthentications rules a password out.
    public var allowsPassword: Bool
    /// False when PubkeyAuthentication or PreferredAuthentications rules keys out.
    public var allowsKeys: Bool
    /// What the config sets for this host and Termex does not follow: the name of a directive, or
    /// the whole line of a forward that cannot be understood.
    public var ignoredDirectives: [String]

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
        matchSetting: String? = nil,
        localForwards: [SSHForwardSpec] = [],
        remoteForwards: [SSHForwardSpec] = [],
        dynamicForwards: [SSHForwardSpec] = [],
        serverAliveInterval: Int? = nil,
        allowsPassword: Bool = true,
        allowsKeys: Bool = true,
        ignoredDirectives: [String] = []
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
        self.matchSetting = matchSetting
        self.localForwards = localForwards
        self.remoteForwards = remoteForwards
        self.dynamicForwards = dynamicForwards
        self.serverAliveInterval = serverAliveInterval
        self.allowsPassword = allowsPassword
        self.allowsKeys = allowsKeys
        self.ignoredDirectives = ignoredDirectives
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

/// A host with an optional port as ssh_config writes it: `host`, `host:port`, `[::1]` or
/// `[::1]:port`. An IPv6 address without brackets is a host without a port.
public struct SSHConfigAddress: Equatable, Sendable {
    /// Without brackets. Empty for `:port`.
    public let host: String
    public let port: Int?

    /// Nil when something other than a port from 1 to 65535 follows the host.
    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        let portText: Substring?
        if text.hasPrefix("["), let closingBracket = text.firstIndex(of: "]") {
            host = String(text[text.index(after: text.startIndex)..<closingBracket])
            let remainder = text[text.index(after: closingBracket)...]
            guard remainder.isEmpty || remainder.first == ":" else { return nil }
            portText = remainder.isEmpty ? nil : remainder.dropFirst()
        } else if let colon = text.firstIndex(of: ":"), colon == text.lastIndex(of: ":") {
            host = String(text[..<colon])
            portText = text[text.index(after: colon)...]
        } else {
            host = text
            portText = nil
        }
        guard let portText else {
            port = nil
            return
        }
        guard let value = Int(portText), (1...65_535).contains(value) else { return nil }
        port = value
    }

    /// `host:port` with brackets around an IPv6 address.
    public static func text(host: String, port: Int) -> String {
        host.contains(":") && !host.hasPrefix("[") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
}

public enum SSHConfigError: Error, LocalizedError {
    case invalidConfig(String)

    public var errorDescription: String? {
        switch self {
        case .invalidConfig(let message):
            return message
        }
    }
}

public struct SSHConfigResolver: Sendable {
    private let blocks: [ConfigBlock]
    /// The text has a Match block. Only `Match all` is evaluated, so the settings of any other are
    /// left out, and ForwardAgent resolves to no for every host (#33).
    public let containsMatchBlock: Bool
    /// The Include patterns that opened no file, as written.
    public let missingIncludes: [String]

    fileprivate init(blocks: [ConfigBlock], containsMatchBlock: Bool, missingIncludes: [String]) {
        self.blocks = blocks
        self.containsMatchBlock = containsMatchBlock
        self.missingIncludes = missingIncludes
    }

    /// False when the text held no Host block, so that nothing in it can apply to any host.
    public var hasHostBlocks: Bool {
        blocks.contains { block in
            block.hasHeader && (block.isEvaluated || block.matchRoute != nil || block.unreadSetting(after: []) != nil)
        }
    }

    /// `savedPort` is the port of the saved server, which counts where the config sets none. It tells
    /// a host from a jump host with the same name on another port.
    public func resolve(host: String, savedPort: Int? = nil) -> ResolvedHostConfig? {
        guard !host.isEmpty else { return nil }
        let blocks = matchingBlocks(for: host)
        var explicit = explicitOverrides(for: host, savedPort: savedPort, blocks: blocks)
        if containsMatchBlock {
            explicit.forwardAgent = false
        }
        return resolvedHostConfig(
            host: host,
            blocks: blocks,
            explicit: explicit,
            isExplicitHostAlias: isConcreteAlias(host, in: blocks)
        )
    }

    /// Whether the HostName that counts comes from a block that names the host itself.
    private func isConcreteAlias(_ host: String, in blocks: [ConfigBlock]) -> Bool {
        guard let block = blocks.first(where: { $0.values.hostName != nil }) else { return false }
        return block.patterns.joined().contains {
            isConcreteHostAlias($0) && $0.caseInsensitiveCompare(host) == .orderedSame
        }
    }

    /// The first matching block that sets a value wins. IdentityFile adds up over all of them.
    private func explicitOverrides(
        for host: String,
        savedPort: Int?,
        blocks: [ConfigBlock]
    ) -> ExplicitHostOverrides {
        var overrides = ExplicitHostOverrides()
        for (index, block) in blocks.enumerated() {
            let hasProxy = overrides.proxyJump != nil || overrides.proxyCommand != nil
            guard block.isEvaluated else {
                let above = Array(blocks.prefix(index))
                func applies(exempting firstJump: String?) -> Bool {
                    mayApply(
                        block.matchConditions, firstJump: firstJump, to: host, savedPort: savedPort,
                        blocks: blocks, blocksAbove: above
                    )
                }
                if !hasProxy, let route = block.matchRoute, applies(exempting: route.firstJump) {
                    overrides.proxyCommand = "\(route.line) (in a Match block)"
                }
                if overrides.matchSetting == nil, let setting = block.unreadSetting(after: above),
                   applies(exempting: nil) {
                    overrides.matchSetting = "\(setting.name) \(setting.value) (in a Match block)"
                }
                continue
            }
            let values = block.values
            for path in values.identityFiles where !overrides.identityFiles.contains(path) {
                overrides.identityFiles.append(path)
            }
            overrides.identitiesOnly = overrides.identitiesOnly ?? values.identitiesOnly
            overrides.forwardAgent = overrides.forwardAgent ?? values.forwardAgent
            if !hasProxy {
                overrides.proxyJump = values.proxyJump
                overrides.proxyCommand = values.proxyCommand
            }
        }
        return overrides
    }

    /// The blocks that match the host, in file order.
    private func matchingBlocks(for host: String) -> [ConfigBlock] {
        blocks.filter { block in
            block.patterns.allSatisfy { matchesPatterns($0, value: host) }
        }
    }

    /// False only when a Match block certainly leaves the host alone. Its `host` and
    /// `originalhost` lists can be checked here; any other condition may hold.
    private func mayApply(
        _ matchConditions: [[String]],
        firstJump: String?,
        to host: String,
        savedPort: Int?,
        blocks: [ConfigBlock],
        blocksAbove: [ConfigBlock]
    ) -> Bool {
        let finalName = resolvedHostName(for: host, in: blocks)
        let nameSoFar = resolvedHostName(for: host, in: blocksAbove)
        for conditions in matchConditions {
            // `host` means the HostName set so far, except on the second pass of `canonical` and `final`.
            let isSecondPass = conditions.contains { ["canonical", "final"].contains($0.lowercased()) }
            guard mayHold(conditions, host: host, targetName: isSecondPass ? finalName : nameSoFar) else {
                return false
            }
        }

        // `Match host *.example` with `ProxyJump bastion.example` also names the bastion for itself.
        // It is reached without that route, or no server could use it as its saved jump host.
        guard let login = firstJump?.split(separator: "@").last,
              let jump = SSHConfigAddress(String(login)), !jump.host.isEmpty else { return true }
        let jumpBlocks = matchingBlocks(for: jump.host)
        let jumpName = resolvedHostName(for: jump.host, in: jumpBlocks)
        let jumpPort = jump.port ?? configuredPort(in: jumpBlocks) ?? 22
        let isItself = jumpName.caseInsensitiveCompare(finalName) == .orderedSame
            && (configuredPort(in: blocks) ?? savedPort ?? jumpPort) == jumpPort
        return !isItself
    }

    private func mayHold(_ matchConditions: [String], host: String, targetName: String) -> Bool {
        var conditions = matchConditions[...]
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
        return true
    }

    public func resolveAllHosts() -> [ResolvedHostConfig] {
        // Only a block's own patterns name hosts, and one that an Include leaves out names none.
        let aliases = blocks.flatMap { block in
            (block.patterns.first ?? []).filter { alias in
                isConcreteHostAlias(alias) && block.patterns.allSatisfy { matchesPatterns($0, value: alias) }
            }
        }
        return Set(aliases).sorted().compactMap { resolve(host: $0) }
    }
}

public struct SSHConfigLoader {
    public init() {}

    public func load(from url: URL) throws -> SSHConfigResolver {
        try load(expandedContents: expandedContents(from: url))
    }

    /// Parses text that `expandedContents(from:)` returned, without a file in between.
    public func load(expandedContents: String) throws -> SSHConfigResolver {
        try checkSize(expandedContents.utf8.count)
        var parsed = try parsedConfig(expandedContents)
        try readValues(of: &parsed.blocks)
        return SSHConfigResolver(
            blocks: parsed.blocks,
            containsMatchBlock: parsed.containsMatchBlock,
            missingIncludes: parsed.missingIncludes
        )
    }

    /// The config with its Include files in place. As in OpenSSH, `~/.ssh` and relative Include
    /// paths mean the folder of the config itself, also in an included file.
    public func expandedContents(from url: URL) throws -> String {
        let contents = try String(contentsOf: url, encoding: .utf8)
        try checkSize(contents.utf8.count)
        let canonicalURL = canonicalFileURL(url)
        var budget = IncludeBudget(bytesRead: contents.utf8.count)
        let expanded = try expandIncludes(
            in: contents,
            sshDirectory: canonicalURL.deletingLastPathComponent(),
            startingIn: ConfigScope(),
            activeIncludes: [canonicalURL],
            depth: 0,
            budget: &budget
        ).text
        try checkSize(expanded.utf8.count)
        return expanded
    }
}

// MARK: - Private Helpers

// Expanding the Include lines writes these into the text. The first two say that a block came from a
// file whose Include stands inside a Host or Match block: that block must match as well.
private let includedForHostKeyword = "TermexIncludedForHost"
private let includedForMatchKeyword = "TermexIncludedForMatch"
private let missingIncludeKeyword = "TermexMissingInclude"

/// Directives that ConfigKit reads. `ignoredDirectives` names the others.
private let supportedKeywords: Set<String> = [
    "hostname", "user", "port", "identityfile", "identitiesonly", "forwardagent", "proxyjump", "proxycommand",
    "localforward", "remoteforward", "dynamicforward", "passwordauthentication", "pubkeyauthentication",
    "preferredauthentications", "serveraliveinterval", "clearallforwardings"
]

/// Directives about the ssh program on a computer. They change nothing about a login from Termex, so
/// a list that named them would only hide the ones that matter.
private let commandLineKeywords: Set<String> = [
    "addkeystoagent", "usekeychain", "controlmaster", "controlpath", "controlpersist", "loglevel", "logverbose",
    "syslogfacility", "visualhostkey", "hashknownhosts", "ignoreunknown", "escapechar", "fingerprinthash",
    "updatehostkeys", "batchmode"
]

private struct ConfigDirective: Sendable {
    var name: String
    /// Everything after the keyword and an optional `=`. Empty when only a comment follows.
    var value: String

    /// Nil for an empty line or a comment.
    init?(_ line: String) {
        // Any kind of space counts around the keyword, also the non-breaking one that text copied
        // from a web page has. Within a value only a space and a tab separate words.
        let text = line.drop(while: isGap)
        let name = text.prefix(while: { !isGap($0) && $0 != "=" })
        guard !name.isEmpty, !name.hasPrefix("#") else { return nil }
        var rest = text.dropFirst(name.count).drop(while: isGap)
        if rest.first == "=" {
            rest = rest.dropFirst().drop(while: isGap)
        }
        while let last = rest.last, isGap(last) || last == "\u{0C}" {
            rest = rest.dropLast()
        }
        self.name = String(name)
        self.value = rest.hasPrefix("#") ? "" : String(rest)
    }

    var keyword: String { name.lowercased() }
    var arguments: [String] { openSSHWords(in: value).words }

    /// The value as one word. Nil for none, for several and for one with an open quotation mark.
    var word: String? {
        let (words, isClosed) = openSSHWords(in: value)
        return words.count == 1 && isClosed ? words[0] : nil
    }

    /// The value of a setting that takes one text, nil when there is none. Words that stand apart
    /// without quotation marks count as one text.
    func text() throws -> String? {
        let (words, isClosed) = openSSHWords(in: value)
        guard isClosed else { throw refusal("A quotation mark has no end in", self) }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    var hasPlainKeyword: Bool {
        name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// A name that OpenSSH does not know and that looks like Host or Match. Its settings would
    /// count for the block above.
    var isMisspeltBlock: Bool {
        let known = [
            "hostname", "hostkeyalgorithms", "hostkeyalias", "hostbasedauthentication", "hostbasedkeytypes",
            "hostbasedacceptedalgorithms"
        ]
        let isClose = keyword.hasPrefix("host") || keyword.hasPrefix("match")
            || ["hst", "hots", "hsot", "ohst", "mach", "macth", "mtach"].contains(keyword)
        return isClose && keyword != "host" && keyword != "match" && !known.contains(keyword)
    }
}

private func isSpace(_ character: Character) -> Bool {
    character.unicodeScalars.allSatisfy { CharacterSet.whitespaces.contains($0) }
}

/// A space of any kind, or the carriage return that a line can end with.
private func isGap(_ character: Character) -> Bool {
    character == "\r" || isSpace(character)
}

/// OpenSSH ends a line only here. Other separators, such as U+2028, stay inside a line or its comment.
private func configLines(_ contents: String) -> [Substring] {
    contents.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
}

/// The lines under one Host or Match line, or those before the first.
private struct ConfigBlock: Sendable {
    /// Pattern lists that must all match: its own first, then those of the blocks that include it.
    var patterns: [[String]]
    /// The conditions of its own Match line and of those that include it. They cannot be checked
    /// here, so of such a block only the route counts: dropping it would contact the host directly
    /// without a word.
    var matchConditions: [[String]] = []
    var hasHeader = true
    var directives: [ConfigDirective] = []
    var values = HostValues()

    var isEvaluated: Bool { matchConditions.isEmpty }

    var matchRoute: MatchRoute? {
        guard !isEvaluated, let directive = directives.first(where: {
            ["proxyjump", "proxycommand"].contains($0.keyword) && !$0.value.isEmpty
        }) else { return nil }
        let isJump = directive.keyword == "proxyjump"
        let jumps = isJump ? proxyJumps(in: directive.value) : []
        // `none` names no route, so leaving it out loses none.
        let route = isJump ? jumps : [directive.value]
        guard route.map({ $0.lowercased() }) != ["none"] else { return nil }
        let firstJump = isJump ? jumps.first : jumpHost(inProxyCommand: directive.value)
        return MatchRoute(line: "\(directive.name) \(directive.value)", firstJump: firstJump)
    }

    /// The first setting of a Match block, not evaluated here, that would count if the block
    /// applies: IdentityFile adds up, of the others the first value wins.
    func unreadSetting(after blocksAbove: [ConfigBlock]) -> ConfigDirective? {
        guard !isEvaluated else { return nil }
        return directives.first { directive in
            guard !directive.arguments.isEmpty else { return false }
            switch directive.keyword {
            case "identityfile": return true
            case "hostname": return !blocksAbove.contains { $0.values.hostName != nil }
            case "user": return !blocksAbove.contains { $0.values.user != nil }
            case "port": return !blocksAbove.contains { $0.values.port != nil }
            default: return false
            }
        }
    }
}

/// OpenSSH takes these words in any letter case. Nil for any other word.
private func yesOrNo(_ word: String) -> Bool? {
    switch word.lowercased() {
    case "yes", "true": return true
    case "no", "false": return false
    default: return nil
    }
}

private func parsedConfig(
    _ contents: String
) throws -> (blocks: [ConfigBlock], containsMatchBlock: Bool, missingIncludes: [String]) {
    // Settings before the first Host line apply to every host.
    var blocks = [ConfigBlock(patterns: [["*"]], hasHeader: false)]
    var containsMatchBlock = false
    var missingIncludes: [String] = []
    var blockCount = 0
    for line in configLines(contents) {
        guard let directive = ConfigDirective(String(line)) else { continue }
        guard directive.hasPlainKeyword else {
            // Such a line can be anything, also a pasted password or key.
            throw SSHConfigError.invalidConfig(
                "The SSH config has a line that Termex cannot read. It is not shown, as it may hold a password or a key."
            )
        }
        guard !directive.isMisspeltBlock else {
            throw SSHConfigError.invalidConfig(
                "Termex does not know \"\(directive.name)\" in the SSH config. Did you mean Host or Match?"
            )
        }
        let (arguments, isClosed) = openSSHWords(in: directive.value)
        let isHeader = ["host", "match"].contains(directive.keyword)
        let isSingleMark = ["\"", "'"].contains(directive.value)
        if (isHeader && !isClosed) || (isSingleMark && blocks[blocks.count - 1].isEvaluated) {
            throw refusal("A quotation mark has no end in", directive)
        }
        if isHeader {
            blockCount += 1
            guard blockCount <= maximumConfigBlocks else {
                throw SSHConfigError.invalidConfig(
                    "The SSH config has more than \(maximumConfigBlocks) Host and Match blocks."
                )
            }
        }
        switch directive.keyword {
        case "host":
            blocks.append(ConfigBlock(patterns: [arguments]))
        case "match":
            containsMatchBlock = true
            let isAll = arguments.map { $0.lowercased() } == ["all"]
            blocks.append(ConfigBlock(patterns: [["*"]], matchConditions: isAll ? [] : [arguments]))
        case includedForHostKeyword.lowercased():
            blocks[blocks.count - 1].patterns.append(arguments)
        case includedForMatchKeyword.lowercased():
            blocks[blocks.count - 1].matchConditions.append(arguments)
        case missingIncludeKeyword.lowercased():
            for pattern in arguments where !missingIncludes.contains(pattern) {
                missingIncludes.append(pattern)
            }
        default:
            blocks[blocks.count - 1].directives.append(directive)
        }
    }
    return (blocks, containsMatchBlock, missingIncludes)
}

/// What one block sets for the settings whose values are read here.
private struct HostValues: Sendable {
    var hostName: String?
    var user: String?
    var port: Int?
    var identityFiles: [String] = []
    var identitiesOnly: Bool?
    var forwardAgent: Bool?
    var proxyJump: [String]?
    var proxyCommand: String?
}

private func readValues(of blocks: inout [ConfigBlock]) throws {
    for index in blocks.indices where blocks[index].isEvaluated {
        blocks[index].values = try hostValues(in: blocks[index].directives)
    }
}

/// The first value of each setting counts, and of ProxyJump and ProxyCommand together. IdentityFile
/// adds up. A setting that Termex does not read is not checked.
private func hostValues(in directives: [ConfigDirective]) throws -> HostValues {
    var values = HostValues()
    var seen: Set<String> = []
    for directive in directives {
        // Without a value nothing is set. Only ForwardAgent is then off, so that a later block cannot
        // turn it on.
        guard !directive.value.isEmpty || directive.keyword == "forwardagent" else { continue }
        switch directive.keyword {
        case "identityfile":
            if let path = try directive.text() {
                values.identityFiles.append(path)
            }
        case "hostname" where !seen.contains("hostname"):
            values.hostName = try directive.text()
            seen.insert("hostname")
        case "user" where !seen.contains("user"):
            values.user = try directive.text()
            seen.insert("user")
        case "port" where seen.insert("port").inserted:
            guard let port = directive.word.flatMap(configPort) else {
                throw refusal("The port is not valid in", directive)
            }
            values.port = Int(port)
        case "identitiesonly" where seen.insert("identitiesonly").inserted:
            guard let isOn = directive.word.flatMap(yesOrNo) else {
                throw refusal("Only yes or no can stand in", directive)
            }
            values.identitiesOnly = isOn
        case "forwardagent" where seen.insert("forwardagent").inserted:
            // OpenSSH also takes the path of one agent socket on that computer. Termex cannot use that agent
            // and must not offer its own keys instead, so only yes turns forwarding on.
            values.forwardAgent = directive.word.flatMap(yesOrNo) ?? false
        case "proxyjump" where !seen.contains("proxy"):
            guard openSSHWords(in: directive.value).isClosed else {
                throw refusal("A quotation mark has no end in", directive)
            }
            let jumps = proxyJumps(in: directive.value)
            guard !jumps.isEmpty else { continue }
            values.proxyJump = jumps
            seen.insert("proxy")
        case "proxycommand" where seen.insert("proxy").inserted:
            // As in OpenSSH the command is the whole rest of the line.
            values.proxyCommand = directive.value
        default:
            break
        }
    }
    return values
}

/// The hosts of a ProxyJump value, without its comment. An `ssh://` address is written as
/// `[user@]host[:port]`.
private func proxyJumps(in value: String) -> [String] {
    let edges = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\r\"'"))
    return value.prefix { $0 != "#" }.split(separator: ",").map { part -> String in
        var jump = part.trimmingCharacters(in: edges)
        if jump.lowercased().hasPrefix("ssh://") {
            jump.removeFirst("ssh://".count)
            if jump.hasSuffix("/") {
                jump.removeLast()
            }
        }
        return jump
    }.filter { !$0.isEmpty }
}

/// A decimal number from 1 to 65535.
private func configPort(_ text: String) -> UInt16? {
    UInt16(text, radix: 10).flatMap { $0 > 0 ? $0 : nil }
}

/// Shows the line without a comment, which may hold anything.
private func refusal(_ reason: String, _ directive: ConfigDirective) -> SSHConfigError {
    let value = directive.value
    let comment = value.indices.first { value[$0] == "#" && ($0 == value.startIndex || isSpace(value[value.index(before: $0)])) }
    let shown = value[..<(comment ?? value.endIndex)].trimmingCharacters(in: .whitespaces)
    return .invalidConfig("\(reason) the SSH config line \"\(directive.name) \(shown)\".")
}

/// A ProxyJump or ProxyCommand in a Match block other than `Match all`.
private struct MatchRoute {
    var line: String
    /// The first jump host, nil for a command that is not a plain jump.
    var firstJump: String?
}

/// The HostName that the first of the blocks sets, else the host itself.
private func resolvedHostName(for host: String, in blocks: [ConfigBlock]) -> String {
    let hostName = blocks.compactMap { $0.values.hostName }.first
    return hostName.map { expandTokens(in: $0, ["%": "%", "h": host]) } ?? host
}

private func configuredPort(in blocks: [ConfigBlock]) -> Int? {
    blocks.compactMap { $0.values.port }.first
}

/// A comma-separated pattern list as in OpenSSH.
private func matchesPatternList(_ list: String, value: String) -> Bool {
    matchesPatterns(list.lowercased().split(separator: ",").map(String.init), value: value.lowercased())
}

/// At least one pattern matches, and no negated one does.
private func matchesPatterns(_ patterns: [String], value: String) -> Bool {
    var isMatch = false
    for pattern in patterns {
        let isNegated = pattern.hasPrefix("!")
        guard wildcardMatch(pattern: String(isNegated ? pattern.dropFirst() : pattern[...]), value: value) else {
            continue
        }
        if isNegated { return false }
        isMatch = true
    }
    return isMatch
}

private struct ExplicitHostOverrides {
    var identityFiles: [String] = []
    var identitiesOnly: Bool?
    var forwardAgent: Bool?
    var proxyJump: [String]?
    var proxyCommand: String?
    var matchSetting: String?
}

private func resolvedHostConfig(
    host: String,
    blocks: [ConfigBlock],
    explicit: ExplicitHostOverrides,
    isExplicitHostAlias: Bool
) -> ResolvedHostConfig {
    let settings = directiveSettings(blocks.filter { $0.isEvaluated }.flatMap { $0.directives })
    let user = blocks.compactMap { $0.values.user }.first
    let port = configuredPort(in: blocks)
    let hostName = resolvedHostName(for: host, in: blocks)
    let proxy = proxyRoute(explicit)

    var resolved = ResolvedHostConfig(
        hostAlias: host,
        hostName: hostName,
        isExplicitHostAlias: isExplicitHostAlias,
        user: user,
        port: port,
        identityFiles: expandedIdentityFiles(explicit.identityFiles, alias: host, hostName: hostName, user: user, port: port),
        identitiesOnly: explicit.identitiesOnly,
        forwardAgent: explicit.forwardAgent,
        proxyJump: proxy.jump,
        proxyCommand: proxy.command,
        matchSetting: explicit.matchSetting,
        localForwards: settings.forwards.filter { $0.kind == .local },
        remoteForwards: settings.forwards.filter { $0.kind == .remote },
        dynamicForwards: settings.forwards.filter { $0.kind == .dynamic },
        serverAliveInterval: settings.serverAliveInterval,
        allowsPassword: settings.allowsPassword,
        allowsKeys: settings.allowsKeys,
        ignoredDirectives: settings.ignored
    )
    if (user == nil || port == nil), !explicit.identityFiles.isEmpty {
        resolved.pendingIdentityFileTemplates = explicit.identityFiles
    }
    return resolved
}

private struct DirectiveSettings {
    var forwards: [SSHForwardSpec] = []
    var serverAliveInterval: Int?
    var allowsPassword = true
    var allowsKeys = true
    var ignored: [String] = []
}

/// Reads the settings that `HostValues` does not hold. `directives` are those of all matching
/// blocks in file order: forwards add up, and of anything else the first value counts.
private func directiveSettings(_ directives: [ConfigDirective]) -> DirectiveSettings {
    var settings = DirectiveSettings()
    func ignore(_ text: String) {
        if !settings.ignored.contains(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) {
            settings.ignored.append(text)
        }
    }

    var firstValues: [String: String] = [:]
    for directive in directives where !directive.value.isEmpty {
        let keyword = directive.keyword
        let isFirst = firstValues[keyword] == nil
        if isFirst {
            firstValues[keyword] = (directive.arguments.first ?? "").lowercased()
        }
        switch keyword {
        case "localforward", "remoteforward", "dynamicforward":
            let kind: SSHForwardSpec.Kind = keyword == "localforward"
                ? .local
                : keyword == "remoteforward" ? .remote : .dynamic
            guard let forward = parseForward(kind: kind, arguments: directive.arguments) else {
                ignore("\(directive.name) \(directive.value)")
                continue
            }
            let isRepeated = settings.forwards.contains {
                $0.kind == kind && $0.bindAddress == forward.bindAddress && $0.bindPort == forward.bindPort
                    && $0.targetHost == forward.targetHost && $0.targetPort == forward.targetPort
            }
            if !isRepeated {
                settings.forwards.append(forward)
            }
        case "serveraliveinterval" where isFirst:
            if let seconds = Int(directive.arguments.first ?? ""), seconds >= 0 {
                settings.serverAliveInterval = seconds
            } else {
                ignore("\(directive.name) \(directive.value)")
            }
        default:
            if !supportedKeywords.contains(keyword), !commandLineKeywords.contains(keyword) {
                ignore(directive.name)
            }
        }
    }

    if firstValues["clearallforwardings"].flatMap(yesOrNo) == true {
        settings.forwards = []
    }

    let preferred = firstValues["preferredauthentications"]?.split(separator: ",").map(String.init)
    settings.allowsPassword = firstValues["passwordauthentication"].flatMap(yesOrNo) != false
        && (preferred.map { $0.contains("password") || $0.contains("keyboard-interactive") } ?? true)
    settings.allowsKeys = firstValues["pubkeyauthentication"].flatMap(yesOrNo) != false
        && (preferred.map { $0.contains("publickey") } ?? true)
    return settings
}

extension ResolvedHostConfig {
    /// Fills in the `%r` and `%p` of the identity files that wait for a login, because the config
    /// sets no User or Port. Call it once.
    public mutating func expandLoginTokens(user savedUser: String, port savedPort: Int) {
        guard user == nil || port == nil else { return }
        if let templates = pendingIdentityFileTemplates {
            identityFiles = expandedIdentityFiles(
                templates, alias: hostAlias, hostName: hostName, user: user ?? savedUser, port: port ?? savedPort
            )
        } else {
            let tokens: [Character: String] = ["%": "%", "r": user ?? savedUser, "p": String(port ?? savedPort)]
            identityFiles = identityFiles.map { expandTokens(in: $0, tokens) }
        }
    }
}

private func expandedIdentityFiles(
    _ templates: [String], alias: String, hostName: String, user: String?, port: Int?
) -> [String] {
    // Keep unresolved login tokens and escaped percents in the preview until the complete login is known.
    var tokens: [Character: String] = [
        "%": user != nil && port != nil ? "%" : "%%", "d": expandTilde("~"), "h": hostName, "n": alias
    ]
    tokens["r"] = user
    tokens["p"] = port.map(String.init)
    return templates.map { expandTilde(expandTokens(in: $0, tokens)) }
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
    // A setting of a Match block refuses the host whatever route it has.
    if let setting = explicit.matchSetting { return ([], explicit.proxyCommand ?? setting) }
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
    let tokens = openSSHWords(in: command).words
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

private func isConcreteHostAlias(_ value: String) -> Bool {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    if trimmed.hasPrefix("!") { return false }
    return !trimmed.contains("*") && !trimmed.contains("?")
}

/// Nil for a form that Termex cannot open, such as a Unix socket or a remote SOCKS proxy.
private func parseForward(kind: SSHForwardSpec.Kind, arguments: [String]) -> SSHForwardSpec? {
    guard arguments.count == (kind == .dynamic ? 1 : 2), let bind = parseBind(arguments[0]) else { return nil }
    guard kind != .dynamic else {
        return SSHForwardSpec(kind: kind, bindAddress: bind.address, bindPort: bind.port)
    }
    guard let target = SSHConfigAddress(arguments[1]), !target.host.isEmpty, let targetPort = target.port else {
        return nil
    }
    return SSHForwardSpec(
        kind: kind,
        bindAddress: bind.address,
        bindPort: bind.port,
        targetHost: target.host,
        targetPort: targetPort
    )
}

/// `port` alone listens on this device only. An empty address and `*` mean all interfaces.
private func parseBind(_ text: String) -> (address: String, port: Int)? {
    let hasOnlyPort = !text.contains(":")
    guard let bind = SSHConfigAddress(hasOnlyPort ? "127.0.0.1:\(text)" : text), let port = bind.port else {
        return nil
    }
    return (bind.host.isEmpty || bind.host == "*" ? "0.0.0.0" : bind.host, port)
}

private func expandTilde(_ value: String) -> String {
    (value as NSString).expandingTildeInPath
}

/// Include fan-out limits (#47): nesting depth and the total number of files read per load.
let maximumIncludeDepth = 8
let maximumIncludeFiles = 256

/// Limits on the size of a config with its Include files, and on its Host and Match blocks, so that
/// reading it takes little time.
let maximumConfigBytes = 512 * 1024
let maximumConfigBlocks = 2_000

private func checkSize(_ bytes: Int) throws {
    guard bytes <= maximumConfigBytes else {
        throw SSHConfigError.invalidConfig("The SSH config is larger than \(maximumConfigBytes / 1024) KB.")
    }
}

private struct IncludeBudget {
    var filesRead = 0
    var bytesRead = 0
}

private func canonicalFileURL(_ url: URL) -> URL {
    url.standardizedFileURL.resolvingSymlinksInPath()
}

/// The Host or Match line in force, with the conditions of the Include lines around its file.
private struct ConfigScope {
    var header = "Host *"
    var conditions: [String] = []

    var lines: [String] { [header] + conditions }

    /// What a Host or Match line of a file included here needs besides its own patterns.
    var conditionsForIncludedBlocks: [String] {
        guard let directive = ConfigDirective(header) else { return conditions }
        let arguments = directive.arguments
        if directive.keyword == "host" {
            if arguments.contains("*"), !arguments.contains(where: { $0.hasPrefix("!") }) { return conditions }
            let patterns = arguments.map(quoted).joined(separator: " ")
            return conditions + ["  \(includedForHostKeyword) \(patterns)"]
        }
        if arguments.map({ $0.lowercased() }) == ["all"] { return conditions }
        return conditions + ["  \(includedForMatchKeyword) \(directive.value)"]
    }
}

/// `startingIn` is the block that the Include line stands in. The text starts there, and `leavesScope`
/// says that it ends in another block.
private func expandIncludes(
    in contents: String,
    sshDirectory: URL,
    startingIn outerScope: ConfigScope,
    activeIncludes: Set<URL>,
    depth: Int,
    budget: inout IncludeBudget
) throws -> (text: String, leavesScope: Bool) {
    var expandedLines: [String] = []
    let ownConditions = depth == 0 ? [] : outerScope.conditionsForIncludedBlocks
    var scope = outerScope
    var leavesScope = false

    for rawLine in configLines(contents) {
        let line = String(rawLine)
        let directive = ConfigDirective(line)
        switch directive?.keyword {
        case "host", "match":
            scope = ConfigScope(header: line, conditions: ownConditions)
            leavesScope = true
            expandedLines += scope.lines
        case "include":
            for pattern in directive?.arguments ?? [] {
                let includeURLs = resolveInclude(pattern, sshDirectory: sshDirectory)
                if includeURLs.isEmpty {
                    expandedLines.append("  \(missingIncludeKeyword) \(quoted(pattern))")
                }
                for includeURL in includeURLs {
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
                    budget.bytesRead += content.utf8.count
                    try checkSize(budget.bytesRead)
                    var nestedActiveIncludes = activeIncludes
                    nestedActiveIncludes.insert(includeURL)
                    let nested = try expandIncludes(
                        in: content,
                        sshDirectory: sshDirectory,
                        startingIn: scope,
                        activeIncludes: nestedActiveIncludes,
                        depth: depth + 1,
                        budget: &budget
                    )
                    expandedLines.append(nested.text)
                    // The lines after the Include belong to the block that it stands in.
                    if nested.leavesScope {
                        expandedLines += scope.lines
                    }
                }
            }
        default:
            expandedLines.append(line)
        }
    }

    return (expandedLines.joined(separator: "\n"), leavesScope)
}

/// The words of a value as in OpenSSH: both kinds of quotation marks, a backslash before a mark, a
/// backslash or a space, and a comment only at the start of a word. `isClosed` is false for an open
/// quotation mark.
private func openSSHWords(in value: String) -> (words: [String], isClosed: Bool) {
    var words: [String] = []
    var word: String?
    var mark: Character?
    var characters = Array(value)[...]
    while let character = characters.popFirst() {
        if character == "\\", let next = characters.first,
           next == "\\" || next == "\"" || next == "'" || (mark == nil && next == " ") {
            word = (word ?? "") + String(next)
            characters.removeFirst()
        } else if let open = mark {
            if character == open { mark = nil } else { word = (word ?? "") + String(character) }
        } else if character == "\"" || character == "'" {
            mark = character
            word = word ?? ""
        } else if character == " " || character == "\t" || (isGap(character) && endsWords(characters)) {
            if let done = word { words.append(done) }
            word = nil
        } else if character == "#", word == nil {
            break
        } else {
            word = (word ?? "") + String(character)
        }
    }
    if let last = word { words.append(last) }
    return (words, mark == nil)
}

/// Only a comment or nothing follows, so that another kind of space before it is no part of a word.
private func endsWords(_ rest: ArraySlice<Character>) -> Bool {
    let next = rest.first { !isGap($0) }
    return next == nil || next == "#"
}

/// One word that `openSSHWords` reads back as it is.
private func quoted(_ word: String) -> String {
    let escaped = word.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    return "\"\(escaped)\""
}

/// The files that one Include argument names, none when it cannot be opened: like OpenSSH, a missing
/// file or folder is no error. Another path under `~` or an absolute one is tried as it is, although
/// an app can rarely read it.
private func resolveInclude(_ pattern: String, sshDirectory: URL) -> [URL] {
    let folder: URL
    let path: String
    let expanded = pattern.hasPrefix("~/.ssh/") ? String(pattern.dropFirst("~/.ssh/".count)) : expandTilde(pattern)
    if expanded.hasPrefix("/"), !pattern.hasPrefix("~/.ssh/") {
        folder = URL(fileURLWithPath: "/", isDirectory: true)
        path = expanded
    } else {
        folder = sshDirectory
        path = expanded
    }

    var candidates = [folder]
    for component in path.split(separator: "/").map(String.init) {
        if component.contains(where: { "*?[".contains($0) }) {
            candidates = candidates.flatMap { candidate in
                // A missing or unreadable folder has no matches, as in glob(3).
                ((try? FileManager.default.contentsOfDirectory(atPath: candidate.path)) ?? [])
                    // Wildcards never match a leading "." unless the pattern itself starts with one.
                    .filter { fnmatch(component, $0, FNM_PERIOD) == 0 }
                    .sorted()
                    .map { candidate.appendingPathComponent($0) }
            }
        } else {
            candidates = candidates.map { $0.appendingPathComponent(component) }
        }
    }
    return candidates.filter { candidate in
        // fileExists follows symlinks, so links to regular files still count.
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && FileManager.default.isReadableFile(atPath: candidate.path)
    }
    .map(canonicalFileURL)
}

private func wildcardMatch(pattern: String, value: String) -> Bool {
    // Most host patterns are literal aliases. Avoid two Character arrays for each comparison.
    if !pattern.utf8.contains(0x2A), !pattern.utf8.contains(0x3F) {
        return pattern == value
    }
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
