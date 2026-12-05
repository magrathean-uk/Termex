import Foundation
import AgentKit
@preconcurrency import NIOSSH
@testable import SSHCore
import XCTest

final class LiveSSHClientIntegrationTests: XCTestCase {
    func testHybridKeyAuthAgainstConfiguredLiveHost() async throws {
        #if canImport(CryptoKit) && compiler(>=6.2)
        guard #available(macOS 26, iOS 26, *) else { throw XCTSkip("ML-KEM unavailable") }
        let env = ProcessInfo.processInfo.environment
        guard let username = env["TERMEX_HYBRID_USER"], let port = env["TERMEX_HYBRID_PORT"].flatMap(Int.init),
              let keyPath = env["TERMEX_HYBRID_KEY"] else { throw XCTSkip("Hybrid fixture not configured") }
        let client = SSHClient()
        if env["TERMEX_HYBRID_DEFAULT"] != "1" {
            await client.selectHybridKeyExchangeForTesting()
        }
        await client.setHostKeyValidator(AcceptAllHostKeyValidator())
        addTeardownBlock { try? await client.shutdown() }
        let session = try await client.openShell(on: SSHHost(hostname: "127.0.0.1", port: port, username: username),
            auth: .keys([SSHKeyMaterial(keyData: try Data(contentsOf: URL(fileURLWithPath: keyPath)))]))
        addTeardownBlock { await session.close() }
        try await session.send("printf TERMEX_HYBRID_READY\\n\n")
        var iterator = session.output.makeAsyncIterator()
        while let chunk = await iterator.next() {
            if String(decoding: chunk, as: UTF8.self).contains("TERMEX_HYBRID_READY") { return }
        }
        XCTFail("Hybrid shell closed before readiness marker")
        #else
        throw XCTSkip("CryptoKit unavailable")
        #endif
    }

    func testKeyAuthAgainstConfiguredLiveHost() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["TERMEX_UI_TEST_LIVE_HOST"],
              let username = env["TERMEX_UI_TEST_LIVE_USERNAME"],
              let keyText = env["TERMEX_UI_TEST_KEY_TEXT"]
        else {
            throw XCTSkip("Set TERMEX_UI_TEST_LIVE_HOST, TERMEX_UI_TEST_LIVE_USERNAME, and TERMEX_UI_TEST_KEY_TEXT.")
        }

        let port = Int(env["TERMEX_UI_TEST_LIVE_PORT"] ?? "22") ?? 22
        let client = SSHClient()
        await client.setHostKeyValidator(AcceptAllHostKeyValidator())
        addTeardownBlock {
            try? await client.shutdown()
        }

        let session = try await client.openShell(
            on: SSHHost(hostname: host, port: port, username: username),
            auth: .keys([SSHKeyMaterial(keyData: Data(keyText.utf8))]),
            timeouts: SSHConnectionTimeouts(
                transportConnect: 15,
                interactiveHandshake: 30,
                shellChannelOpen: 15
            )
        )
        addTeardownBlock {
            await session.close()
        }

        try await session.send("printf TERMEX_READY\\n\n")

        var iterator = session.output.makeAsyncIterator()
        let deadline = Date().addingTimeInterval(10)
        var output = ""
        while Date() < deadline {
            guard let chunk = await iterator.next() else { break }
            output += String(decoding: chunk, as: UTF8.self)
            if output.contains("TERMEX_READY") {
                return
            }
        }

        XCTFail("Shell opened but did not echo readiness marker. Output: \(output)")
    }

    func testProxyJumpKeyAuthAgainstConfiguredLiveHost() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let targetHost = env["TERMEX_UI_TEST_JUMP_TARGET_HOST"],
              let targetUsername = env["TERMEX_UI_TEST_LIVE_USERNAME"],
              let jumpHost = env["TERMEX_UI_TEST_JUMP_HOST"],
              let jumpUsername = env["TERMEX_UI_TEST_JUMP_USERNAME"],
              let keyText = env["TERMEX_UI_TEST_KEY_TEXT"]
        else {
            throw XCTSkip("Set TERMEX_UI_TEST_JUMP_* and TERMEX_UI_TEST_KEY_TEXT.")
        }

        let targetPort = Int(env["TERMEX_UI_TEST_JUMP_TARGET_PORT"] ?? "22") ?? 22
        let jumpPort = Int(env["TERMEX_UI_TEST_JUMP_PORT"] ?? "22") ?? 22
        let keyAuth = SSHAuthentication.keys([SSHKeyMaterial(keyData: Data(keyText.utf8))])
        let client = SSHClient()
        await client.setHostKeyValidator(AcceptAllHostKeyValidator())
        addTeardownBlock {
            try? await client.shutdown()
        }

        let session = try await client.openShell(
            on: SSHHost(hostname: targetHost, port: targetPort, username: targetUsername),
            auth: keyAuth,
            proxyHops: [
                SSHProxyHop(
                    host: SSHHost(hostname: jumpHost, port: jumpPort, username: jumpUsername),
                    authentication: keyAuth
                )
            ],
            timeouts: SSHConnectionTimeouts(
                transportConnect: 15,
                interactiveHandshake: 30,
                shellChannelOpen: 15
            )
        )
        addTeardownBlock {
            await session.close()
        }

        try await session.send("printf TERMEX_PROXY_READY\\n\n")

        var iterator = session.output.makeAsyncIterator()
        let deadline = Date().addingTimeInterval(10)
        var output = ""
        while Date() < deadline {
            guard let chunk = await iterator.next() else { break }
            output += String(decoding: chunk, as: UTF8.self)
            if output.contains("TERMEX_PROXY_READY") {
                return
            }
        }

        XCTFail("Proxy shell opened but did not echo readiness marker. Output: \(output)")
    }
}

private struct AcceptAllHostKeyValidator: SSHHostKeyValidating {
    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        _ = host
        _ = key
    }
}

// This suite is required by scripts/check_ssh_peer.sh. It uses two independent
// OpenSSH daemons with keys created solely for the current test run.
final class DisposableOpenSSHPeerTests: XCTestCase {
    private struct Fixture {
        let target: SSHHost
        let jump: SSHHost
        let auth: SSHAuthentication
        let hostKeys: [Int: String]
        let agentKey: Data
        let agentLine: String

        init() throws {
            let env = ProcessInfo.processInfo.environment
            guard let targetPort = env["TERMEX_PEER_TARGET_PORT"].flatMap(Int.init),
                  let jumpPort = env["TERMEX_PEER_JUMP_PORT"].flatMap(Int.init),
                  let username = env["TERMEX_PEER_USER"],
                  let directory = env["TERMEX_PEER_DIRECTORY"] else {
                if env["TERMEX_PEER_REQUIRED"] == "1" {
                    throw FixtureError.missing
                }
                throw XCTSkip("Disposable OpenSSH fixture not configured")
            }
            let root = URL(fileURLWithPath: directory, isDirectory: true)
            target = SSHHost(hostname: "127.0.0.1", port: targetPort, username: username)
            jump = SSHHost(hostname: "127.0.0.1", port: jumpPort, username: username)
            auth = .keys([SSHKeyMaterial(keyData: try Data(contentsOf: root.appendingPathComponent("client")))])
            let targetKey = try String(contentsOf: root.appendingPathComponent("target.pub"), encoding: .utf8)
            let jumpKey = try String(contentsOf: root.appendingPathComponent("jump.pub"), encoding: .utf8)
            hostKeys = [targetPort: targetKey, jumpPort: jumpKey]
            let line = try String(contentsOf: root.appendingPathComponent("agent.pub"), encoding: .utf8)
            let parts = line.split(separator: " ")
            guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else {
                throw FixtureError.missing
            }
            agentKey = blob
            agentLine = "\(parts[0]) \(parts[1])"
        }
    }

    func testDirectAndJumpAuthenticationAndAgentForwarding() async throws {
        let fixture = try Fixture()
        let client = SSHClient()
        await client.setHostKeyValidator(PinnedFixtureKeys(keys: fixture.hostKeys))
        addTeardownBlock { try? await client.shutdown() }
        let marker = UUID().uuidString
        let direct = try await client.executeCommand("printf '%s' '\(marker)'", on: fixture.target, auth: fixture.auth)
        XCTAssertEqual(direct.exitStatus, 0)
        XCTAssertEqual(String(decoding: direct.stdout, as: UTF8.self), marker)

        let hops = [SSHProxyHop(host: fixture.jump, authentication: fixture.auth)]
        let jump = try await client.executeCommand("printf '%s' '\(marker)'", on: fixture.target, auth: fixture.auth, proxyHops: hops)
        XCTAssertEqual(jump.exitStatus, 0)
        XCTAssertEqual(String(decoding: jump.stdout, as: UTF8.self), marker)

        let provider = FixtureAgent(key: fixture.agentKey)
        let enabled = try await client.executeCommand("/usr/bin/ssh-add -L", on: fixture.target, auth: fixture.auth, proxyHops: hops, forwardAgent: true, agentProvider: provider)
        XCTAssertEqual(enabled.exitStatus, 0, String(decoding: enabled.stderr, as: UTF8.self))
        let identities = String(decoding: enabled.stdout, as: UTF8.self).split(whereSeparator: \.isNewline)
        XCTAssertEqual(identities.count, 1)
        XCTAssertTrue(identities.first?.hasPrefix(fixture.agentLine) == true)

        let disabled = try await client.executeCommand("test -z \"${SSH_AUTH_SOCK:-}\"", on: fixture.target, auth: fixture.auth, proxyHops: hops, forwardAgent: false, agentProvider: provider)
        XCTAssertEqual(disabled.exitStatus, 0, String(decoding: disabled.stderr, as: UTF8.self))
    }

    func testHeldOpenSSHShellSurvivesInjectedChildOpenTimeout() async throws {
        let fixture = try Fixture()
        let delay = FixtureShellDelay()
        let client = SSHClient(
            reconnectBackoff: .default,
            reconnectSleep: { _ in },
            reconnectRandomFraction: { 0 },
            beforeShellOpen: { try await delay.waitIfArmed() }
        )
        await client.setHostKeyValidator(PinnedFixtureKeys(keys: fixture.hostKeys))
        addTeardownBlock { try? await client.shutdown() }
        let shell = try await client.openShell(on: fixture.target, auth: fixture.auth)
        let output = FixtureShellOutput()
        let reader = Task {
            for await chunk in shell.output {
                await output.append(chunk)
            }
        }
        addTeardownBlock {
            reader.cancel()
            await shell.close()
        }
        let token = UUID().uuidString
        try await shell.send("printf '%s%s\\n' 'TERMEX_' '\(token)_FIRST'\n")
        let firstMarker = await output.waitFor("TERMEX_\(token)_FIRST")
        XCTAssertTrue(firstMarker)

        await delay.arm()
        let attempts = FixtureProgress()
        do {
            _ = try await client.openShell(
                on: fixture.target, auth: fixture.auth,
                timeouts: SSHConnectionTimeouts(transportConnect: 15, interactiveHandshake: 30, shellChannelOpen: 0.3),
                progress: { attempts.record($0) }
            )
            XCTFail("The injected child-open delay must time out")
        } catch SSHCoreError.timeout {
            // Both child-open attempts timed out while the real peer answered the probe.
        }
        XCTAssertEqual(attempts.transportConnects, 0, "The retry must reuse the held transport")
        XCTAssertEqual(attempts.shellOpens, 2, "Both child-open attempts must hit the injected delay")
        try await shell.send("printf '%s%s\\n' 'TERMEX_' '\(token)_SECOND'\n")
        let secondMarker = await output.waitFor("TERMEX_\(token)_SECOND")
        XCTAssertTrue(secondMarker)
    }

    func testChangedHostKeyIsRejected() async throws {
        let fixture = try Fixture()
        let client = SSHClient()
        // The target has a different independent host key from the jump peer.
        await client.setHostKeyValidator(PinnedFixtureKeys(keys: [fixture.target.port: fixture.hostKeys[fixture.jump.port]!]))
        addTeardownBlock { try? await client.shutdown() }
        do {
            _ = try await client.executeCommand("printf should-not-run", on: fixture.target, auth: fixture.auth)
            XCTFail("A changed host key must stop the connection")
        } catch FixtureError.changedHostKey {
            // Expected trust rejection before authentication.
        } catch {
            // NIO may wrap the validation failure while closing the connection.
            XCTAssertTrue(String(describing: error).contains("changedHostKey"), "Unexpected error: \(error)")
        }
    }
}

private enum FixtureError: Error { case missing, changedHostKey, signingNotExpected }

private struct PinnedFixtureKeys: SSHHostKeyValidating {
    let keys: [Int: String]
    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        guard let expected = keys[host.port], try NIOSSHPublicKey(openSSHPublicKey: expected) == key else {
            throw FixtureError.changedHostKey
        }
    }
}

private struct FixtureAgent: AgentIdentityProvider {
    let key: Data
    func listIdentities() async throws -> [AgentIdentity] { [AgentIdentity(publicKey: key, comment: "termex fixture")] }
    func sign(publicKey: Data, data: Data, flags: UInt32) async throws -> Data { throw FixtureError.signingNotExpected }
}

private actor FixtureShellDelay {
    private var armed = false
    func arm() { armed = true }
    func waitIfArmed() async throws {
        if armed { try await Task.sleep(nanoseconds: 10_000_000_000) }
    }
}

private actor FixtureShellOutput {
    private var text = ""
    func append(_ bytes: [UInt8]) { text += String(decoding: bytes, as: UTF8.self) }
    func waitFor(_ marker: String) async -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if text.contains(marker) { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }
}

private final class FixtureProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var transports = 0
    private var shells = 0
    var transportConnects: Int { lock.withLock { transports } }
    var shellOpens: Int { lock.withLock { shells } }
    func record(_ progress: SSHConnectionProgress) {
        lock.withLock {
            switch progress {
            case .connectingTransport: transports += 1
            case .openingShell: shells += 1
            case .authenticating: break
            }
        }
    }
}
