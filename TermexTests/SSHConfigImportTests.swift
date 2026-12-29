import ConfigKit
import Foundation
import SwiftData
import XCTest
@testable import Termex

/// What an imported SSH config changes for the servers that are saved already, and what the app says
/// about the parts that it does not use.
@MainActor
final class SSHConfigImportTests: XCTestCase {
    private var sshConfig: SSHConfigFixture!

    override func setUp() async throws {
        try await super.setUp()
        sshConfig = try makeSSHConfigFixture()
    }

    // MARK: Saved passwords

    func testPreparedImportReturnsTheSameRowsWithoutReadingThePickedFolderAgain() throws {
        let context = try ArchiveImportFixture.makeContext()
        let source = sshConfig.folder.appendingPathComponent("picked", isDirectory: true)
        let nested = source.appendingPathComponent("nested/config.d", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try "Include nested/inner\nHost entry\n  HostName entry.example\n"
            .write(to: source.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try "Include nested/config.d/hosts\n".write(
            to: nested.deletingLastPathComponent().appendingPathComponent("inner"), atomically: true, encoding: .utf8
        )
        let generated = (0..<200).map { "Host host-\($0)\n  HostName target-\($0).example\n" }.joined()
        try generated.write(to: nested.appendingPathComponent("hosts"), atomically: true, encoding: .utf8)

        let prepared = try ConfigStore.prepareImport(from: source)
        XCTAssertEqual(prepared.overview.hosts.count, 201)
        XCTAssertEqual(Set(prepared.overview.hosts.map(\.hostAlias)), Set(["entry"] + (0..<200).map { "host-\($0)" }))
        XCTAssertTrue(prepared.overview.notices.isEmpty)
        // The provider need not keep its source open after preparation.
        try FileManager.default.removeItem(at: source)
        let committed = try ConfigStore.commitImport(prepared, in: context, storage: sshConfig.storage)

        XCTAssertEqual(committed.overview.hosts, prepared.overview.hosts)
        XCTAssertEqual(committed.overview.notices, prepared.overview.notices)
        XCTAssertEqual(committed.location, source.path)
        XCTAssertEqual(committed.importDate, ConfigStore.lastImportDate(storage: sshConfig.storage))
        let reopened = try ConfigStore.overview(storage: sshConfig.storage)
        XCTAssertEqual(reopened.hosts.map(\.hostAlias), prepared.overview.hosts.map(\.hostAlias))
        XCTAssertEqual(reopened.hosts.map(\.hostName), prepared.overview.hosts.map(\.hostName))
    }

    func testSlowImportCannotReplaceAConfigCommittedWhileItWasReading() async throws {
        let context = try ArchiveImportFixture.makeContext()
        let source = try sshConfig.writeSource("Host old\n  HostName old.example\n")
        let (entered, started) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let job = SSHConfigImportJob { url in
            let prepared = Result { try ConfigStore.prepareImport(from: url) }
            started.yield(())
            release.wait()
            return try prepared.get()
        }
        var outcome: Result<ConfigStore.CommittedImport, any Error>?
        let task = job.start(from: source, in: context, storage: sshConfig.storage) { outcome = $0 }
        var reader = entered.makeAsyncIterator()
        _ = await reader.next()

        do {
            _ = try importConfig("Host newer\n  HostName new.example\n", in: context)
        } catch {
            release.signal()
            throw error
        }
        release.signal()
        await task.value
        guard case .failure(ConfigStoreError.changedDuringImport)? = outcome else {
            return XCTFail("The slow import may not overwrite another screen's change")
        }
        XCTAssertEqual(try ConfigStore.resolveHosts(storage: sshConfig.storage).map(\.hostAlias), ["newer"])
    }

    func testImportThatRedirectsAServerUnlinksOnlyItsPassword() throws {
        let context = try ArchiveImportFixture.makeContext()
        let gateway = ServerProfile(name: "office", hostname: "office.example", username: "ops")
        let redirected = makeServer("prod")
        let behindGateway = makeServer("inner")
        behindGateway.jumpHostID = gateway.id
        let untouched = makeServer("other")
        for server in [gateway, redirected, behindGateway, untouched] {
            context.insert(server)
        }
        try context.save()

        let message = try importConfig("""
        Host prod.example
          HostName elsewhere.example
        Host office.example
          HostName other-gateway.example
        """, in: context)

        XCTAssertNil(redirected.passwordKeychainID)
        XCTAssertNil(behindGateway.passwordKeychainID, "Its jump host moved")
        XCTAssertEqual(untouched.passwordKeychainID, "other-password")
        let text = try XCTUnwrap(message)
        XCTAssertTrue(text.contains("prod") && text.contains("inner"), text)
        XCTAssertFalse(text.contains("other,") || text.contains(", other"), text)
    }

    func testImportThatKeepsTheRouteKeepsEveryPassword() throws {
        let context = try ArchiveImportFixture.makeContext()
        let server = makeServer("prod")
        context.insert(server)
        try context.save()

        XCTAssertNil(try importConfig("Host prod\n  HostName PROD.example\n  ServerAliveInterval 30\n", in: context))
        XCTAssertEqual(server.passwordKeychainID, "prod-password")
        XCTAssertNil(try importConfig("Host prod\n  HostName prod.example\n  User deploy\n", in: context))
        XCTAssertEqual(server.passwordKeychainID, "prod-password")
    }

    /// The entry with the server's name says the same before and after, but the address comes from
    /// the entry of the saved host.
    func testImportThatMovesOnlyTheSavedHostUnlinksThePassword() throws {
        let context = try ArchiveImportFixture.makeContext()
        let server = ServerProfile(
            name: "prod", hostname: "gw", username: "deploy", passwordKeychainID: "prod-password"
        )
        context.insert(server)
        try context.save()
        func config(gateway: String) -> String {
            "Host prod\n  HostName 10.0.0.1\nHost gw\n  HostName \(gateway)\n"
        }

        _ = try importConfig(config(gateway: "10.0.0.5"), in: context)
        server.passwordKeychainID = "prod-password"
        try context.save()
        let message = try importConfig(config(gateway: "elsewhere.example"), in: context)

        XCTAssertNil(server.passwordKeychainID)
        XCTAssertEqual(message?.contains("prod"), true)
    }

    func testImportThatTheSavedValuesOverruleKeepsThePassword() throws {
        let context = try ArchiveImportFixture.makeContext()
        let server = makeServer("prod")
        context.insert(server)
        try context.save()

        for config in ["Host *\n  User admin\n", "Host prod\n  HostName elsewhere.example\n"] {
            XCTAssertNil(try importConfig(config, in: context), config)
            XCTAssertEqual(server.passwordKeychainID, "prod-password", config)
        }
    }

    func testRejectedImportKeepsThePassword() throws {
        let context = try ArchiveImportFixture.makeContext()
        let server = makeServer("prod")
        context.insert(server)
        try context.save()

        XCTAssertThrowsError(try importConfig("Host prod\n  HostName elsewhere.example\n  Port none\n", in: context))
        XCTAssertEqual(server.passwordKeychainID, "prod-password")
        XCTAssertThrowsError(try ConfigStore.resolveHosts(storage: sshConfig.storage))
    }

    func testClearingTheConfigUnlinksThePasswordOfARedirectedServer() throws {
        let context = try ArchiveImportFixture.makeContext()
        _ = try importConfig("Host prod.example\n  HostName elsewhere.example\n", in: context)
        // Saved while the config was in force, so it belongs to elsewhere.example.
        let redirected = makeServer("prod")
        let untouched = makeServer("other")
        context.insert(redirected)
        context.insert(untouched)
        try context.save()

        XCTAssertEqual(try ConfigStore.clearConfig(in: context, storage: sshConfig.storage)?.contains("prod"), true)
        XCTAssertNil(redirected.passwordKeychainID)
        XCTAssertEqual(untouched.passwordKeychainID, "other-password")
        XCTAssertNil(ConfigStore.lastImportDate(storage: sshConfig.storage))
    }

    // MARK: Failed removal

    func testConfigThatCannotBeRemovedStaysInUseAndCanBeRemovedLater() throws {
        let context = try ArchiveImportFixture.makeContext()
        _ = try importConfig("Host prod.example\n  HostName elsewhere.example\n", in: context)
        let redirected = makeServer("prod")
        context.insert(redirected)
        try context.save()
        let description = try XCTUnwrap(ConfigStore.locationDescription(storage: sshConfig.storage))
        let model = SSHConfigHostsViewModel()
        model.hosts = try ConfigStore.resolveHosts(storage: sshConfig.storage)
        model.locationDescription = description
        model.hasConfig = true
        model.hasLoaded = true

        let allow = try refuseRemoval(in: sshConfig.storage.directory)
        model.clear(in: context, storage: sshConfig.storage)
        XCTAssertEqual(model.errorMessage, UserFacingMessage.config(ConfigStoreError.removalFailed))
        XCTAssertNil(model.changeMessage)
        XCTAssertEqual(model.listState, .loaded)
        XCTAssertEqual(model.locationDescription, description)
        XCTAssertEqual(ConfigStore.locationDescription(storage: sshConfig.storage), description)
        XCTAssertEqual(try ConfigStore.overview(storage: sshConfig.storage).hosts.map(\.hostName), ["elsewhere.example"])
        XCTAssertEqual(redirected.passwordKeychainID, "prod-password", "The route has not changed")

        try allow()
        model.errorMessage = nil
        model.clear(in: context, storage: sshConfig.storage)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.hasConfig)
        XCTAssertNil(model.locationDescription)
        XCTAssertNil(ConfigStore.locationDescription(storage: sshConfig.storage))
        XCTAssertThrowsError(try ConfigStore.overview(storage: sshConfig.storage))
        XCTAssertNil(redirected.passwordKeychainID)
    }

    func testConfigIsClearedOnceItsFileIsGoneWhateverElseIsLeftInTheFolder() throws {
        let context = try ArchiveImportFixture.makeContext()
        _ = try importConfig("Host prod\n", in: context)
        let stuck = sshConfig.storage.directory.appendingPathComponent("stuck", isDirectory: true)
        try FileManager.default.createDirectory(at: stuck, withIntermediateDirectories: true)
        try Data().write(to: stuck.appendingPathComponent("file"))
        let allow = try refuseRemoval(in: stuck)

        XCTAssertNil(try ConfigStore.clearConfig(in: context, storage: sshConfig.storage))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stuck.path))
        XCTAssertNil(ConfigStore.locationDescription(storage: sshConfig.storage))
        XCTAssertThrowsError(try ConfigStore.overview(storage: sshConfig.storage)) { error in
            guard case ConfigStoreError.missingBookmark = error else { return XCTFail("\(error)") }
        }
        try allow()
        XCTAssertNil(try ConfigStore.clearConfig(in: context, storage: sshConfig.storage), "Without an import there is nothing to report")
    }

    func testBookmarkOfAnEarlierVersionIsClearedToo() throws {
        let context = try ArchiveImportFixture.makeContext()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try "Host old\n".write(to: url, atomically: true, encoding: .utf8)
        sshConfig.storage.defaults.set(try url.bookmarkData(), forKey: "settings.sshConfigBookmark")
        XCTAssertEqual(try ConfigStore.overview(storage: sshConfig.storage).hosts.map(\.hostAlias), ["old"])

        XCTAssertNil(try ConfigStore.clearConfig(in: context, storage: sshConfig.storage))
        XCTAssertNil(ConfigStore.locationDescription(storage: sshConfig.storage))
        XCTAssertThrowsError(try ConfigStore.overview(storage: sshConfig.storage))
    }

    /// The SSH Config screen offers to clear only a config that has a description.
    func testConfigInUseAlwaysHasADescription() throws {
        _ = try importConfig("Host prod\n", in: ArchiveImportFixture.makeContext())
        sshConfig.storage.defaults.removeObject(forKey: "settings.sshConfigImportedDescription")
        XCTAssertNotNil(ConfigStore.locationDescription(storage: sshConfig.storage))
    }

    // MARK: Jump hosts

    func testTokensOfAJumpHostAreFilledInForItsTarget() throws {
        let resolver = try SSHConfigLoader().load(
            expandedContents: "Host db\n  HostName db.example\n  ProxyJump %r@gate-%n:%p,%h.gate,%x.gate\n"
        )
        let config = resolveConfig(name: "", hostname: "db", port: 2200, username: "ops") {
            resolver.resolve(host: $0)
        }
        XCTAssertEqual(config?.proxyJump, ["ops@gate-db:2200", "db.example.gate", "%x.gate"])
    }

    // MARK: Notices

    func testImportNamesWhatTermexDoesNotUse() throws {
        let context = try ArchiveImportFixture.makeContext()
        let message = try XCTUnwrap(try importConfig("""
        Include ~/.ssh/config.d/*
        Host tunnel
          ProxyCommand tunnel-client %h
        Host strict
          HostKeyAlias strict-key
          LocalForward 8080 /tmp/app.sock
        Match user root
          Port 2222
        """, in: context))
        for part in ["~/.ssh/config.d/*", "Match", "ProxyCommand", "tunnel", "HostKeyAlias", "LocalForward 8080 /tmp/app.sock"] {
            XCTAssertTrue(message.contains(part), "\(part) is missing in: \(message)")
        }
        // The stored copy still knows, so the SSH Config screen can say it later.
        let stored = try ConfigStore.overview(storage: sshConfig.storage)
        XCTAssertEqual(stored.notices.joined(separator: "\n\n"), message)
    }

    func testPickedFolderBringsItsIncludedFiles() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let included = folder.appendingPathComponent("config.d", isDirectory: true)
        try FileManager.default.createDirectory(at: included, withIntermediateDirectories: true)
        try "Include ~/.ssh/config.d/*\n".write(
            to: folder.appendingPathComponent("config"), atomically: true, encoding: .utf8
        )
        try "Host work\n  HostName work.example\n".write(
            to: included.appendingPathComponent("work"), atomically: true, encoding: .utf8
        )

        XCTAssertNil(try ConfigStore.importConfig(
            from: folder, in: ArchiveImportFixture.makeContext(), storage: sshConfig.storage
        ))
        XCTAssertEqual(try ConfigStore.resolveHosts(storage: sshConfig.storage).map(\.hostName), ["work.example"])
    }

    // MARK: Jump host of an entry

    func testProxyJumpAliasFindsTheSavedServerItLeadsTo() {
        let gateway = ServerProfile(name: "Office gateway", hostname: "bastion.example.com", port: 2222, username: "ops")
        let decoy = ServerProfile(name: "Other", hostname: "bastion.example.com", port: 22, username: "root")
        let bastion = ResolvedHostConfig(hostAlias: "bastion", hostName: "Bastion.example.com", user: "ops", port: 2222)
        func resolve(_ token: String, _ servers: [ServerProfile]) -> UUID? {
            SSHConfigImportSupport.resolveJumpHostID(from: [token], availableServers: servers) {
                $0 == "bastion" ? bastion : nil
            }
        }

        XCTAssertEqual(resolve("bastion", [decoy, gateway]), gateway.id)
        XCTAssertEqual(resolve("root@bastion:22", [gateway, decoy]), decoy.id, "The token wins over the config")
        XCTAssertNil(resolve("bastion", [decoy]))
        // The name in the token is still compared when the config leads to no saved server.
        let named = ServerProfile(name: "bastion", hostname: "192.0.2.7", username: "ops")
        XCTAssertEqual(resolve("bastion", [decoy, named]), named.id)
    }

    // MARK: Export

    func testExportLeavesOutLocalProfilesAndKeepsAliasesUnique() {
        let local = ServerProfile(name: "This device", hostname: "", username: "")
        local.connectionTransport = .local
        let first = ServerProfile(name: "Web app", hostname: "one.example", username: "deploy")
        let second = ServerProfile(name: "web  app", hostname: "two.example", username: "deploy")
        let pattern = ServerProfile(name: "!prod* #1", hostname: "three.example", username: "")

        let lines = SSHConfigImportSupport.exportConfig(servers: [local, first, second, pattern])
            .components(separatedBy: "\n")
        let aliases = lines.filter { $0.hasPrefix("Host ") }.map { String($0.dropFirst("Host ".count)).lowercased() }
        XCTAssertEqual(Set(aliases), ["web-app", "web-app-2", "-prod-1"])
        XCTAssertEqual(aliases.count, 3)
        XCTAssertFalse(lines.contains { ["HostName", "User"].contains($0.trimmingCharacters(in: .whitespaces)) })
    }

    func testExportedIPv6AddressesAreReadBackUnchanged() throws {
        let jump = ServerProfile(name: "jump", hostname: "2001:db8::1", port: 2222, username: "ops")
        let server = ServerProfile(name: "db", hostname: "2001:db8::2", username: "deploy")
        server.jumpHostID = jump.id
        server.portForwards = [
            PortForwardConfig(type: .local, bindAddress: "::1", bindPort: 8080, targetAddress: "::1", targetPort: 5432),
            PortForwardConfig(type: .remote, bindAddress: "::", bindPort: 9090, targetAddress: "127.0.0.1", targetPort: 90),
            PortForwardConfig(type: .dynamic, bindAddress: "::1", bindPort: 1080)
        ]

        let text = SSHConfigImportSupport.exportConfig(servers: [server, jump])
        let host = try XCTUnwrap(try SSHConfigLoader().load(expandedContents: text).resolve(host: "db"))
        XCTAssertEqual(host.hostName, "2001:db8::2")
        XCTAssertEqual(host.proxyJump, ["ops@[2001:db8::1]:2222"])
        XCTAssertEqual(host.ignoredDirectives, [])
        XCTAssertEqual(
            SSHConfigImportSupport.portForwards(from: host).map(\.summary),
            server.portForwards.map(\.summary)
        )
    }

    private func makeServer(_ name: String) -> ServerProfile {
        ServerProfile(
            name: name, hostname: "\(name).example", username: "deploy", passwordKeychainID: "\(name)-password"
        )
    }

    /// Nothing in the folder can be removed until the returned function is called.
    private func refuseRemoval(in folder: URL) throws -> () throws -> Void {
        func setPermissions(_ value: Int) throws {
            try FileManager.default.setAttributes([.posixPermissions: value], ofItemAtPath: folder.path)
        }
        try setPermissions(0o500)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        return { try setPermissions(0o700) }
    }

    private func importConfig(_ text: String, in context: ModelContext) throws -> String? {
        try ConfigStore.importConfig(from: sshConfig.writeSource(text), in: context, storage: sshConfig.storage)
    }
}
