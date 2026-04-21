import Foundation
@preconcurrency import NIOSSH
import SSHCore
import XCTest

final class LiveSSHClientIntegrationTests: XCTestCase {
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
