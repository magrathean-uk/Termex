import XCTest
@testable import ConfigKit

final class SSHConfigKitTests: XCTestCase {
    func testFirstMatchingHostnameMustComeFromConcreteAlias() throws {
        let resolver = try loadConfig("""
        Host display-prod
          User alias-account
        Host display-*
          HostName wildcard.example
        Host display-prod
          HostName later.example
        Host explicit
          HostName intended.example
        Host *
          HostName fallback.example
        """)
        XCTAssertEqual(resolver.resolve(host: "display-prod")?.hostName, "wildcard.example")
        XCTAssertEqual(resolver.resolve(host: "display-prod")?.isExplicitHostAlias, false)
        XCTAssertEqual(resolver.resolve(host: "explicit")?.isExplicitHostAlias, true)
    }

    func testOnlyConcreteAliasesWithHostNameSelectTheSavedName() throws {
        let resolver = try loadConfig("""
        Host real-alias
          HostName real-alias
        Host plain-alias
          User deploy
        Host *.example
          Port 2222
        """)
        XCTAssertEqual(resolver.resolve(host: "real-alias")?.isExplicitHostAlias, true)
        XCTAssertEqual(resolver.resolve(host: "plain-alias")?.isExplicitHostAlias, false)
        XCTAssertEqual(resolver.resolve(host: "other.example")?.isExplicitHostAlias, false)
        XCTAssertEqual(resolver.resolve(host: "other.example")?.port, 2222)
        XCTAssertNil(resolver.resolve(host: "plain-alias")?.port)
        XCTAssertNil(resolver.resolve(host: "unmatched")?.port)
    }

    func testResolveIncludedHostWithProxyJumpForwardAgentAndIdentities() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let includeURL = directory.appendingPathComponent("hosts.conf")
        try """
        Host prod
          HostName prod.internal
          User deploy
          Port 2222
          ForwardAgent yes
          ProxyJump bastion,backup
          IdentityFile ~/.ssh/id_ed25519
          IdentityFile ./keys/prod_key
          IdentitiesOnly yes
          ServerAliveInterval 30
          ServerAliveCountMax 3
        """.write(to: includeURL, atomically: true, encoding: .utf8)

        let configURL = directory.appendingPathComponent("config")
        try """
        Include hosts.conf

        Host bastion
          HostName bastion.example.com
        """.write(to: configURL, atomically: true, encoding: .utf8)

        let resolver = try SSHConfigLoader().load(from: configURL)
        let host = try XCTUnwrap(resolver.resolve(host: "prod"))

        XCTAssertEqual(host.hostName, "prod.internal")
        XCTAssertEqual(host.user, "deploy")
        XCTAssertEqual(host.port, 2222)
        XCTAssertEqual(host.forwardAgent, true)
        XCTAssertEqual(host.proxyJump, ["bastion", "backup"])
        XCTAssertEqual(host.identityFiles.first, ("~/.ssh/id_ed25519" as NSString).expandingTildeInPath)
        XCTAssertEqual(host.identityFiles.dropFirst().first, "./keys/prod_key")
        XCTAssertEqual(host.identitiesOnly, true)
        XCTAssertEqual(host.serverAliveInterval, 30)
        XCTAssertEqual(host.serverAliveCountMax, 3)
    }

    func testUnsetOverridesStayNilInsteadOfLibraryDefaults() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let configURL = directory.appendingPathComponent("config")
        try """
        Host plain
          HostName plain.example.com

        Host set
          ForwardAgent no
          IdentitiesOnly no
          IdentityFile ~/.ssh/set_key

        Host *
          ForwardAgent yes
        """.write(to: configURL, atomically: true, encoding: .utf8)

        let resolver = try SSHConfigLoader().load(from: configURL)
        let plain = try XCTUnwrap(resolver.resolve(host: "plain"))
        XCTAssertNil(plain.identitiesOnly)
        XCTAssertEqual(plain.identityFiles, [])
        XCTAssertEqual(plain.forwardAgent, true, "Host * applies")

        let set = try XCTUnwrap(resolver.resolve(host: "set"))
        XCTAssertEqual(set.forwardAgent, false, "first matching block wins")
        XCTAssertEqual(set.identitiesOnly, false)
        XCTAssertEqual(set.identityFiles, [("~/.ssh/set_key" as NSString).expandingTildeInPath])

        let unmatched = try XCTUnwrap(resolver.resolve(host: "other.example.com"))
        XCTAssertEqual(unmatched.forwardAgent, true)
        XCTAssertNil(unmatched.identitiesOnly)
        XCTAssertEqual(unmatched.identityFiles, [])
    }

    func testResolveAllHostsParsesIPv6BindAddresses() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let configURL = directory.appendingPathComponent("config")
        try """
        Host ipv6
          HostName example.com
          LocalForward [::1]:8080 127.0.0.1:80
          RemoteForward [fe80::1]:9090 127.0.0.1:90
          DynamicForward [::1]:1080
        """.write(to: configURL, atomically: true, encoding: .utf8)

        let resolver = try SSHConfigLoader().load(from: configURL)
        let host = try XCTUnwrap(resolver.resolve(host: "ipv6"))

        XCTAssertEqual(host.localForwards.count, 1)
        XCTAssertEqual(host.localForwards[0].kind, .local)
        XCTAssertEqual(host.localForwards[0].bindAddress, "::1")
        XCTAssertEqual(host.localForwards[0].bindPort, 8080)
        XCTAssertEqual(host.localForwards[0].targetHost, "127.0.0.1")
        XCTAssertEqual(host.localForwards[0].targetPort, 80)

        XCTAssertEqual(host.remoteForwards.count, 1)
        XCTAssertEqual(host.remoteForwards[0].kind, .remote)
        XCTAssertEqual(host.remoteForwards[0].bindAddress, "fe80::1")
        XCTAssertEqual(host.remoteForwards[0].bindPort, 9090)
        XCTAssertEqual(host.remoteForwards[0].targetHost, "127.0.0.1")
        XCTAssertEqual(host.remoteForwards[0].targetPort, 90)

        XCTAssertEqual(host.dynamicForwards.count, 1)
        XCTAssertEqual(host.dynamicForwards[0].kind, .dynamic)
        XCTAssertEqual(host.dynamicForwards[0].bindAddress, "::1")
        XCTAssertEqual(host.dynamicForwards[0].bindPort, 1080)
    }

    func testMutuallyReferentialIncludesThrowInvalidConfig() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let configURL = directory.appendingPathComponent("a.conf")
        let secondURL = directory.appendingPathComponent("b.conf")
        try "Include b.conf\n".write(to: configURL, atomically: true, encoding: .utf8)
        try "Include a.conf\n".write(to: secondURL, atomically: true, encoding: .utf8)

        XCTAssertThrowsError(try SSHConfigLoader().load(from: configURL)) { error in
            XCTAssertEqual(error.localizedDescription, "SSH config Include cycle: \(configURL.path)")
        }
    }

    func testIncludeCycleThroughSymlinkThrowsInvalidConfig() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let configURL = directory.appendingPathComponent("config")
        let aliasURL = directory.appendingPathComponent("alias.conf")
        try "Include alias.conf\n".write(to: configURL, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: aliasURL, withDestinationURL: configURL)

        XCTAssertThrowsError(try SSHConfigLoader().load(from: configURL)) { error in
            XCTAssertEqual(error.localizedDescription, "SSH config Include cycle: \(configURL.path)")
        }
    }

    func testRepeatedIncludeInSeparateBranchesIsAllowed() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let configURL = directory.appendingPathComponent("config")
        try "Include first.conf second.conf\n".write(to: configURL, atomically: true, encoding: .utf8)
        try "Include shared.conf\n".write(
            to: directory.appendingPathComponent("first.conf"),
            atomically: true,
            encoding: .utf8
        )
        try "Include shared.conf\n".write(
            to: directory.appendingPathComponent("second.conf"),
            atomically: true,
            encoding: .utf8
        )
        try "Host shared\n  HostName shared.example.com\n".write(
            to: directory.appendingPathComponent("shared.conf"),
            atomically: true,
            encoding: .utf8
        )

        let expanded = try SSHConfigLoader().expandedContents(from: configURL)
        XCTAssertEqual(expanded.components(separatedBy: "Host shared").count - 1, 2)
    }

    func testGlobIncludesUseLexicalLinkNamesBeforeCanonicalizing() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let configURL = directory.appendingPathComponent("config")
        let targetURL = directory.appendingPathComponent("90-end.conf")
        try """
        Host prod
          User end
        """.write(to: targetURL, atomically: true, encoding: .utf8)
        try """
        Host prod
          User middle
        """.write(
            to: directory.appendingPathComponent("50-middle.conf"),
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent("10-link.conf"),
            withDestinationURL: targetURL
        )
        try "Include *.conf\n".write(to: configURL, atomically: true, encoding: .utf8)

        let resolver = try SSHConfigLoader().load(from: configURL)
        let host = try XCTUnwrap(resolver.resolve(host: "prod"))

        XCTAssertEqual(host.user, "end")
    }

    private func makeTempDir() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func testGlobIncludeIgnoresDotfilesAndSubdirectories() throws {
        let directory = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let dir = directory.appendingPathComponent("dir", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("sub", isDirectory: true),
            withIntermediateDirectories: true
        )
        try "Host a\n  User ua\n".write(to: dir.appendingPathComponent("a.conf"), atomically: true, encoding: .utf8)
        try "garbage\0binary".write(to: dir.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
        let configURL = directory.appendingPathComponent("config")
        try "Include dir/*\n".write(to: configURL, atomically: true, encoding: .utf8)

        let resolver = try SSHConfigLoader().load(from: configURL)
        XCTAssertEqual(try XCTUnwrap(resolver.resolve(host: "a")).user, "ua")
    }

    func testGlobIncludeOfMissingDirectoryIsIgnored() throws {
        let directory = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let configURL = directory.appendingPathComponent("config")
        try "Include missing/*\nHost b\n  User ub\n".write(to: configURL, atomically: true, encoding: .utf8)

        let resolver = try SSHConfigLoader().load(from: configURL)
        XCTAssertEqual(try XCTUnwrap(resolver.resolve(host: "b")).user, "ub")
    }

    func testGlobIncludeWithLeadingDotPatternMatchesDotfile() throws {
        let directory = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let dir = directory.appendingPathComponent("dir", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "Host d\n  User ud\n".write(to: dir.appendingPathComponent(".hidden.conf"), atomically: true, encoding: .utf8)
        try "Host v\n  User uv\n".write(to: dir.appendingPathComponent("visible.conf"), atomically: true, encoding: .utf8)
        let configURL = directory.appendingPathComponent("config")
        try "Include dir/.*\n".write(to: configURL, atomically: true, encoding: .utf8)

        let resolver = try SSHConfigLoader().load(from: configURL)
        XCTAssertEqual(try XCTUnwrap(resolver.resolve(host: "d")).user, "ud")
        XCTAssertNil(resolver.resolve(host: "v")?.user)
    }

    // #33 check finding 1: OpenSSH separates Host patterns with tabs too.
    func testTabSeparatedHostPatternsMatchLikeOpenSSH() throws {
        let resolver = try loadConfig("Host prod\tstaging\n\tForwardAgent no\n")
        XCTAssertEqual(resolver.resolve(host: "prod")?.forwardAgent, false)
        XCTAssertEqual(resolver.resolve(host: "staging")?.forwardAgent, false)
    }

    // #33 check finding 2: SshConfig cannot parse Match, so ForwardAgent is refused, not guessed.
    func testMatchBlockResolvesForwardAgentNoForEveryHost() throws {
        let resolver = try loadConfig("""
        Host first
          User deploy
        Match host prod
          ForwardAgent no
        Host prod
          HostName prod.example.com
          ForwardAgent yes
        """)
        XCTAssertEqual(resolver.resolve(host: "prod")?.forwardAgent, false)
        XCTAssertEqual(resolver.resolve(host: "first")?.forwardAgent, false)
        XCTAssertEqual(resolver.resolve(host: "prod")?.hostName, "prod.example.com")
    }

    // #33 final check (D47): CRLF line endings must not hide a Match block.
    func testMatchBlockWithCRLFLineEndingsResolvesForwardAgentNo() throws {
        let resolver = try loadConfig("Host prod\r\n  User deploy\r\nMatch host other\r\n  ForwardAgent yes\r\n")
        XCTAssertEqual(resolver.resolve(host: "prod")?.forwardAgent, false)
    }

    // #33 final check (D47): only Host lines lose their tabs; a tab inside a quoted path is kept.
    func testTabInsideQuotedIdentityFileIsKept() throws {
        let resolver = try loadConfig("Host prod\n  IdentityFile \"/tmp/keys/deploy\tkey\"\n")
        XCTAssertEqual(resolver.resolve(host: "prod")?.identityFiles, ["/tmp/keys/deploy\tkey"])
    }

    // #33 check findings 3/4: identityFiles stays explicit-only; key matching gets OpenSSH defaults.
    func testDefaultIdentityNamesOnlyForKeyMatching() throws {
        let resolver = try loadConfig("Host prod\n  HostName prod.example.com\n")
        let host = try XCTUnwrap(resolver.resolve(host: "prod"))
        XCTAssertEqual(host.identityFiles, [])
        XCTAssertEqual(
            host.identityFilesForKeyMatching.map { URL(fileURLWithPath: $0).lastPathComponent },
            ["id_rsa", "id_ecdsa", "id_ecdsa_sk", "id_ed25519", "id_ed25519_sk", "id_dsa"]
        )
        let explicit = try XCTUnwrap(try loadConfig("Host prod\n  IdentityFile ~/.ssh/prod_key\n").resolve(host: "prod"))
        XCTAssertEqual(explicit.identityFilesForKeyMatching.map { URL(fileURLWithPath: $0).lastPathComponent }, ["prod_key"])
    }

    // #47: a quoted "#" is data, not a comment start.
    func testQuotedHashInIncludePathIsNotAComment() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configURL = directory.appendingPathComponent("config")
        try "Include \"has # hash.conf\" # trailing comment\n".write(to: configURL, atomically: true, encoding: .utf8)
        try "Host quoted\n  HostName q.example\n".write(
            to: directory.appendingPathComponent("has # hash.conf"), atomically: true, encoding: .utf8)
        let resolver = try SSHConfigLoader().load(from: configURL)
        XCTAssertEqual(resolver.resolve(host: "quoted")?.hostName, "q.example")
    }

    func testQuotedHashInMatchLineDoesNotHideMatchBlock() throws {
        let resolver = try loadConfig("Host a\n  HostName a.example\nMatch host \"a#b\"\n  ForwardAgent yes\n")
        XCTAssertEqual(resolver.resolve(host: "a")?.forwardAgent, false)
    }

    func testIncludeDepthOverEightThrows() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func chain(_ levels: Int) throws -> URL {
            for index in 0...levels {
                let body = index == levels ? "Host leaf\n  HostName leaf.example\n" : "Include c\(index + 1).conf\n"
                try body.write(to: directory.appendingPathComponent("c\(index).conf"), atomically: true, encoding: .utf8)
            }
            return directory.appendingPathComponent("c0.conf")
        }
        // 8 nested includes below the root is allowed.
        XCTAssertEqual(try SSHConfigLoader().load(from: chain(8)).resolve(host: "leaf")?.hostName, "leaf.example")
        XCTAssertThrowsError(try SSHConfigLoader().load(from: chain(9))) { error in
            XCTAssertEqual(error.localizedDescription, "SSH config Include depth exceeds 8.")
        }
    }

    func testIncludeFileCountOver256Throws() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for index in 0..<257 {
            try "Host h\(index)\n  User u\n".write(to: directory.appendingPathComponent("f\(index).inc"), atomically: true, encoding: .utf8)
        }
        let configURL = directory.appendingPathComponent("config")
        try "Include *.inc\n".write(to: configURL, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try SSHConfigLoader().load(from: configURL)) { error in
            XCTAssertEqual(error.localizedDescription, "SSH config Include count exceeds 256 files.")
        }
        try FileManager.default.removeItem(at: directory.appendingPathComponent("f0.inc"))
        XCTAssertNoThrow(try SSHConfigLoader().load(from: configURL))
    }

    func testIncludesExpandInConfigWithWindowsLineEndings() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "Host first\r\n  HostName first.example\r\n".write(
            to: directory.appendingPathComponent("first.conf"), atomically: true, encoding: .utf8)
        try "Host second\r\n  HostName second.example\r\n".write(
            to: directory.appendingPathComponent("second.conf"), atomically: true, encoding: .utf8)
        let configURL = directory.appendingPathComponent("config")
        try "Include first.conf\r\nHost own\r\n  HostName own.example\r\nInclude second.conf\r\n"
            .write(to: configURL, atomically: true, encoding: .utf8)

        let resolver = try SSHConfigLoader().load(from: configURL)
        XCTAssertEqual(resolver.resolve(host: "first")?.hostName, "first.example")
        XCTAssertEqual(resolver.resolve(host: "own")?.hostName, "own.example")
        XCTAssertEqual(resolver.resolve(host: "second")?.hostName, "second.example")
    }

    func testMatchBlockSettingsDoNotReachTheHostAbove() throws {
        let resolver = try loadConfig("""
        Host web
        Match host other
          User other-user
          Port 2222
          HostName other.example
          ProxyJump bastion
          IdentityFile ~/.ssh/other_key
        Match all
          ServerAliveInterval 15
        Host db
          User db-user
        """)
        let web = try XCTUnwrap(resolver.resolve(host: "web"))
        XCTAssertEqual(web.hostName, "web")
        XCTAssertNil(web.user)
        XCTAssertNil(web.port)
        XCTAssertEqual(web.proxyJump, [])
        XCTAssertNil(web.proxyCommand)
        XCTAssertEqual(web.identityFiles, [])
        XCTAssertEqual(web.serverAliveInterval, 15, "Match all applies to every host")
        XCTAssertEqual(resolver.resolve(host: "db")?.user, "db-user")
    }

    func testRouteInAMatchBlockRefusesOnlyTheHostsItNames() throws {
        let resolver = try loadConfig("""
        Host alias
          HostName alias.corp.example
        Host renamed
          HostName elsewhere.example
        Host routed.corp.example
          ProxyJump other
        Host direct.corp.example
          ProxyJump none
        Match host web,renamed,*.corp.example,!open.corp.example
          User ignored
          ProxyJump ops@bastion.corp.example:2200
        Match originalhost tunnel
          ProxyCommand ssh -W %h:%p bastion.corp.example
        """)
        for host in ["web", "WEB", "alias", "db.corp.example", "tunnel"] {
            let resolved = try XCTUnwrap(resolver.resolve(host: host))
            XCTAssertNotNil(resolved.proxyCommand, host)
            XCTAssertEqual(resolved.proxyJump, [], host)
            XCTAssertNotEqual(resolved.user, "ignored", host)
        }
        // The bastion is not its own jump host, and `host` means the HostName of `renamed`.
        for host in ["open.corp.example", "direct.corp.example", "bastion.corp.example", "renamed", "other.example"] {
            let resolved = try XCTUnwrap(resolver.resolve(host: host))
            XCTAssertNil(resolved.proxyCommand, host)
            XCTAssertEqual(resolved.proxyJump, [], host)
        }
        let routed = try XCTUnwrap(resolver.resolve(host: "routed.corp.example"))
        XCTAssertEqual(routed.proxyJump, ["other"], "The first block that sets a route wins")
        XCTAssertNil(routed.proxyCommand)
    }

    func testMatchRouteToTheSameNameOnAnotherPortIsNotTheHostItself() throws {
        let resolver = try loadConfig("""
        Match host gateway.example
          ProxyJump gateway.example:2200
        """)
        for (savedPort, isRefused) in [(22, true), (2200, false), (nil, false)] as [(Int?, Bool)] {
            let resolved = try XCTUnwrap(resolver.resolve(host: "gateway.example", savedPort: savedPort))
            XCTAssertEqual(resolved.proxyCommand != nil, isRefused, String(describing: savedPort))
        }
    }

    func testValueOfOneQuotationMarkIsRefused() throws {
        for line in ["User \"", "  HostName\t\"  ", "ProxyCommand=\"", "IdentityFile =\"", "Port = \""] {
            XCTAssertThrowsError(try loadConfig("Host web\n\(line)\nHost other\n  User ops\n"), line) { error in
                XCTAssertTrue(error is SSHConfigError, "\(error)")
            }
        }
        XCTAssertThrowsError(try loadConfig("Host \"\n  User ops\n"))
        XCTAssertNoThrow(try loadConfig("Host web\n  User \"\"\n  IdentityFile \"~/a b\"\n"))
    }

    func testMatchConditionsThatCannotBeCheckedMayHold() throws {
        let resolver = try loadConfig("""
        Match host web exec "test -f /tmp/off-site"
          ProxyJump bastion
        Match user root host=db
          ProxyCommand tunnel-client %h
        Match final host *.corp.example
          ProxyJump bastion
        Match localuser admin !host open,late,*.example
          ProxyJump bastion
        Match exec "test -f /tmp/on-site"
          ProxyJump none
        Host late
          HostName late.corp.example
        Host *
          ProxyJump fallback
        """)
        for host in ["web", "db", "late", "anything"] {
            XCTAssertNotNil(resolver.resolve(host: host)?.proxyCommand, host)
            XCTAssertEqual(resolver.resolve(host: host)?.proxyJump, [], host)
        }
        for host in ["open", "other.example"] {
            XCTAssertNil(resolver.resolve(host: host)?.proxyCommand, host)
            XCTAssertEqual(resolver.resolve(host: host)?.proxyJump, ["fallback"], host)
        }
    }

    func testJumpHostOnAnotherPortOfTheSameHostIsNotTheHostItself() throws {
        let resolver = try loadConfig("""
        Host inner
          HostName gateway.example
          Port 22
        Match host gateway.example
          ProxyJump gateway.example:2200
        """)
        XCTAssertNotNil(resolver.resolve(host: "inner")?.proxyCommand)
    }

    func testCommentLinesAreNotDirectives() throws {
        let resolver = try loadConfig("""
        # my-hosts, last checked in spring
        Host web
          HostName web.example
          #ProxyCommand tunnel-client %h
          # User old-user
        """)
        let web = try XCTUnwrap(resolver.resolve(host: "web"))
        XCTAssertEqual(web.hostName, "web.example")
        XCTAssertNil(web.user)
        XCTAssertNil(web.proxyCommand)
        XCTAssertFalse(try loadConfig("# nothing but a comment\n").hasHostBlocks)
    }

    func testTokensInHostNameAndIdentityFileAreExpanded() throws {
        let resolver = try loadConfig("""
        Host web*
          HostName %h.example.com
          User deploy
          Port 2222
          IdentityFile %d/.ssh/%n_%r_%p
          IdentityFile ~/.ssh/%h
          IdentityFile ~/.ssh/100%%_%u
        Host bare
          HostName fe80::1%en0
          IdentityFile ~/.ssh/%r_%p
        """)
        let home = ("~" as NSString).expandingTildeInPath
        let web = try XCTUnwrap(resolver.resolve(host: "web1"))
        XCTAssertEqual(web.hostName, "web1.example.com")
        XCTAssertEqual(web.identityFiles, [
            "\(home)/.ssh/web1_deploy_2222",
            "\(home)/.ssh/web1.example.com",
            "\(home)/.ssh/100%_%u"
        ])
        // The saved server may know the user and the port; a zone identifier is no token.
        let bare = try XCTUnwrap(resolver.resolve(host: "bare"))
        XCTAssertEqual(bare.hostName, "fe80::1%en0")
        XCTAssertEqual(bare.identityFiles, ["\(home)/.ssh/%r_%p"])
    }

    func testProxyNoneMeansDirectAndWinsOverLaterBlocks() throws {
        let resolver = try loadConfig("""
        Host bastion
          ProxyJump none
        Host gateway
          ProxyCommand None
        Host *
          ProxyJump bastion
        """)
        for host in ["bastion", "gateway"] {
            XCTAssertEqual(resolver.resolve(host: host)?.proxyJump, [], host)
            XCTAssertNil(resolver.resolve(host: host)?.proxyCommand, host)
        }
        XCTAssertEqual(resolver.resolve(host: "web")?.proxyJump, ["bastion"])
    }

    func testFirstOfProxyJumpAndProxyCommandWins() throws {
        let resolver = try loadConfig("""
        Host jump-first
          ProxyJump bastion
          ProxyCommand tunnel-client %h
        Host command-first
          ProxyCommand tunnel-client %h
          ProxyJump bastion
        Host command-*
          ProxyJump other
        """)
        XCTAssertEqual(resolver.resolve(host: "jump-first")?.proxyJump, ["bastion"])
        XCTAssertNil(resolver.resolve(host: "jump-first")?.proxyCommand)
        XCTAssertEqual(resolver.resolve(host: "command-first")?.proxyJump, [])
        XCTAssertEqual(resolver.resolve(host: "command-first")?.proxyCommand, "tunnel-client %h")
    }

    func testOnlyPlainSSHProxyCommandBecomesAJumpHost() throws {
        let jumps = [
            "ssh -W %h:%p bastion": "bastion",
            "/usr/bin/ssh -q -W [%h]:%p -p 2200 ops@bastion.example": "ops@bastion.example:2200",
            "ssh bastion -l ops -W %h:%p": "ops@bastion"
        ]
        for (command, token) in jumps {
            let host = try XCTUnwrap(try loadConfig("Host web\n  ProxyCommand \(command)\n").resolve(host: "web"))
            XCTAssertEqual(host.proxyJump, [token], command)
            XCTAssertNil(host.proxyCommand, command)
        }
        let unsupported = [
            "tunnel-client access ssh --hostname %h",
            "ssh bastion nc %h %p",
            "ssh -i ~/.ssh/other -W %h:%p bastion",
            "ssh -W other.example:22 bastion",
            "ssh -W %h:%p %r@bastion",
            "ssh -W %h:%p bastion | tee log"
        ]
        for command in unsupported {
            let host = try XCTUnwrap(try loadConfig("Host web\n  ProxyCommand \(command)\n").resolve(host: "web"))
            XCTAssertEqual(host.proxyJump, [], command)
            XCTAssertEqual(host.proxyCommand, command)
        }
    }

    private func loadConfig(_ text: String) throws -> SSHConfigResolver {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try text.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        return try SSHConfigLoader().load(from: url)
    }
}
