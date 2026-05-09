import Crypto
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH
@testable import SSHCore
import XCTest

final class HostKeyValidationDelegateTests: XCTestCase {
    func testValidationTaskCancelledWhenDelegateReleased() async throws {
        let validator = SlowHostKeyValidator()
        var delegate: HostKeyValidationDelegate? = HostKeyValidationDelegate(
            host: SSHHost(hostname: "example.com", port: 22, username: "tester"),
            validator: validator
        )

        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let eventLoop = group.next()
        let promise = eventLoop.makePromise(of: Void.self)

        // Generate a real ed25519 NIOSSHPublicKey so the protocol payload is
        // well-formed. Validator records cancellation regardless of key value.
        let nioPrivateKey = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())
        let hostKey = nioPrivateKey.publicKey

        delegate!.validateHostKey(hostKey: hostKey, validationCompletePromise: promise)

        await validator.state.waitUntilValidationStarted()

        // Drop the only strong reference. Pre-fix the Task captures self and
        // pins the delegate alive — wasCancelled stays false. Post-fix the
        // Task captures locals only, deinit fires, validationTask?.cancel()
        // propagates to validator.
        delegate = nil

        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if await validator.state.wasCancelled { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let cancelled = await validator.state.wasCancelled
        XCTAssertTrue(
            cancelled,
            "Validator must propagate cancellation when the delegate is released — channel teardown should kill UI prompt zombies."
        )

        // Cleanup: fail the promise so NIO doesn't see a leaked one, then
        // shut down the event loop group from the async context.
        promise.fail(SSHCoreError.connectionLost)
        try await group.shutdownGracefully()
    }
}

// `NIOSSHPublicKey` is not Sendable, so an actor's `validate(...)` cannot
// receive it across isolation. Wrap state in a sibling actor instead and keep
// the conforming type a Sendable struct that runs on the caller's domain.
private struct SlowHostKeyValidator: SSHHostKeyValidating {
    let state: SlowValidatorState

    init() {
        self.state = SlowValidatorState()
    }

    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        await state.signalStarted()
        do {
            try await Task.sleep(nanoseconds: 5_000_000_000)
        } catch is CancellationError {
            await state.markCancelled()
            throw CancellationError()
        }
    }
}

private actor SlowValidatorState {
    private(set) var wasCancelled = false
    private var started = false
    private var startContinuation: CheckedContinuation<Void, Never>?

    func signalStarted() {
        started = true
        startContinuation?.resume()
        startContinuation = nil
    }

    func markCancelled() {
        wasCancelled = true
    }

    func waitUntilValidationStarted() async {
        if started { return }
        await withCheckedContinuation { continuation in
            startContinuation = continuation
        }
    }
}
