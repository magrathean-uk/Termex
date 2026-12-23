import Crypto
import Foundation
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH
@testable import SSHCore
import XCTest

final class HostKeyValidationDelegateTests: XCTestCase {
    private let host = SSHHost(hostname: "example.com", port: 22, username: "tester")

    // MARK: Later key exchanges

    func testTheAcceptedKeyIsNotCheckedAgain() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let validator = CountingValidator()
        let delegate = HostKeyValidationDelegate(host: host, validator: validator)
        let key = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey()).publicKey

        for _ in 0..<3 {
            let promise = group.next().makePromise(of: Void.self)
            delegate.validateHostKey(hostKey: key, validationCompletePromise: promise)
            try await promise.futureResult.get()
        }

        XCTAssertEqual(validator.calls, 1)
        try await group.shutdownGracefully()
    }

    func testAnotherKeyLaterInTheConnectionIsRefusedWithoutAQuestion() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let validator = CountingValidator()
        let delegate = HostKeyValidationDelegate(host: host, validator: validator)
        let accepted = group.next().makePromise(of: Void.self)
        delegate.validateHostKey(
            hostKey: NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey()).publicKey,
            validationCompletePromise: accepted
        )
        try await accepted.futureResult.get()

        let refused = group.next().makePromise(of: Void.self)
        delegate.validateHostKey(
            hostKey: NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey()).publicKey,
            validationCompletePromise: refused
        )
        do {
            try await refused.futureResult.get()
            XCTFail("a different key must end the connection")
        } catch {
            XCTAssertTrue(error is SSHHostKeyChangedInSessionError, "\(error)")
        }

        XCTAssertEqual(validator.calls, 1, "a changed key must never be offered for trust")
        try await group.shutdownGracefully()
    }

    // MARK: Connections that end during the check

    func testAnApprovalAfterTheLoginWasGivenUpIsNotAccepted() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let delegate = HostKeyValidationDelegate(host: host, validator: CountingValidator())
        delegate.cancelValidation()
        let promise = group.next().makePromise(of: Void.self)
        delegate.validateHostKey(
            hostKey: NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey()).publicKey,
            validationCompletePromise: promise
        )
        do {
            try await promise.futureResult.get()
            XCTFail("the key must not be accepted")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        try await group.shutdownGracefully()
    }

    /// With the real NIOSSHHandler, whose waiting promise keeps the delegate alive.
    func testAHandshakeTimeoutEndsTheOpenCheck() async throws {
        let server = try await LoopbackSSHServer.start()
        let client = SSHClient()
        let validator = WaitingValidator(acceptedPort: nil)
        await client.setHostKeyValidator(validator)

        do {
            _ = try await client.openShell(
                on: server.host,
                auth: .password(LoopbackSSHServer.password),
                timeouts: SSHConnectionTimeouts(transportConnect: 5, interactiveHandshake: 0.5, shellChannelOpen: 5)
            )
            XCTFail("the handshake must time out")
        } catch SSHCoreError.timeout {
        }

        let cancelled = try await waitUntil(seconds: 2) { validator.wasCancelled }
        XCTAssertTrue(cancelled, "the question must not outlive its connection")
        try await client.shutdown()
        try await server.stop()
    }

    func testAServerThatHangsUpEndsTheOpenCheck() async throws {
        let server = try await LoopbackSSHServer.start()
        let client = SSHClient()
        let validator = WaitingValidator(acceptedPort: nil)
        await client.setHostKeyValidator(validator)
        let host = server.host
        let open = Task {
            try await client.openShell(on: host, auth: .password(LoopbackSSHServer.password))
        }
        let asked = try await waitUntil { validator.isWaiting }
        XCTAssertTrue(asked)

        try await server.stop()

        let cancelled = try await waitUntil(seconds: 2) { validator.wasCancelled }
        XCTAssertTrue(cancelled)
        _ = try? await open.value
        try await client.shutdown()
    }

    func testCancellingTheConnectEndsTheCheckOfATargetBehindAJumpHost() async throws {
        let jump = try await LoopbackSSHServer.start()
        let target = try await LoopbackSSHServer.start()
        let client = SSHClient()
        let validator = WaitingValidator(acceptedPort: jump.port)
        await client.setHostKeyValidator(validator)
        let host = target.host
        let hop = jump.hop
        let open = Task {
            try await client.openShell(on: host, auth: .password(LoopbackSSHServer.password), proxyHops: [hop])
        }
        let asked = try await waitUntil { validator.isWaiting }
        XCTAssertTrue(asked)

        open.cancel()

        let cancelled = try await waitUntil(seconds: 2) { validator.wasCancelled }
        XCTAssertTrue(cancelled)
        _ = try? await open.value
        try await client.shutdown()
        try await jump.stop()
        try await target.stop()
    }
}

private final class CountingValidator: SSHHostKeyValidating, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }

    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        lock.withLock { count += 1 }
    }
}

/// Waits like a trust prompt that nobody answers, except for one trusted server.
private final class WaitingValidator: SSHHostKeyValidating, @unchecked Sendable {
    private let acceptedPort: Int?
    private let lock = NSLock()
    private var waiting = false
    private var cancelled = false
    var isWaiting: Bool { lock.withLock { waiting } }
    var wasCancelled: Bool { lock.withLock { cancelled } }

    init(acceptedPort: Int?) { self.acceptedPort = acceptedPort }

    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        guard host.port != acceptedPort else { return }
        lock.withLock { waiting = true }
        do {
            try await Task.sleep(nanoseconds: 30_000_000_000)
        } catch {
            lock.withLock { cancelled = true }
            throw error
        }
    }
}
