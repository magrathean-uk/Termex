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
        XCTAssertEqual(host.ignoredDirectives, ["ServerAliveCountMax"])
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

    /// The expected values are those that `ssh -G` of OpenSSH 10.6 gives, except that Termex forwards
    /// nothing for the path of a socket or an unknown word, and for a line that OpenSSH refuses.
    func testYesAndNoInAnyLetterCase() throws {
        let off = ["no", "No", "NO", "false", "False", "\"No\"", "No # comment", "no\t#", "\"no\" # comment"]
        let on = ["yes", "Yes", "YES", "true", "True", "\"Yes\"", "yes # comment"]
        for (values, expected) in [(off, false), (on, true)] {
            for value in values {
                for separator in [" ", "=", " = ", "\t"] {
                    let resolver = try loadConfig("""
                    Host web
                      ForwardAgent\(separator)\(value)
                      IdentitiesOnly\(separator)\(value)
                      PasswordAuthentication\(separator)\(value)
                      PubkeyAuthentication\(separator)\(value)
                    Host *
                      ForwardAgent \(expected ? "no" : "yes")
                    """)
                    let host = try XCTUnwrap(resolver.resolve(host: "web"))
                    let line = separator + value
                    XCTAssertEqual(host.forwardAgent, expected, line)
                    XCTAssertEqual(host.identitiesOnly, expected, line)
                    XCTAssertEqual(host.allowsPassword, expected, line)
                    XCTAssertEqual(host.allowsKeys, expected, line)
                }
            }
        }
    }

    func testForwardAgentIsOnOnlyForYes() throws {
        let cases = [
            "yes": true, "/tmp/agent.sock": false, "~/agent.sock": false, "$SSH_AUTH_SOCK": false,
            "\"~/Library/Group Containers/agent.sock\"": false, "/tmp/agent.sock # note": false,
            "none": false, "ask": false, "0": false, "no way": false, "yes no": false, "# comment": false,
            "# yes": false, "#/tmp/agent.sock": false
        ]
        for (value, expected) in cases {
            // The first value counts, so a later yes changes nothing.
            let resolver = try loadConfig("Host web\n  ForwardAgent \(value)\nHost *\n  ForwardAgent yes\n")
            XCTAssertEqual(resolver.resolve(host: "web")?.forwardAgent, expected, value)
        }
        let resolver = try loadConfig("Host web\n  ForwardAgent\u{A0}No\n")
        XCTAssertEqual(resolver.resolve(host: "web")?.forwardAgent, false)
    }

    // #33 check finding 2: Termex does not evaluate Match, so ForwardAgent is refused, not guessed.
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
        try "Include first.conf\r\nInclude second.conf\r\nHost own\r\n  HostName own.example\r\n"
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
          ProxyJump ops@bastion.corp.example:2200
        Match originalhost tunnel
          ProxyCommand ssh -W %h:%p bastion.corp.example
        """)
        for host in ["web", "WEB", "alias", "db.corp.example", "tunnel"] {
            let resolved = try XCTUnwrap(resolver.resolve(host: host))
            XCTAssertNotNil(resolved.proxyCommand, host)
            XCTAssertEqual(resolved.proxyJump, [], host)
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

    func testAnEscapedPercentStaysOneWhileALoginIsStillToCome() throws {
        let resolver = try loadConfig("""
        Host bare
          IdentityFile ~/.ssh/key_%%r_%r_%%p_%p
        """)
        let home = ("~" as NSString).expandingTildeInPath
        var bare = try XCTUnwrap(resolver.resolve(host: "bare"))
        bare.expandLoginTokens(user: "deploy", port: 2222)
        XCTAssertEqual(bare.identityFiles, ["\(home)/.ssh/key_%r_deploy_%p_2222"])
    }

    func testDeferredIdentityFileExpansionKeepsSubstitutedPercentTextLiteral() throws {
        let resolver = try loadConfig("""
        Host web*
          HostName gateway%r.example
          User release%p
          IdentityFile /keys/%h_%n_%r_%p_%%r_%%p
        Host database
          HostName db%p.example
          Port 2222
          IdentityFile /keys/%h_%r_%p
        """)

        var web = try XCTUnwrap(resolver.resolve(host: "web%p"))
        web.expandLoginTokens(user: "saved-user", port: 2200)
        XCTAssertEqual(web.identityFiles, ["/keys/gateway%r.example_web%p_release%p_2200_%r_%p"])

        var database = try XCTUnwrap(resolver.resolve(host: "database"))
        database.expandLoginTokens(user: "saved-user", port: 2200)
        XCTAssertEqual(database.identityFiles, ["/keys/db%p.example_saved-user_2222"])
    }

    func testEmptyProxyJumpLeavesTheNextRouteAvailable() throws {
        for empty in ["", ",", ",,\"  \",", "\"\""] {
            for nextBlock in ["", "\nHost *"] {
                let prefix = "ProxyJump \(empty)\n\(nextBlock)\n"
                let jump = try resolveWeb(prefix + "ProxyJump bastion")
                XCTAssertEqual(jump.proxyJump, ["bastion"], prefix)
                XCTAssertNil(jump.proxyCommand, prefix)

                let command = try resolveWeb(prefix + "ProxyCommand tunnel-client %h")
                XCTAssertEqual(command.proxyJump, [], prefix)
                XCTAssertEqual(command.proxyCommand, "tunnel-client %h", prefix)
            }
        }
    }

    func testExplicitProxyNoneConsumesTheRoute() throws {
        for none in ["ProxyJump none", "ProxyCommand none"] {
            for nextBlock in ["", "\nHost *"] {
                for later in ["ProxyJump bastion", "ProxyCommand tunnel-client %h"] {
                    let lines = "ProxyJump ,\n\(none)\n\(nextBlock)\n\(later)"
                    let host = try resolveWeb(lines)
                    XCTAssertEqual(host.proxyJump, [], lines)
                    XCTAssertNil(host.proxyCommand, lines)
                }
            }
        }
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

    // MARK: Which Host blocks apply

    func testLiteralAndWildcardPatternsKeepCharacterMatching() throws {
        let resolver = try loadConfig("""
        Host café
          Port 2200
        Host db-? !db-x
          Port 2201
        Host db-*
          Port 2202
        """)
        XCTAssertEqual(resolver.resolve(host: "cafe\u{301}")?.port, 2200)
        XCTAssertNil(resolver.resolve(host: "CAFÉ")?.port)
        XCTAssertEqual(resolver.resolve(host: "db-🇬🇧")?.port, 2201)
        XCTAssertEqual(resolver.resolve(host: "db-x")?.port, 2202)
        XCTAssertEqual(resolver.resolve(host: "db-ab")?.port, 2202)
    }

    func testNegatedPatternExcludesTheHost() throws {
        let resolver = try loadConfig("""
        Host * !untrusted !bastion
          ForwardAgent yes
          ProxyJump bastion
          User deploy
        Host !lonely
          Port 2222
        Host web !web
          Port 2223
        """)
        for host in ["untrusted", "bastion"] {
            let excluded = try XCTUnwrap(resolver.resolve(host: host))
            XCTAssertNil(excluded.forwardAgent, host)
            XCTAssertEqual(excluded.proxyJump, [], host)
            XCTAssertNil(excluded.user, host)
        }
        let web = try XCTUnwrap(resolver.resolve(host: "web"))
        XCTAssertEqual(web.forwardAgent, true)
        XCTAssertEqual(web.proxyJump, ["bastion"])
        // A negated pattern alone matches nothing, and it wins over a positive one.
        XCTAssertNil(web.port)
    }

    func testAliasWithHostNameIsNoAliasWhenItsBlockExcludesIt() throws {
        let resolver = try loadConfig("""
        Host prod !prod
          HostName other.example
        """)
        XCTAssertEqual(resolver.resolve(host: "prod")?.hostName, "prod")
        XCTAssertEqual(resolver.resolve(host: "prod")?.isExplicitHostAlias, false)
        XCTAssertEqual(resolver.resolveAllHosts().map(\.hostAlias), [])
    }

    func testSettingsBeforeTheFirstHostLineApplyToEveryHost() throws {
        let resolver = try loadConfig("""
        User deploy
        ServerAliveInterval 30
        Host web # the shop
          HostName web.example
          User shop
        """)
        XCTAssertEqual(resolver.resolve(host: "web")?.user, "deploy", "The first value wins")
        XCTAssertEqual(resolver.resolve(host: "other")?.serverAliveInterval, 30)
        XCTAssertEqual(resolver.resolveAllHosts().map(\.hostAlias), ["web"], "A comment names no host")
    }

    func testIdentityFilesOfAllMatchingBlocksAddUp() throws {
        let resolver = try loadConfig("""
        Host prod
          IdentityFile /keys/prod
          IdentityFile /keys/shared
        Host other
          IdentityFile /keys/other
        Host *
          IdentityFile /keys/shared
          IdentityFile /keys/fallback
        """)
        XCTAssertEqual(resolver.resolve(host: "prod")?.identityFiles, ["/keys/prod", "/keys/shared", "/keys/fallback"])
    }

    func testFirstValueInABlockWins() throws {
        let resolver = try loadConfig("""
        Host prod
          HostName first.example
          HostName second.example
          Port 2201
          Port 2202
        """)
        XCTAssertEqual(resolver.resolve(host: "prod")?.hostName, "first.example")
        XCTAssertEqual(resolver.resolve(host: "prod")?.port, 2201)
    }

    // MARK: Include

    func testIncludeInsideAHostBlockAppliesOnlyToThatBlock() throws {
        let resolver = try loadFiles([
            "config": """
            Host *.corp !open.corp
              Include corp.conf
              Port 2222
            Host *
              User everyone
            """,
            "corp.conf": """
            IdentityFile /keys/corp
            Host *
              ProxyJump bastion.corp
              ForwardAgent yes
            Host web
              User web-user
            """
        ])
        let corp = try XCTUnwrap(resolver.resolve(host: "db.corp"))
        XCTAssertEqual(corp.proxyJump, ["bastion.corp"])
        XCTAssertEqual(corp.forwardAgent, true)
        XCTAssertEqual(corp.identityFiles, ["/keys/corp"])
        XCTAssertEqual(corp.port, 2222, "The lines after the Include still belong to the block")
        for host in ["web", "open.corp"] {
            let other = try XCTUnwrap(resolver.resolve(host: host))
            XCTAssertEqual(other.proxyJump, [], host)
            XCTAssertNil(other.forwardAgent, host)
            XCTAssertEqual(other.identityFiles, [], host)
            XCTAssertNil(other.port, host)
            XCTAssertEqual(other.user, "everyone", host)
        }
        XCTAssertEqual(resolver.resolveAllHosts(), [], "Nothing can match both *.corp and web")
    }

    func testNestedIncludesKeepEveryCondition() throws {
        let resolver = try loadFiles([
            "config": "Host *.corp\n  Include first.conf\n",
            "first.conf": "Host db.*\n  Include second.conf\n  Port 2222\n",
            "second.conf": "Host *\n  User nested\n"
        ])
        XCTAssertEqual(resolver.resolve(host: "db.corp")?.user, "nested")
        XCTAssertEqual(resolver.resolve(host: "db.corp")?.port, 2222)
        for host in ["db.example", "web.corp"] {
            XCTAssertNil(resolver.resolve(host: host)?.user, host)
            XCTAssertNil(resolver.resolve(host: host)?.port, host)
        }
    }

    func testSettingsAfterATopLevelIncludeApplyToEveryHost() throws {
        let resolver = try loadFiles([
            "config": "Include hosts.conf\nUser deploy\nHost own\n  HostName own.example\n",
            "hosts.conf": "Host included\n  HostName included.example\n"
        ])
        for host in ["included", "own", "other"] {
            XCTAssertEqual(resolver.resolve(host: host)?.user, "deploy", host)
        }
    }

    func testIncludeInsideAMatchBlockStaysInactive() throws {
        let resolver = try loadFiles([
            "config": """
            Match host web exec "test -f /tmp/off-site"
              Include site.conf
              User match-user
            Host *
              User everyone
            """,
            "site.conf": "Host web db\n  Port 2222\n  ProxyJump bastion\n"
        ])
        let web = try XCTUnwrap(resolver.resolve(host: "web"))
        XCTAssertNil(web.port)
        XCTAssertEqual(web.user, "everyone")
        XCTAssertNotNil(web.proxyCommand, "The route may apply, so the host is not contacted directly")
        XCTAssertNil(resolver.resolve(host: "db")?.proxyCommand)
    }

    func testStoredCopyResolvesLikeTheFilesItCameFrom() throws {
        let directory = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        try "Host *.corp\n  Include corp.conf ~/.other/missing\n  Port 2222\n"
            .write(to: directory.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try "Host *\n  User corp\n"
            .write(to: directory.appendingPathComponent("corp.conf"), atomically: true, encoding: .utf8)
        let expanded = try SSHConfigLoader().expandedContents(from: directory.appendingPathComponent("config"))

        // The app keeps only the expanded text and expands it again at every use.
        let resolver = try loadFiles(["config": expanded])
        XCTAssertEqual(resolver.resolve(host: "db.corp")?.user, "corp")
        XCTAssertEqual(resolver.resolve(host: "db.corp")?.port, 2222)
        XCTAssertNil(resolver.resolve(host: "db.example")?.user)
        XCTAssertEqual(resolver.missingIncludes, ["~/.other/missing"])
    }

    func testIncludePathsMeanThePickedFolder() throws {
        let resolver = try loadFiles([
            "config": "Include ~/.ssh/config.d/*.conf nested/first.conf ho[s]ts-[0-9]\nInclude team-*/config\n",
            "config.d/a.conf": "Host tilde\n  Port 1001\n",
            "nested/first.conf": "Include shared.conf\n",
            "shared.conf": "Host relative\n  Port 1002\n",
            "nested/shared.conf": "Host beside\n  Port 1003\n",
            "hosts-7": "Host digit\n  Port 1004\n",
            "hosts-x": "Host letter\n  Port 1005\n",
            "team-a/config": "Host team\n  Port 1006\n"
        ])
        XCTAssertEqual(resolver.resolveAllHosts().map(\.hostAlias), ["digit", "relative", "team", "tilde"])
        XCTAssertEqual(resolver.missingIncludes, [])
    }

    func testIncludesThatOpenNothingAreNamed() throws {
        let resolver = try loadFiles([
            "config": """
            Include ~/.other/ssh/config
            Include missing/* gone.conf # why
            Include gone.conf
            Host web
              User ops
            """
        ])
        XCTAssertEqual(resolver.missingIncludes, ["~/.other/ssh/config", "missing/*", "gone.conf"])
        XCTAssertEqual(resolver.resolve(host: "web")?.user, "ops")
    }

    // MARK: Forwards and addresses

    func testForwardsOfAllMatchingBlocksAddUp() throws {
        let resolver = try loadConfig("""
        Host web
          DynamicForward 1080
          DynamicForward 1081
          LocalForward 8080 localhost:80
        Host *
          DynamicForward 1082
          DynamicForward 1080
          LocalForward 8443 localhost:443
        """)
        let web = try XCTUnwrap(resolver.resolve(host: "web"))
        XCTAssertEqual(web.dynamicForwards.map(\.bindPort), [1080, 1081, 1082])
        XCTAssertEqual(web.dynamicForwards.map(\.bindAddress), ["127.0.0.1", "127.0.0.1", "127.0.0.1"])
        XCTAssertEqual(web.localForwards.map(\.bindPort), [8080, 8443])
    }

    func testForwardAddressForms() throws {
        let resolver = try loadConfig("""
        Host web
          LocalForward :8080 [::1]:5432
          LocalForward *:8081 db.example:5432
          LocalForward localhost:8082 [2001:db8::1]:80
          RemoteForward [::]:9090 127.0.0.1:90
          DynamicForward *:1080
        """)
        let web = try XCTUnwrap(resolver.resolve(host: "web"))
        XCTAssertEqual(web.localForwards.map(\.bindAddress), ["0.0.0.0", "0.0.0.0", "localhost"])
        XCTAssertEqual(web.localForwards.map(\.targetHost), ["::1", "db.example", "2001:db8::1"])
        XCTAssertEqual(web.localForwards.map(\.targetPort), [5432, 5432, 80])
        XCTAssertEqual(web.remoteForwards.map(\.bindAddress), ["::"])
        XCTAssertEqual(web.dynamicForwards.map(\.bindAddress), ["0.0.0.0"])
        XCTAssertEqual(web.ignoredDirectives, [])
    }

    func testForwardsThatCannotBeUnderstoodAreNamed() throws {
        let lines = [
            "LocalForward 8080 localhost", "LocalForward /tmp/a.sock localhost:80", "RemoteForward 1080",
            "LocalForward 8080 ::1:80", "DynamicForward 99999"
        ]
        let resolver = try loadConfig("Host web\n  " + lines.joined(separator: "\n  ") + "\n")
        let web = try XCTUnwrap(resolver.resolve(host: "web"))
        XCTAssertEqual(web.localForwards + web.remoteForwards + web.dynamicForwards, [])
        XCTAssertEqual(web.ignoredDirectives, lines)
    }

    func testAddressWithAndWithoutBracketsAndPort() {
        let forms: [(text: String, host: String, port: Int?)] = [
            ("bastion", "bastion", nil),
            ("bastion:2222", "bastion", 2222),
            ("[2001:db8::1]:2222", "2001:db8::1", 2222),
            ("[2001:db8::1]", "2001:db8::1", nil),
            ("2001:db8::1", "2001:db8::1", nil),
            (":8080", "", 8080)
        ]
        for form in forms {
            XCTAssertEqual(SSHConfigAddress(form.text)?.host, form.host, form.text)
            XCTAssertEqual(SSHConfigAddress(form.text)?.port, form.port, form.text)
        }
        for text in ["bastion:", "bastion:ssh", "bastion:0", "bastion:65536", "[::1]22"] {
            XCTAssertNil(SSHConfigAddress(text), text)
        }
        XCTAssertEqual(SSHConfigAddress.text(host: "::1", port: 22), "[::1]:22")
        XCTAssertEqual(SSHConfigAddress.text(host: "web.example", port: 22), "web.example:22")
    }

    // MARK: Settings that Termex does not follow

    func testUnsupportedDirectivesOfMatchingBlocksAreNamedOnce() throws {
        let resolver = try loadConfig("""
        Host web
          HostKeyAlias web-key
          StrictHostKeyChecking yes
          RekeyLimit nonsense
          AddKeysToAgent yes
          UseKeychain yes
        Host other
          CertificateFile ~/.ssh/other-cert.pub
        Host *
          stricthostkeychecking no
          UserKnownHostsFile ~/.ssh/work_hosts
        """)
        XCTAssertEqual(
            resolver.resolve(host: "web")?.ignoredDirectives,
            ["HostKeyAlias", "StrictHostKeyChecking", "RekeyLimit", "UserKnownHostsFile"]
        )
    }

    func testAuthenticationSettingsRuleOutLoginMethods() throws {
        let cases: [(lines: String, password: Bool, keys: Bool)] = [
            ("User ops", true, true),
            ("PasswordAuthentication no", false, true),
            ("PasswordAuthentication no\n  PasswordAuthentication yes", false, true),
            ("PubkeyAuthentication no", true, false),
            ("PreferredAuthentications publickey", false, true),
            ("PreferredAuthentications password,publickey", true, true),
            ("PreferredAuthentications keyboard-interactive", true, false)
        ]
        for (lines, password, keys) in cases {
            let host = try XCTUnwrap(try loadConfig("Host web\n  \(lines)\n").resolve(host: "web"))
            XCTAssertEqual(host.allowsPassword, password, lines)
            XCTAssertEqual(host.allowsKeys, keys, lines)
            XCTAssertEqual(host.ignoredDirectives, [], lines)
        }
    }

    // MARK: As OpenSSH reads it

    private struct OpenSSHCase {
        var config: String
        var included: String?
        var hostName: String
        var user: String?
        var port: Int
        var keys: [String]
        var jump: [String]
        var forwardsAgent: Bool
    }

    /// Every expected value is what `ssh -G` of OpenSSH 10.6 answers for the host `web`.
    private static let openSSHCases: [OpenSSHCase] = [
        .init(config: "Host web\n  IdentityFile /k/work # old: /k/personal\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: ["/k/work"], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  IdentityFile '/k/a b'\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: ["/k/a b"], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  IdentityFile /k/a\\ b\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: ["/k/a b"], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  IdentityFile \"/k/a\"b\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: ["/k/ab"], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  HostName 10.0.0.1 # prod\n  User root # admin\n", included: nil,
              hostName: "10.0.0.1", user: "root", port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  HostName \"a.example\" # c\n  User 'x y'\n", included: nil,
              hostName: "a.example", user: "x y", port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  User one\n  User two\n  Port 1\n  Port 2\n  HostName a\n  HostName b\n", included: nil,
              hostName: "a", user: "one", port: 1, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  ProxyJump bastion # ask ops@example.org\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: ["bastion"], forwardsAgent: false),
        .init(config: "Host web\n  ProxyJump none # direct\nHost *\n  ForwardAgent yes\n  ProxyJump gate\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: [], forwardsAgent: true),
        .init(config: "Host web\n  ProxyJump one\n  ProxyJump two\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: ["one"], forwardsAgent: false),
        .init(config: "Host web\n  ProxyJump ssh://ops@bastion:2222\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: ["ops@bastion:2222"], forwardsAgent: false),
        .init(config: "Host web\n  ProxyJump a,b # c\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: ["a", "b"], forwardsAgent: false),
        .init(config: "Host web\n  Port 02222\n", included: nil,
              hostName: "web", user: nil, port: 2222, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  Port '22'\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host 'web'\n  ForwardAgent no\nHost *\n  ForwardAgent yes\n  ProxyJump gate\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: ["gate"], forwardsAgent: false),
        .init(config: "Host \"db\" 'web' # x\n  ForwardAgent no\nHost *\n  ForwardAgent yes\n  ProxyJump gate\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: ["gate"], forwardsAgent: false),
        .init(config: "Host web#1\n  ForwardAgent yes\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host db # web\n  ForwardAgent yes\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  ForwardAgent no # x\nHost *\n  ForwardAgent yes\n  ProxyJump gate\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: ["gate"], forwardsAgent: false),
        .init(config: "Host web\n  ForwardAgent 'no'\nHost *\n  ForwardAgent yes\n  ProxyJump gate\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: ["gate"], forwardsAgent: false),
        .init(config: "Host web\n  # never:\u{2028}ForwardAgent yes\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  # never:\u{85}ForwardAgent yes\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  # never:\u{0C}ForwardAgent yes\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  # never:\u{0B}ForwardAgent yes\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  # never:\rForwardAgent yes\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "host web\n  user ops\nHOST db\n  FORWARDAGENT yes\n", included: nil,
              hostName: "web", user: "ops", port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host=web\n  User=ops\n  Port = 2200\n", included: nil,
              hostName: "web", user: "ops", port: 2200, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host web\r\n  User ops\r\n  ForwardAgent No\r\nHost *\r\n  ForwardAgent yes\r\n  ProxyJump gate\r\n", included: nil,
              hostName: "web", user: "ops", port: 22, keys: [], jump: ["gate"], forwardsAgent: false),
        .init(config: "Host web\n  User a\nMatch host db\n  User b\n  ProxyJump evil\n  ForwardAgent yes\n", included: nil,
              hostName: "web", user: "a", port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "User all\nHost web\n  User ops\nMatch all\n  Port 2200\n  User late\n", included: nil,
              hostName: "web", user: "all", port: 2200, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host db\n  User x\nMatch all\n  User everyone\n", included: nil,
              hostName: "web", user: "everyone", port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  IdentitiesOnly 'yes'\n  IdentityFile /k/a\n  IdentityFile /k/b # x\n", included: nil,
              hostName: "web", user: nil, port: 22, keys: ["/k/a", "/k/b"], jump: [], forwardsAgent: false),
        .init(config: "Include c.conf\nForwardAgent no\nUser g\nHost *\n  ForwardAgent yes\n", included: "Host work\n  User w\n",
              hostName: "web", user: "g", port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Include=c.conf\nHost *\n  ForwardAgent yes\n", included: "Host web\n  ForwardAgent no\n",
              hostName: "web", user: nil, port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host db\n  Include c.conf\n  User d\nHost *\n  User z\n", included: "User q\n",
              hostName: "web", user: "z", port: 22, keys: [], jump: [], forwardsAgent: false),
        .init(config: "Host web\n  Include c.conf\n  Port 2200\n", included: "Host work\n  User w\n",
              hostName: "web", user: nil, port: 2200, keys: [], jump: [], forwardsAgent: false)
    ]

    func testValuesAreThoseOfOpenSSH() throws {
        for test in Self.openSSHCases {
            let resolver: SSHConfigResolver
            if let included = test.included {
                resolver = try loadFiles(["config": test.config, "c.conf": included])
            } else {
                resolver = try loadConfig(test.config)
            }
            let name = test.config.debugDescription
            let host = try XCTUnwrap(resolver.resolve(host: "web"), name)
            XCTAssertEqual(host.hostName, test.hostName, name)
            XCTAssertEqual(host.user, test.user, name)
            XCTAssertEqual(host.port ?? 22, test.port, name)
            XCTAssertEqual(host.identityFiles, test.keys, name)
            XCTAssertEqual(host.proxyJump, test.jump, name)
            XCTAssertEqual(host.forwardAgent == true, test.forwardsAgent, name)
        }
    }

    func testMisspeltBlockLinesAreRefused() {
        for line in ["Hosts lab", "Hots lab", "Matches all", "H\u{F6}st lab"] {
            XCTAssertThrowsError(try loadConfig("Host web\n  User a\n\(line)\n  ForwardAgent yes\n"), line)
        }
    }

    func testClearAllForwardings() throws {
        let forwards = "  LocalForward 8080 localhost:80\n  RemoteForward 9090 localhost:90\n  DynamicForward 1080\n"
        let cases = [
            ("Host web\n  ClearAllForwardings yes\n\(forwards)", 0),
            ("Host web\n\(forwards)Host *\n  ClearAllForwardings yes\n", 0),
            ("Host web\n  ClearAllForwardings no\nHost *\n  ClearAllForwardings yes\n\(forwards)", 3)
        ]
        for (config, count) in cases {
            let host = try XCTUnwrap(try loadConfig(config).resolve(host: "web"))
            XCTAssertEqual((host.localForwards + host.remoteForwards + host.dynamicForwards).count, count, config)
            XCTAssertEqual(host.ignoredDirectives, [], config)
        }
    }

    func testProxyCommandKeepsTheWholeLine() throws {
        let host = try resolveWeb("ProxyCommand tunnel-client %h # note")
        XCTAssertEqual(host.proxyCommand, "tunnel-client %h # note")
    }

    func testSizeAndBlockLimits() throws {
        let blocks = String(repeating: "Host web\n", count: maximumConfigBlocks)
        XCTAssertNoThrow(try loadConfig(blocks))
        XCTAssertThrowsError(try loadConfig(blocks + "Host web\n")) { error in
            XCTAssertEqual(error.localizedDescription, "The SSH config has more than 2000 Host and Match blocks.")
        }
        let comment = "#" + String(repeating: "a", count: maximumConfigBytes - 1)
        XCTAssertNoThrow(try loadConfig(comment))
        XCTAssertThrowsError(try loadConfig(comment + "a")) { error in
            XCTAssertEqual(error.localizedDescription, "The SSH config is larger than 512 KB.")
        }
        XCTAssertThrowsError(try loadFiles(["config": "Include big.conf\n", "big.conf": comment])) { error in
            XCTAssertEqual(error.localizedDescription, "The SSH config is larger than 512 KB.")
        }
    }

    func testSettingsInAMatchBlockThatMayApplyRefuseTheHost() throws {
        for line in ["HostName other.example", "User other", "Port 2200", "IdentityFile /keys/other"] {
            let resolver = try loadConfig("Match host web\n  \(line)\nHost *\n  ProxyJump gate\n")
            let web = try XCTUnwrap(resolver.resolve(host: "web"))
            XCTAssertEqual(web.matchSetting, "\(line) (in a Match block)")
            XCTAssertEqual(web.proxyCommand, web.matchSetting, line)
            XCTAssertEqual(web.proxyJump, [], line)
            let db = try XCTUnwrap(resolver.resolve(host: "db"))
            XCTAssertNil(db.proxyCommand, line)
            XCTAssertEqual(db.proxyJump, ["gate"], line)
        }
    }

    func testMatchSettingThatAnEarlierValueOverrulesRefusesNothing() throws {
        let resolver = try loadConfig("""
        Host web
          HostName web.example
          User ops
          Port 22
        Match exec "test -f /tmp/off-site"
          HostName other.example
          User other
          Port 2200
        """)
        XCTAssertNil(resolver.resolve(host: "web")?.proxyCommand)
        XCTAssertNotNil(resolver.resolve(host: "db")?.proxyCommand)
    }

    // MARK: Values

    func testEveryValueKindIsRead() throws {
        let host = try resolveWeb("""
        HostName web.example
        User ops
        Port 2200
        IdentityFile /keys/a
        IdentityFile /keys/b
        IdentitiesOnly yes
        ForwardAgent no
        ProxyJump one, two,,three
        """)
        XCTAssertEqual(host.hostName, "web.example")
        XCTAssertEqual(host.user, "ops")
        XCTAssertEqual(host.port, 2200)
        XCTAssertEqual(host.identityFiles, ["/keys/a", "/keys/b"])
        XCTAssertEqual(host.identitiesOnly, true)
        XCTAssertEqual(host.forwardAgent, false)
        XCTAssertEqual(host.proxyJump, ["one", "two", "three"])
        XCTAssertNil(host.proxyCommand)
    }

    func testQuotationMarksBackslashesAndComments() throws {
        let cases = [
            "\"ops\"": "ops", "'ops'": "ops", "\"\"ops\"\"": "ops", "\" ops \"": " ops ", "ops # note": "ops",
            "o\\'ps": "o'ps", "a\\ b": "a b", "DOMAIN\\ops": "DOMAIN\\ops", "ops#1": "ops#1"
        ]
        for (written, read) in cases {
            XCTAssertEqual(try resolveWeb("User \(written)").user, read, written)
        }
        for written in ["\"ops", "ops\"", "o'ps"] {
            XCTAssertThrowsError(try resolveWeb("User \(written)"), written)
        }
        XCTAssertEqual(try resolveWeb("Port \"2200\"").port, 2200)
        XCTAssertEqual(try resolveWeb("IdentitiesOnly 'no'").identitiesOnly, false)
    }

    func testEqualsSignBeforeAValue() throws {
        let cases = [
            "User=ops": "ops", "User = ops": "ops", "User\t=\t\"ops\"": "ops", "User==ops": "=ops",
            "\u{A0}User ops": "ops", "User\u{A0}ops": "ops"
        ]
        for (line, user) in cases {
            XCTAssertEqual(try resolveWeb(line).user, user, line)
        }
    }

    func testASettingWithOnlyACommentSetsNothing() throws {
        for comment in ["#", "##", "# ops", "#ops", "= # ops", "\t#"] {
            let host = try resolveWeb("""
              User \(comment)
              HostName \(comment)
              IdentityFile \(comment)
              IdentitiesOnly \(comment)
              ProxyJump \(comment)
              Port \(comment)
              Port 2200
            """)
            XCTAssertNil(host.user, comment)
            XCTAssertEqual(host.hostName, "web", comment)
            XCTAssertEqual(host.identityFiles, [], comment)
            XCTAssertNil(host.identitiesOnly, comment)
            XCTAssertEqual(host.proxyJump, [], comment)
            XCTAssertEqual(host.port, 2200, comment)
        }
    }

    func testPortForms() throws {
        let valid = ["22": 22, "022": 22, "02222": 2222, "+22": 22, "65535": 65_535, "22 # ssh": 22]
        for (written, port) in valid {
            XCTAssertEqual(try resolveWeb("Port \(written)").port, port, written)
        }
        let invalid = ["65536", "0", "00", "0x16", "0xFFFF", "-1", "0b101", "0o26", "0X16", "0x", "ssh", "2 2", "\"22", "22\""]
        for written in invalid {
            assertRefused("Port \(written)", "The port is not valid in the SSH config line \"Port \(written)\".")
        }
        for space in [" ", "\t", "\u{A0}"] {
            assertRefused("Port ssh\(space)# a secret", "The port is not valid in the SSH config line \"Port ssh\".")
        }
    }

    func testIdentitiesOnlyRefusesOtherWords() {
        for written in ["1", "yes no", "none", "\"\"", "\"yes"] {
            assertRefused(
                "IdentitiesOnly \(written)",
                "Only yes or no can stand in the SSH config line \"IdentitiesOnly \(written)\"."
            )
        }
    }

    func testSingleQuotationMarkIsRefused() {
        for line in ["User \"", "\u{A0}User \"", "User\u{A0}\""] {
            XCTAssertThrowsError(try resolveWeb(line), line) { error in
                XCTAssertTrue(error.localizedDescription.hasPrefix("A quotation mark has no end"), "\(error)")
            }
        }
    }

    func testEmptyValues() throws {
        XCTAssertEqual(try resolveWeb("User \"\"").user, "")
        XCTAssertEqual(try resolveWeb("HostName \"\"").hostName, "")
        XCTAssertEqual(try resolveWeb("IdentityFile \"\"").identityFiles, [""])
        XCTAssertEqual(try resolveWeb("ProxyJump ,\nHost *\nProxyJump later").proxyJump, ["later"])
        XCTAssertNil(try resolveWeb("User=").user)
        XCTAssertNil(try resolveWeb("Port =").port)
        assertRefused("Port \"\"", "The port is not valid in the SSH config line \"Port \"\"\".")
    }

    func testErrorDoesNotShowALineWithoutAKnownKeyword() {
        let hidden = "The SSH config has a line that Termex cannot read. It is not shown, as it may hold a password or a key."
        for line in ["pass-word hunter2", "-----BEGIN KEY-----", "ab+cd/ef==", "User-x ops"] {
            assertRefused(line, hidden)
        }
    }

    /// Text copied from a web page often has non-breaking spaces.
    func testLinesWithNonBreakingSpacesAreReadLikeOthers() throws {
        let resolver = try loadConfig("""
        \u{A0}Host\u{A0}web db
        \u{A0}\u{A0}User first
        \u{A0}User\u{A0}second
        \u{A0}Compression maybe
        \u{A0}# a comment
        Host\u{A0}other
          User third
          PasswordAuthentication\u{A0}no\u{A0}# note
        Host one\u{A0}two
          Port 2222
        """)
        // Between two words it is part of the word, as in OpenSSH.
        XCTAssertNil(resolver.resolve(host: "one")?.port)
        XCTAssertNil(resolver.resolve(host: "two")?.port)
        XCTAssertEqual(resolver.resolve(host: "db")?.user, "first")
        XCTAssertEqual(resolver.resolve(host: "other")?.allowsPassword, false)
        XCTAssertEqual(resolver.resolve(host: "web")?.user, "first")
        XCTAssertEqual(resolver.resolve(host: "other")?.user, "third")
        XCTAssertEqual(resolver.resolve(host: "web")?.ignoredDirectives, ["Compression"])
    }

    private func resolveWeb(_ lines: String) throws -> ResolvedHostConfig {
        // Outside XCTUnwrap, which on Linux counts an expected error as a failure.
        let host = try loadConfig("Host web\n\(lines)\n").resolve(host: "web")
        return try XCTUnwrap(host)
    }

    private func assertRefused(_ lines: String, _ message: String) {
        XCTAssertThrowsError(try resolveWeb(lines), lines) { error in
            XCTAssertEqual(error.localizedDescription, message, lines)
        }
    }

    /// Writes the files, whose names may contain folders, and loads the one called "config".
    private func loadFiles(_ files: [String: String]) throws -> SSHConfigResolver {
        let directory = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        for (name, text) in files {
            let url = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        return try SSHConfigLoader().load(from: directory.appendingPathComponent("config"))
    }

    private func loadConfig(_ text: String) throws -> SSHConfigResolver {
        try SSHConfigLoader().load(expandedContents: text)
    }
}
