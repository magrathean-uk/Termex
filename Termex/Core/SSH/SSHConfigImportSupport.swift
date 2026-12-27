import ConfigKit
import Foundation

enum SSHConfigImportSupport {
    static func portForwards(from host: ResolvedHostConfig) -> [PortForwardConfig] {
        (host.localForwards + host.remoteForwards + host.dynamicForwards)
            .compactMap(mapPortForward)
    }

    /// What an imported ProxyJump means for the form's jump host selection.
    enum JumpHostResolution: Equatable, Sendable {
        /// The config names no jump host.
        case noProxyJump
        /// The first hop matches this saved profile.
        case resolved(UUID)
        /// The config names a first hop that matches no saved profile; the token is kept for the message.
        case unresolved(String)

        /// Shown when an imported ProxyJump cannot be linked, so the old selection is never kept silently.
        var unresolvedMessage: String? {
            guard case .unresolved(let token) = self else { return nil }
            return "ProxyJump \(token) does not match a saved server, so the jump host was cleared. Choose one before saving."
        }
    }

    static func jumpHostResolution(
        from proxyJump: [String],
        availableServers: [ServerProfile],
        configLookup: (String) -> ResolvedHostConfig? = { try? ConfigStore.resolveHost($0) }
    ) -> JumpHostResolution {
        guard let firstHop = proxyJump.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !firstHop.isEmpty else {
            return .noProxyJump
        }
        if let id = resolveJumpHostID(
            from: proxyJump, availableServers: availableServers, configLookup: configLookup
        ) {
            return .resolved(id)
        }
        return .unresolved(firstHop)
    }

    static func resolveJumpHostID(
        from proxyJump: [String],
        availableServers: [ServerProfile],
        configLookup: (String) -> ResolvedHostConfig? = { try? ConfigStore.resolveHost($0) }
    ) -> UUID? {
        guard let firstHop = proxyJump.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !firstHop.isEmpty else {
            return nil
        }

        let parsed = parseProxyJumpToken(firstHop)
        let normalizedHost = parsed.host.lowercased()
        // Usernames are case-sensitive (the runtime ProxyJump path uses them verbatim); hostnames
        // and profile names are not.
        func agrees(_ server: ServerProfile, user: String?, port: Int?) -> Bool {
            (user == nil || server.username == user) && (port == nil || server.port == port)
        }
        func userAndPortAgree(_ server: ServerProfile) -> Bool {
            agrees(server, user: parsed.user, port: parsed.port)
        }

        // The token is usually an alias, and a connection looks it up in the config. So the server
        // that it leads to there comes first; the token as written is compared after that.
        if let hop = configLookup(parsed.host) {
            let user = parsed.user ?? hop.user
            let port = parsed.port ?? hop.port
            if let configured = availableServers.first(where: { server in
                server.hostname.caseInsensitiveCompare(hop.hostName) == .orderedSame
                    && agrees(server, user: user, port: port)
            }) {
                return configured.id
            }
        }

        // An endpoint match (hostname plus the ProxyJump user and port when given) wins; a
        // name-only match is the fallback. Equal candidates keep the first-match order.
        if let endpointMatch = availableServers.first(where: { server in
            server.hostname.lowercased() == normalizedHost && userAndPortAgree(server)
        }) {
            return endpointMatch.id
        }
        // Fallback by explicit profile name only (never displayName, which is the hostname for a
        // nameless profile), and only when every user and port the token states agrees with the
        // profile: a contradicting profile is never linked by guess.
        return availableServers.first(where: { server in
            !server.name.isEmpty
                && server.name.lowercased() == normalizedHost
                && userAndPortAgree(server)
        })?.id
    }

    /// One host that a login passes, and the user it logs in as there.
    struct LoginStop: Equatable {
        var hostname: String
        var port: Int
        var username: String
        var proxyJump: [String] = []
    }

    /// Every host that a login to `server` can pass with the given config: the server itself, its
    /// jump hosts and theirs. A saved password stays with the server only while this is unchanged,
    /// as in an archive import.
    static func loginRoute(
        of server: ServerProfile,
        in servers: [ServerProfile],
        configLookup: (_ host: String, _ savedPort: Int?) -> ResolvedHostConfig?
    ) -> [LoginStop] {
        var stops: [LoginStop] = []
        var pending = [server]
        // By object: synced copies of one server share its id.
        var seenServers: Set<ObjectIdentifier> = [ObjectIdentifier(server)]
        var seenTokens: Set<String> = []
        func enqueue(where isNext: (ServerProfile) -> Bool) {
            for candidate in servers where isNext(candidate) {
                if seenServers.insert(ObjectIdentifier(candidate)).inserted {
                    pending.append(candidate)
                }
            }
        }

        while !pending.isEmpty {
            let profile = pending.removeFirst()
            let config = resolveConfig(
                name: profile.name, hostname: profile.hostname, port: profile.port, username: profile.username
            ) { configLookup($0, profile.port) }
            var tokens = config?.proxyJump ?? []
            stops.append(LoginStop(
                hostname: (config?.hostName ?? profile.hostname).lowercased(),
                port: config?.port ?? profile.port,
                username: config?.user ?? profile.username,
                proxyJump: tokens
            ))
            while !tokens.isEmpty {
                let token = tokens.removeFirst()
                guard seenTokens.insert(token).inserted else { continue }
                let parsed = parseProxyJumpToken(token)
                let hop = configLookup(parsed.host, nil)
                let hostname = (hop?.hostName ?? parsed.host).lowercased()
                stops.append(LoginStop(
                    hostname: hostname,
                    port: parsed.port ?? hop?.port ?? 22,
                    username: parsed.user ?? hop?.user ?? profile.username,
                    proxyJump: hop?.proxyJump ?? []
                ))
                tokens += hop?.proxyJump ?? []
                // The connection may use the login and the route of a saved server that this names.
                let names = [parsed.host.lowercased(), hostname]
                enqueue { names.contains($0.name.lowercased()) || names.contains($0.hostname.lowercased()) }
            }
            if let jumpHostID = profile.jumpHostID {
                enqueue { $0.id == jumpHostID }
            }
        }
        return stops
    }

    /// What the config asks for and Termex does not do. A login that goes another way than the file
    /// says must not come as a surprise.
    static func notices(for resolver: SSHConfigResolver, hosts: [ResolvedHostConfig]) -> [String] {
        var notices: [String] = []
        if !resolver.missingIncludes.isEmpty {
            notices.append("No file was found for Include \(shortList(resolver.missingIncludes)), so hosts and settings can be missing. If the files are in your .ssh folder, import the whole folder instead of the config file. Termex cannot open files in other folders.")
        }
        if resolver.containsMatchBlock {
            notices.append("The config has Match blocks. Termex uses only Match all, ignores the settings of the others, and takes ForwardAgent as no for every host.")
        }
        let unreachable = hosts.filter { $0.proxyCommand != nil }.map(\.hostAlias)
        if !unreachable.isEmpty {
            notices.append("Termex cannot run a ProxyCommand, or use a jump host, HostName, User, Port or IdentityFile from a Match block. Choose a jump host yourself for \(shortList(unreachable)).")
        }
        var ignored: [String] = []
        for directive in hosts.flatMap(\.ignoredDirectives) where !ignored.contains(directive) {
            ignored.append(directive)
        }
        if !ignored.isEmpty {
            notices.append("Termex does not use these settings: \(shortList(ignored)). Open a host in SSH Config to see which of them it has.")
        }
        return notices
    }

    /// The first names, and how many more there are.
    static func shortList(_ names: [String]) -> String {
        let limit = 8
        let shown = names.prefix(limit).joined(separator: ", ")
        return names.count > limit ? "\(shown) and \(names.count - limit) more" : shown
    }

    static func exportConfig(servers: [ServerProfile]) -> String {
        let serverByID = Dictionary(servers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var usedAliases: Set<String> = []
        return servers
            // A Local profile has no host, and OpenSSH rejects a file with an empty HostName.
            .filter { $0.connectionTransport != .local && !configValue($0.hostname).isEmpty }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            .map { server in
                var lines = [
                    "Host \(uniqueAlias(for: server, used: &usedAliases))",
                    "  HostName \(configValue(server.hostname))",
                ]
                let username = configValue(server.username)
                if !username.isEmpty {
                    lines.append("  User \(username)")
                }
                lines.append("  Port \(server.port)")
                if server.agentForwardingOverride == true {
                    lines.append("  ForwardAgent yes")
                }
                if server.identitiesOnly {
                    lines.append("  IdentitiesOnly yes")
                }
                if let jumpHostID = server.jumpHostID,
                   let jump = serverByID[jumpHostID], !configValue(jump.hostname).isEmpty {
                    let username = configValue(jump.username)
                    let login = username.isEmpty ? "" : "\(username)@"
                    lines.append("  ProxyJump \(login)\(exportAddress(jump.hostname, jump.port))")
                }
                for forward in server.portForwards {
                    lines.append("  \(exportForward(forward))")
                }
                return lines.joined(separator: "\n")
            }
            .joined(separator: "\n\n")
    }

    private static func mapPortForward(_ forward: SSHForwardSpec) -> PortForwardConfig? {
        switch forward.kind {
        case .local:
            guard let targetHost = forward.targetHost, let targetPort = forward.targetPort else {
                return nil
            }
            return PortForwardConfig(
                type: .local,
                bindAddress: forward.bindAddress,
                bindPort: forward.bindPort,
                targetAddress: targetHost,
                targetPort: targetPort
            )
        case .remote:
            guard let targetHost = forward.targetHost, let targetPort = forward.targetPort else {
                return nil
            }
            return PortForwardConfig(
                type: .remote,
                bindAddress: forward.bindAddress,
                bindPort: forward.bindPort,
                targetAddress: targetHost,
                targetPort: targetPort
            )
        case .dynamic:
            return PortForwardConfig(
                type: .dynamic,
                bindAddress: forward.bindAddress,
                bindPort: forward.bindPort
            )
        }
    }

    /// OpenSSH takes each setting from the first block that matches, so two servers must not share an
    /// alias. The characters that make a pattern, a comment or a quotation are left out as well.
    private static func uniqueAlias(for server: ServerProfile, used: inout Set<String>) -> String {
        let alias = server.displayName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ##"[\s*?!"#,]+"##, with: "-", options: .regularExpression)
        let base = alias.isEmpty || alias == "-" ? "server" : alias
        var candidate = base
        var number = 2
        while !used.insert(candidate.lowercased()).inserted {
            candidate = "\(base)-\(number)"
            number += 1
        }
        return candidate
    }

    /// One value on one line, in quotation marks when it has a space.
    private static func configValue(_ text: String) -> String {
        let value = text
            .components(separatedBy: .controlCharacters.union(.newlines)).joined()
            .replacingOccurrences(of: "\"", with: "")
            .trimmingCharacters(in: .whitespaces)
        return value.contains(where: { $0.isWhitespace || $0 == "#" }) ? "\"\(value)\"" : value
    }

    private static func exportAddress(_ host: String, _ port: Int) -> String {
        configValue(SSHConfigAddress.text(host: host.trimmingCharacters(in: .whitespacesAndNewlines), port: port))
    }

    private static func exportForward(_ forward: PortForwardConfig) -> String {
        switch forward.type {
        case .local:
            return "LocalForward \(exportAddress(forward.bindAddress, forward.bindPort)) \(exportAddress(forward.targetAddress, forward.targetPort))"
        case .remote:
            return "RemoteForward \(exportAddress(forward.bindAddress, forward.bindPort)) \(exportAddress(forward.targetAddress, forward.targetPort))"
        case .dynamic:
            return "DynamicForward \(exportAddress(forward.bindAddress, forward.bindPort))"
        }
    }
}
