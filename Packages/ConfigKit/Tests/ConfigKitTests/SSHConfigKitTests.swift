import XCTest
@testable import ConfigKit

final class SSHConfigKitTests: XCTestCase {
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
}
