import Crypto
import Foundation
import NIOCore
@preconcurrency import NIOSSH
@testable import SSHCore
import XCTest

/// Whole connections of `SSHClient` to loopback servers, direct and through a
/// jump host, with the real handshake on both sides.
final class SSHClientRouteTests: XCTestCase {
    private let password = SSHAuthentication.password(LoopbackSSHServer.password)
    private let timeouts = SSHConnectionTimeouts(transportConnect: 5, interactiveHandshake: 5, shellChannelOpen: 5)

    private func makeClient(_ validator: SSHHostKeyValidating?) async -> SSHClient {
        let client = SSHClient()
        await client.setHostKeyValidator(validator)
        return client
    }

    private func end(_ client: SSHClient, _ servers: LoopbackSSHServer...) async throws {
        try await client.shutdown()
        for server in servers {
            try await server.stop()
        }
    }

    /// The error of a shell that must not open, or nil when it did.
    private func failedOpen(
        _ client: SSHClient,
        _ target: LoopbackSSHServer,
        auth: SSHAuthentication? = nil,
        hops: [SSHProxyHop] = []
    ) async -> Error? {
        do {
            let shell = try await client.openShell(on: target.host, auth: auth ?? password, proxyHops: hops, timeouts: timeouts)
            await shell.close()
            return nil
        } catch {
            return error
        }
    }

    // MARK: Host keys

    func testAWrongKeyOfTheJumpHostStopsTheConnection() async throws {
        let jump = try await LoopbackSSHServer.start()
        let target = try await LoopbackSSHServer.start()
        var keys = PinnedHostKeys(jump, target)
        keys.expect(keyOf: target, from: jump)
        let client = await makeClient(keys)

        let error = await failedOpen(client, target, hops: [jump.hop])

        XCTAssertTrue(error is WrongHostKey, "\(String(describing: error))")
        XCTAssertEqual(jump.loginAttempts, 0, "no credentials may go to a jump host with the wrong key")
        XCTAssertEqual(target.connections, 0)
        try await end(client, jump, target)
    }

    func testAWrongKeyOfTheTargetBehindAJumpHostStopsTheConnection() async throws {
        let jump = try await LoopbackSSHServer.start()
        let target = try await LoopbackSSHServer.start()
        var keys = PinnedHostKeys(jump, target)
        keys.expect(keyOf: jump, from: target)
        let client = await makeClient(keys)

        let error = await failedOpen(client, target, hops: [jump.hop])

        XCTAssertTrue(error is WrongHostKey, "\(String(describing: error))")
        XCTAssertEqual(jump.loginAttempts, 1)
        XCTAssertEqual(target.connections, 1)
        XCTAssertEqual(target.loginAttempts, 0, "no credentials may go to a target with the wrong key")
        try await end(client, jump, target)
    }

    func testWithoutAValidatorNoCredentialsAreSent() async throws {
        let server = try await LoopbackSSHServer.start()
        let client = await makeClient(nil)

        let error = await failedOpen(client, server)

        guard case .hostKeyValidationUnavailable? = error as? SSHCoreError else {
            return XCTFail("\(String(describing: error))")
        }
        XCTAssertEqual(server.loginAttempts, 0)
        try await end(client, server)
    }

    func testTheCheckLearnsTheWayToTheHost() async throws {
        let jump = try await LoopbackSSHServer.start()
        let target = try await LoopbackSSHServer.start()
        let checks = RecordedChecks()
        let client = await makeClient(checks)

        let shell = try await client.openShell(on: target.host, auth: password, proxyHops: [jump.hop], timeouts: timeouts)

        XCTAssertEqual(checks.all.map(\.host.port), [jump.port, target.port])
        XCTAssertEqual(checks.all.map(\.jumpHosts), [[], [jump.host]])
        await shell.close()
        try await end(client, jump, target)
    }

    /// Both servers have a key of each type. Asked for another type than the
    /// trusted one, they would look like servers with a changed key.
    func testAServerIsAskedForTheKeyTypeThatIsTrusted() async throws {
        let jump = try await LoopbackSSHServer.start(otherHostKeys: [NIOSSHPrivateKey(p256Key: P256.Signing.PrivateKey())])
        let target = try await LoopbackSSHServer.start(otherHostKeys: [NIOSSHPrivateKey(p256Key: P256.Signing.PrivateKey())])
        let trusted: [([String], String)] = [([], "ssh-ed25519"), (["ecdsa-sha2-nistp256"], "ecdsa-sha2-nistp256")]
        for (types, expected) in trusted {
            let checks = RecordedChecks(trustedKeyTypes: types)
            let client = await makeClient(checks)

            let shell = try await client.openShell(on: target.host, auth: password, proxyHops: [jump.hop], timeouts: timeouts)

            XCTAssertEqual(checks.all.map(\.keyType), [expected, expected])
            await shell.close()
            try await client.shutdown()
        }
        try await jump.stop()
        try await target.stop()
    }

    // MARK: Withdrawn trust

    func testARetiredServerIsCheckedAgainWhileItsOpenSessionGoesOn() async throws {
        let jump = try await LoopbackSSHServer.start()
        let target = try await LoopbackSSHServer.start()
        let checks = RecordedChecks()
        let client = await makeClient(checks)
        let first = try await client.openShell(on: target.host, auth: password, proxyHops: [jump.hop], timeouts: timeouts)

        // Another server changes nothing.
        await client.retireConnections(hostname: "192.0.2.1", port: jump.port)
        let shared = try await client.openShell(on: target.host, auth: password, proxyHops: [jump.hop], timeouts: timeouts)
        XCTAssertEqual(checks.all.count, 2)

        await client.retireConnections(hostname: "127.0.0.1", port: jump.port)
        let second = try await client.openShell(on: target.host, auth: password, proxyHops: [jump.hop], timeouts: timeouts)

        XCTAssertEqual(checks.all.map(\.host.port), [jump.port, target.port, jump.port, target.port])
        XCTAssertNil(first.end, "an open session keeps its connection")
        for shell in [first, shared, second] {
            await shell.close()
        }
        try await end(client, jump, target)
    }

    // MARK: Channels that the server opens

    func testTheClientRefusesChannelsThatOnlyAClientOpens() async throws {
        let server = try await LoopbackSSHServer.start()
        let client = await makeClient(PinnedHostKeys(server))
        let shell = try await client.openShell(on: server.host, auth: password, timeouts: timeouts)
        let address = try SocketAddress(ipAddress: "127.0.0.1", port: 1)

        let types: [SSHChannelType] = [
            .session,
            .directTCPIP(.init(targetHost: "127.0.0.1", targetPort: 1, originatorAddress: address)),
        ]
        for type in types {
            do {
                _ = try await server.openChannelToClient(type)
                XCTFail("\(type) must be refused")
            } catch {
                XCTAssertEqual((error as? NIOSSHError)?.type, .channelSetupRejected, "\(error)")
            }
        }

        XCTAssertNil(shell.end, "a refused channel does not end the session")
        await shell.close()
        try await end(client, server)
    }

    // MARK: Demo mode

    func testNothingConnectsWhileConnectionsAreNotAllowed() async throws {
        let jump = try await LoopbackSSHServer.start()
        let target = try await LoopbackSSHServer.start()
        let client = await makeClient(PinnedHostKeys(jump, target))
        await client.setNetworkConnectionsAllowed(false)
        let forward = SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 0, targetHost: "127.0.0.1", targetPort: 1)
        let host = target.host
        let auth = password

        let routes: [[SSHProxyHop]] = [[], [jump.hop]]
        for hops in routes {
            let attempts: [(String, () async throws -> Void)] = [
                ("openShell", { _ = try await client.openShell(on: host, auth: auth, proxyHops: hops) }),
                ("openSFTP", { _ = try await client.openSFTP(on: host, auth: auth, proxyHops: hops) }),
                ("executeCommand", { _ = try await client.executeCommand("true", on: host, auth: auth, proxyHops: hops) }),
                ("startForward", { _ = try await client.startForward(on: host, auth: auth, forward: forward, proxyHops: hops) }),
            ]
            for (name, attempt) in attempts {
                do {
                    try await attempt()
                    XCTFail("\(name) must be refused")
                } catch SSHCoreError.connectionsDisabled {
                } catch {
                    XCTFail("\(name): \(error)")
                }
            }
        }
        XCTAssertEqual(jump.connections + target.connections, 0)
        try await end(client, jump, target)
    }

    // MARK: Which server failed

    func testARefusedLoginNamesTheJumpHost() async throws {
        let jump = try await LoopbackSSHServer.start()
        let target = try await LoopbackSSHServer.start()
        let client = await makeClient(PinnedHostKeys(jump, target))
        let hop = SSHProxyHop(host: jump.host, authentication: .password("old"))

        let error = await failedOpen(client, target, hops: [hop])

        let failure = try XCTUnwrap(error as? SSHConnectionFailure, "\(String(describing: error))")
        guard case .authenticationFailed = failure.reason else { return XCTFail("\(failure.reason)") }
        XCTAssertEqual(failure.jumpHost, SSHJumpHost(hostname: "127.0.0.1", port: jump.port, username: "u", index: 0))
        XCTAssertNil(failure.banner)
        XCTAssertEqual(target.connections, 0)
        try await end(client, jump, target)
    }

    func testARefusedLoginAtTheTargetBehindAJumpHostStaysThePlainError() async throws {
        let jump = try await LoopbackSSHServer.start()
        let target = try await LoopbackSSHServer.start()
        let client = await makeClient(PinnedHostKeys(jump, target))

        let error = await failedOpen(client, target, auth: .password("old"), hops: [jump.hop])

        guard case .authenticationFailed? = error as? SSHCoreError else {
            return XCTFail("\(String(describing: error))")
        }
        try await end(client, jump, target)
    }

    // MARK: Banner

    func testTheBannerArrivesBeforeARefusalAndComesWithIt() async throws {
        let server = try await LoopbackSSHServer.start(banner: "Account \u{1B}[31mlocked\r\n")
        let client = await makeClient(PinnedHostKeys(server))
        let banners = ReceivedBanners()

        do {
            _ = try await client.openShell(
                on: server.host,
                auth: .password("old"),
                timeouts: timeouts,
                loginBanner: { banners.add($0) }
            )
            XCTFail("the login must be refused")
        } catch let failure as SSHConnectionFailure {
            guard case .authenticationFailed = failure.reason else { return XCTFail("\(failure.reason)") }
            XCTAssertNil(failure.jumpHost)
            XCTAssertEqual(failure.banner, "Account [31mlocked")
        }
        XCTAssertEqual(banners.all, [SSHLoginBanner(hostname: "127.0.0.1", port: server.port, text: "Account [31mlocked")])
        try await end(client, server)
    }

    func testTheBannerOfAJumpHostIsReportedToo() async throws {
        let jump = try await LoopbackSSHServer.start(banner: "Jump notice")
        let target = try await LoopbackSSHServer.start(banner: "Target notice")
        let client = await makeClient(PinnedHostKeys(jump, target))
        let banners = ReceivedBanners()

        let shell = try await client.openShell(
            on: target.host,
            auth: password,
            proxyHops: [jump.hop],
            timeouts: timeouts,
            loginBanner: { banners.add($0) }
        )

        XCTAssertEqual(banners.all.map(\.text), ["Jump notice", "Target notice"])
        XCTAssertEqual(banners.all.map(\.port), [jump.port, target.port])
        XCTAssertEqual(shell.bannerMessage, "Target notice")
        await shell.close()
        try await end(client, jump, target)
    }

    func testAShellThatJoinsAnSFTPLoginGetsItsBannerOnce() async throws {
        let server = try await LoopbackSSHServer.start(banner: "Notice")
        let keys = HeldHostKeys()
        let client = await makeClient(keys)
        let auth = password
        let timeouts = timeouts
        let key = ConnectionKey(host: server.host, auth: auth, proxyHops: [], forwardAgent: false, agentProvider: nil)

        // The server has no SFTP, but that shows only after the login.
        let sftp = Task { _ = try await client.openSFTP(on: server.host, auth: auth, timeouts: timeouts) }
        let started = try await waitUntil { keys.isAsked }
        XCTAssertTrue(started)
        let banners = ReceivedBanners()
        let joining = Task {
            try await client.openShell(on: server.host, auth: auth, timeouts: timeouts, loginBanner: { banners.add($0) })
        }
        let joined = try await waitUntil { await client.connectWaiterCount(for: key) == 2 }
        XCTAssertTrue(joined)
        keys.accept()

        let shell = try await joining.value
        XCTAssertEqual(banners.all.map(\.text), ["Notice"])
        XCTAssertEqual(server.connections, 1)
        _ = await sftp.result
        await shell.close()
        try await end(client, server)
    }

    func testTheBannerReachesTheOtherShellAfterTheFirstOneWasCancelled() async throws {
        let server = try await LoopbackSSHServer.start(banner: "Notice")
        let keys = HeldHostKeys()
        let client = await makeClient(keys)
        let auth = password
        let timeouts = timeouts
        let key = ConnectionKey(host: server.host, auth: auth, proxyHops: [], forwardAgent: false, agentProvider: nil)
        let cancelled = ReceivedBanners()
        let banners = ReceivedBanners()

        let first = Task {
            try await client.openShell(on: server.host, auth: auth, timeouts: timeouts, loginBanner: { cancelled.add($0) })
        }
        let started = try await waitUntil { keys.isAsked }
        XCTAssertTrue(started)
        let second = Task {
            try await client.openShell(on: server.host, auth: auth, timeouts: timeouts, loginBanner: { banners.add($0) })
        }
        let joined = try await waitUntil { await client.connectWaiterCount(for: key) == 2 }
        XCTAssertTrue(joined)
        first.cancel()
        _ = await first.result
        keys.accept()

        let shell = try await second.value
        XCTAssertEqual(banners.all.map(\.text), ["Notice"])
        XCTAssertEqual(cancelled.all, [], "a cancelled shell has no use for the banner")
        XCTAssertEqual(server.connections, 1)
        await shell.close()
        try await end(client, server)
    }

    func testFurtherBannersAreAddedUpToALimit() {
        let box = AuthPromiseBox()
        box.addBanner("one")
        box.addBanner("two\n")
        box.addBanner("three")
        XCTAssertEqual(box.bannerMessage, "one\ntwo\nthree")
        box.addBanner(String(repeating: "x", count: AuthPromiseBox.maximumBannerLength))
        XCTAssertEqual(box.bannerMessage, "one\ntwo\nthree")
    }

    // MARK: Credentials in the pool

    func testAnotherPasswordIsTriedEvenWhileASessionIsOpen() async throws {
        let server = try await LoopbackSSHServer.start()
        let client = await makeClient(PinnedHostKeys(server))
        let first = try await client.openShell(on: server.host, auth: password, timeouts: timeouts)

        let error = await failedOpen(client, server, auth: .password("wrong"))
        guard case .authenticationFailed? = error as? SSHCoreError else {
            return XCTFail("a wrong password must not pass on the login of another session: \(String(describing: error))")
        }
        XCTAssertNil(first.end, "the open session must not notice")

        // The same credentials still share one connection.
        let second = try await client.openShell(on: server.host, auth: password, timeouts: timeouts)
        XCTAssertEqual(server.connections, 2)
        await second.close()
        await first.close()
        try await end(client, server)
    }

    func testThePoolKeyTellsCredentialsApart() {
        let host = SSHHost(hostname: "pool.example", port: 22, username: "u")
        func key(_ auth: SSHAuthentication, hop: SSHAuthentication = .none) -> ConnectionKey {
            let hops = [SSHProxyHop(host: host, authentication: hop)]
            return ConnectionKey(host: host, auth: auth, proxyHops: hops, forwardAgent: false, agentProvider: nil)
        }
        let material = SSHKeyMaterial(keyData: Data("key".utf8), passphrase: "a")
        let otherPassphrase = SSHKeyMaterial(keyData: Data("key".utf8), passphrase: "b")

        XCTAssertEqual(key(.password("a")), key(.password("a")))
        XCTAssertNotEqual(key(.password("a")), key(.password("b")))
        XCTAssertNotEqual(key(.password("a")), key(.none))
        XCTAssertNotEqual(key(.none, hop: .password("a")), key(.none, hop: .password("b")))
        XCTAssertNotEqual(key(.password("a"), hop: .none), key(.none, hop: .password("a")))
        XCTAssertEqual(key(.keys([material])), key(.keys([material])))
        XCTAssertNotEqual(key(.keys([material])), key(.keys([otherPassphrase])))
        XCTAssertNotEqual(key(.keys([material])), key(.keysThenPassword(keys: [material], password: "a")))
        XCTAssertFalse("\(key(.password("open-sesame")))".contains("open-sesame"))
    }

    func testTheDNSCheckNeedsAConnectionOfItsOwn() {
        func key(sshfpCheck: Bool) -> ConnectionKey {
            let host = SSHHost(hostname: "pool.example", port: 22, username: "u", sshfpCheck: sshfpCheck)
            return ConnectionKey(host: host, auth: .none, proxyHops: [], forwardAgent: false, agentProvider: nil)
        }
        XCTAssertEqual(key(sshfpCheck: true), key(sshfpCheck: true))
        XCTAssertNotEqual(key(sshfpCheck: true), key(sshfpCheck: false))
    }

    // MARK: Commands

    func testACommandThatTakesTooLongIsNotStartedAgain() async throws {
        let server = try await LoopbackSSHServer.start()
        let client = await makeClient(PinnedHostKeys(server))

        do {
            _ = try await client.executeCommand("sleep 100", on: server.host, auth: password, timeouts: timeouts, timeout: 0.3)
            XCTFail("the command must time out")
        } catch SSHCoreError.timeout {
        }

        XCTAssertEqual(server.commands, ["sleep 100"])
        try await end(client, server)
    }

    func testACommandReturnsItsOutputAndStatus() async throws {
        let server = try await LoopbackSSHServer.start(reply: .exit(status: 3, output: "done"))
        let client = await makeClient(PinnedHostKeys(server))

        let result = try await client.executeCommand("work", on: server.host, auth: password, timeouts: timeouts)

        XCTAssertEqual(result, SSHExecResult(stdout: Data("done".utf8), stderr: Data(), exitStatus: 3))
        try await end(client, server)
    }

    // MARK: End of a shell

    func testAShellThatExitsReportsItsStatusBeforeTheOutputEnds() async throws {
        let server = try await LoopbackSSHServer.start(reply: .exit(status: 3, output: "bye"))
        let client = await makeClient(PinnedHostKeys(server))

        let shell = try await client.openShell(on: server.host, auth: password, timeouts: timeouts, command: "attach")
        var output: [UInt8] = []
        for await chunk in shell.output {
            output += chunk
        }

        XCTAssertEqual(shell.end, .exited(status: 3))
        XCTAssertEqual(String(decoding: output, as: UTF8.self), "bye")
        XCTAssertEqual(server.commands, ["attach"])
        try await end(client, server)
    }

    func testAShellReportsASignalAndACloseWithoutStatus() async throws {
        let cases: [(LoopbackSSHServer.Reply, SSHShellEnd)] = [
            (.signal("TERM"), .signalled("TERM")),
            (.closeWithoutStatus, .exited(status: -1)),
        ]
        for (reply, expected) in cases {
            let server = try await LoopbackSSHServer.start(reply: reply)
            let client = await makeClient(PinnedHostKeys(server))
            let shell = try await client.openShell(on: server.host, auth: password, timeouts: timeouts)

            let ended = try await waitUntil { shell.end != nil }
            XCTAssertTrue(ended)
            XCTAssertEqual(shell.end, expected)
            try await end(client, server)
        }
    }

    func testALostConnectionAndALocalCloseAreToldApart() async throws {
        let server = try await LoopbackSSHServer.start()
        let client = await makeClient(PinnedHostKeys(server))
        let closed = try await client.openShell(on: server.host, auth: password, timeouts: timeouts)
        let lost = try await client.openShell(on: server.host, auth: password, timeouts: timeouts)

        XCTAssertNil(lost.end)
        await closed.close()
        XCTAssertEqual(closed.end, .closedLocally)
        try await server.stop()

        let ended = try await waitUntil { lost.end != nil }
        XCTAssertTrue(ended)
        XCTAssertEqual(lost.end, .connectionLost)
        XCTAssertEqual(closed.end, .closedLocally)
        try await client.shutdown()
    }

    // MARK: Dead path behind a jump host

    func testADeadPathThroughAJumpHostEndsTheSessionAtOnce() async throws {
        let jump = try await LoopbackSSHServer.start()
        let target = try await LoopbackSSHServer.start()
        let client = SSHClient(
            reconnectBackoff: .default,
            reconnectSleep: { try await Task.sleep(nanoseconds: UInt64(max($0, 0) * 1_000_000_000)) },
            reconnectRandomFraction: { Double.random(in: -1...1) },
            livenessProbe: { await $0.checkLiveness(on: $1, deadline: 1.5) }
        )
        await client.setHostKeyValidator(PinnedHostKeys(jump, target))
        let auth = password
        let shell = try await client.openShell(on: target.host, auth: auth, proxyHops: [jump.hop], timeouts: timeouts)
        let key = ConnectionKey(host: target.host, auth: auth, proxyHops: [jump.hop], forwardAgent: false, agentProvider: nil)
        let connection = try await client.pooledConnection(for: key, keepAliveInterval: nil) { throw SSHCoreError.connectionLost }

        jump.goSilent()
        let alive = await shell.checkConnectionLiveness()

        XCTAssertFalse(alive)
        XCTAssertFalse(connection.isActive, "a reconnect must not get the dead connection again")
        let ended = try await waitUntil(seconds: 2) { shell.end != nil }
        XCTAssertTrue(ended, "the session must not wait for an answer from the jump host")
        XCTAssertEqual(shell.end, .connectionLost)
        try await end(client, jump, target)
    }

    // MARK: Ports

    func testImpossiblePortsAreRefusedBeforeAnythingConnects() async throws {
        let jump = try await LoopbackSSHServer.start()
        let client = await makeClient(PinnedHostKeys(jump))
        for port in [-1, 0, 65_536, 70_000] {
            let target = SSHHost(hostname: "127.0.0.1", port: port, username: "u")
            let routes: [[SSHProxyHop]] = [[], [jump.hop]]
            for hops in routes {
                do {
                    _ = try await client.openShell(on: target, auth: password, proxyHops: hops, timeouts: timeouts)
                    XCTFail("port \(port) must be refused")
                } catch {
                    XCTAssertEqual(error as? SSHInvalidPortError, SSHInvalidPortError(port: port))
                }
            }
            do {
                let hop = SSHProxyHop(host: target, authentication: .none)
                _ = try await client.openShell(on: jump.host, auth: password, proxyHops: [hop], timeouts: timeouts)
                XCTFail("jump host port \(port) must be refused")
            } catch {
                XCTAssertEqual(error as? SSHInvalidPortError, SSHInvalidPortError(port: port))
            }
        }
        XCTAssertEqual(jump.connections, 0)
        try await end(client, jump)
    }

    func testAForwardToAnImpossiblePortFailsInsteadOfCrashing() async throws {
        let server = try await LoopbackSSHServer.start()
        let client = await makeClient(PinnedHostKeys(server))
        let auth = password
        let shell = try await client.openShell(on: server.host, auth: auth, timeouts: timeouts)
        let key = ConnectionKey(host: server.host, auth: auth, proxyHops: [], forwardAgent: false, agentProvider: nil)
        let connection = try await client.pooledConnection(for: key, keepAliveInterval: nil) { throw SSHCoreError.connectionLost }

        do {
            _ = try await connection.openDirectTCPIPChannel(
                targetHost: "127.0.0.1",
                targetPort: 70_000,
                originatorAddress: nil
            ).get()
            XCTFail("the channel must be refused")
        } catch {
            XCTAssertEqual(error as? SSHInvalidPortError, SSHInvalidPortError(port: 70_000))
        }
        do {
            let forward = SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 0, targetHost: "127.0.0.1", targetPort: 70_000)
            _ = try await client.startForward(on: server.host, auth: auth, forward: forward)
            XCTFail("the forward must be refused")
        } catch {
            XCTAssertEqual(error as? SSHInvalidPortError, SSHInvalidPortError(port: 70_000))
        }
        await shell.close()
        try await end(client, server)
    }
}

/// Trusts every server and writes down what it was asked.
private final class RecordedChecks: SSHHostKeyValidating, @unchecked Sendable {
    struct Check {
        let host: SSHHost
        let jumpHosts: [SSHHost]
        let keyType: String
    }

    private let lock = NSLock()
    private let trusted: [String]
    private var checks: [Check] = []
    var all: [Check] { lock.withLock { checks } }

    init(trustedKeyTypes: [String] = []) { trusted = trustedKeyTypes }

    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        XCTFail("the way to the host is missing")
    }

    func validate(host: SSHHost, jumpHosts: [SSHHost], key: NIOSSHPublicKey) async throws {
        let keyType = String(String(openSSHPublicKey: key).prefix { $0 != " " })
        lock.withLock { checks.append(Check(host: host, jumpHosts: jumpHosts, keyType: keyType)) }
    }

    func trustedKeyTypes(for host: SSHHost) async -> [String] { trusted }
}

/// Trusts every server, but answers only after `accept`.
private final class HeldHostKeys: SSHHostKeyValidating, @unchecked Sendable {
    private let lock = NSLock()
    private var asked = false
    private var accepted = false
    var isAsked: Bool { lock.withLock { asked } }

    func accept() { lock.withLock { accepted = true } }

    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        lock.withLock { asked = true }
        guard try await waitUntil(seconds: 10, { self.lock.withLock { self.accepted } }) else { throw WrongHostKey() }
    }
}
