import Crypto
import Foundation
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH
import os
import SSHCore
import XCTest

/// A server that ends the connection during login, over loopback TCP with the
/// real NIOSSH server.
final class SSHClientLoginRejectionTests: XCTestCase {
    func testDisconnectAfterARejectedOfferIsAFailedLogin() async throws {
        let error = try await loginError { _ in RejectAllUsers() }
        guard case .authenticationFailed? = error as? SSHCoreError else {
            return XCTFail("expected a failed login, got \(error)")
        }
    }

    func testDisconnectBeforeAnyAnswerIsALostConnection() async throws {
        let error = try await loginError { HangUp(channel: $0) }
        guard case .connectionLost? = error as? SSHCoreError else {
            return XCTFail("expected a lost connection, got \(error)")
        }
    }

    /// It accepts each key as one step and always wants another one.
    func testAServerThatNeverHasEnoughStepsIsAFailedLogin() async throws {
        let offers = OSAllocatedUnfairLock(initialState: 0)
        let error = try await loginError(maxAuthAttempts: 100) { _ in AnotherStepPlease(offers: offers) }
        guard case .authenticationFailed? = error as? SSHCoreError else {
            return XCTFail("expected a failed login, got \(error)")
        }
        XCTAssertLessThan(offers.withLock { $0 }, 10, "the same key was offered again and again")
    }

    private struct UnexpectedLogin: Error {}

    /// The server disconnects at the attempt after `maxAuthAttempts`.
    private func loginError(
        maxAuthAttempts: Int = 1,
        answeredBy makeDelegate: @escaping @Sendable (Channel) -> NIOSSHServerUserAuthenticationDelegate
    ) async throws -> Error {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let hostKey = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())
        let server = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    var configuration = SSHServerConfiguration(hostKeys: [hostKey], userAuthDelegate: makeDelegate(channel))
                    configuration.maxAuthAttempts = maxAuthAttempts
                    let handler = NIOSSHHandler(
                        role: .server(configuration),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: nil
                    )
                    try channel.pipeline.syncOperations.addHandler(handler)
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        let port = try XCTUnwrap(server.localAddress?.port)
        let client = SSHClient()
        await client.setHostKeyValidator(AcceptHostKeyLater())

        let key = SSHKeyMaterial(privateKey: NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey()))
        var failure: Error = UnexpectedLogin()
        do {
            let shell = try await client.openShell(
                on: SSHHost(hostname: "127.0.0.1", port: port, username: "u"),
                auth: .keysThenPassword(keys: [key], password: "pw"),
                timeouts: SSHConnectionTimeouts(transportConnect: 5, interactiveHandshake: 10, shellChannelOpen: 5)
            )
            await shell.close()
        } catch {
            failure = error
        }

        try await client.shutdown()
        try? await server.close()
        try await group.shutdownGracefully()
        return failure
    }
}

private final class RejectAllUsers: NIOSSHServerUserAuthenticationDelegate, @unchecked Sendable {
    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { [.publicKey, .password] }
    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
        responsePromise.succeed(.failure)
    }
}

private final class AnotherStepPlease: NIOSSHServerUserAuthenticationDelegate, @unchecked Sendable {
    private let offers: OSAllocatedUnfairLock<Int>

    init(offers: OSAllocatedUnfairLock<Int>) { self.offers = offers }

    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .publicKey }

    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
        offers.withLock { $0 += 1 }
        responsePromise.succeed(.partialSuccess(remainingMethods: .publicKey))
    }
}

private final class HangUp: NIOSSHServerUserAuthenticationDelegate, @unchecked Sendable {
    private let channel: Channel
    init(channel: Channel) { self.channel = channel }

    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { [.publicKey, .password] }
    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
        channel.close(promise: nil)
        responsePromise.fail(ChannelError.ioOnClosedChannel)
    }
}

/// The delay lets the client wait for the login before the server ends it.
private struct AcceptHostKeyLater: SSHHostKeyValidating {
    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        try await Task.sleep(nanoseconds: 100_000_000)
    }
}
