// Copyright 2026 MAGRATHEAN UK LTD.
// SPDX-License-Identifier: Apache-2.0

import Crypto
import Dispatch
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
@testable import NIOSSH
import XCTest

private enum SigningError: Error {
    case cancelled
}

/// A key that behaves like one in hardware. `onSign` runs in place of the wait for the user.
private struct SlowPrivateKey: NIOSSHPrivateKeyProtocol {
    static let keyPrefix = "custom-prefix"

    var signingMayBlock = true
    let onSign: () throws -> Void

    var publicKey: NIOSSHPublicKeyProtocol {
        CustomPublicKey()
    }

    func signature<D>(for data: D) throws -> NIOSSHSignatureProtocol where D: DataProtocol {
        try self.onSign()
        return try CustomPrivateKey().signature(for: data)
    }
}

/// Makes the given offers in order and writes down why each was asked for.
private final class RecordingDelegate: NIOSSHClientUserAuthenticationDelegate {
    private var offers: [NIOSSHUserAuthenticationOffer]
    private(set) var progress: [NIOSSHUserAuthenticationProgress] = []

    init(_ offers: [NIOSSHUserAuthenticationOffer.Offer]) {
        self.offers = offers.map { NIOSSHUserAuthenticationOffer(username: "foo", serviceName: "", offer: $0) }
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods, nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        XCTFail("The delegate implements the method that says more")
        nextChallengePromise.succeed(nil)
    }

    func nextAuthenticationType(after progress: NIOSSHUserAuthenticationProgress, nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        self.progress.append(progress)
        nextChallengePromise.succeed(self.offers.isEmpty ? nil : self.offers.removeFirst())
    }
}

private final class LoginWaiter: ChannelInboundHandler {
    typealias InboundIn = Any

    private let promise: EventLoopPromise<Void>

    init(_ promise: EventLoopPromise<Void>) {
        self.promise = promise
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent {
            self.promise.succeed(())
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        self.promise.fail(error)
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.promise.fail(ChannelError.eof)
    }
}

/// These tests use a real event loop, because a slow key signs on another thread.
final class ClientUserAuthenticationOffersTests: XCTestCase {
    private var group: MultiThreadedEventLoopGroup!
    private var loop: EventLoop { self.group.next() }
    private let sessionID = ByteBuffer(bytes: 0 ..< 32)
    private let password = NIOSSHUserAuthenticationOffer.Offer.password(.init(password: "bar"))
    private let passwordRequest = SSHMessage.UserAuthRequestMessage(username: "foo", service: "ssh-connection", method: .password("bar"))

    override func setUp() {
        self.group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        NIOSSHAlgorithms.unregisterAlgorithms()
        NIOSSHAlgorithms.register(publicKey: CustomPublicKey.self, signature: CustomSignature.self)
    }

    override func tearDown() {
        XCTAssertNoThrow(try self.group.syncShutdownGracefully())
        self.group = nil
    }

    private func offers(_ delegate: NIOSSHClientUserAuthenticationDelegate) -> ClientUserAuthenticationOffers {
        ClientUserAuthenticationOffers(delegate: delegate, loop: self.loop, sessionID: self.sessionID)
    }

    /// Runs one step on the event loop and waits for the request that comes out of it.
    private func request(_ step: @escaping () throws -> EventLoopFuture<SSHMessage.UserAuthRequestMessage?>) throws -> SSHMessage.UserAuthRequestMessage? {
        let loop = self.loop
        return try loop.flatSubmit { () -> EventLoopFuture<SSHMessage.UserAuthRequestMessage?> in
            do {
                return try step()
            } catch {
                return loop.makeFailedFuture(error)
            }
        }.wait()
    }

    func testDelegateLearnsWhatTheServerSaid() throws {
        let delegate = RecordingDelegate([self.password, self.password, self.password])
        let offers = self.offers(delegate)

        XCTAssertEqual(try self.request { offers.firstRequest() }, self.passwordRequest)
        XCTAssertEqual(try self.request { offers.nextRequest(after: .init(authentications: ["publickey", "keyboard-interactive"], partialSuccess: false)) }, self.passwordRequest)
        XCTAssertEqual(try self.request { offers.nextRequest(after: .init(authentications: ["keyboard-interactive"], partialSuccess: true)) }, self.passwordRequest)
        XCTAssertNil(try self.request { offers.nextRequest(after: .init(authentications: [], partialSuccess: false)) })

        XCTAssertEqual(delegate.progress.map(\.serverMethodNames), [[], ["publickey", "keyboard-interactive"], ["keyboard-interactive"], []])
        XCTAssertEqual(delegate.progress.map(\.availableMethods), [.all, .publicKey, [], []])
        guard case .started = delegate.progress[0].lastStep,
              case .rejected = delegate.progress[1].lastStep,
              case .partialSuccess = delegate.progress[2].lastStep,
              case .rejected = delegate.progress[3].lastStep
        else {
            return XCTFail("Unexpected steps: \(delegate.progress)")
        }
    }

    func testDelegateWithoutTheNewMethodStillWorks() throws {
        let offers = self.offers(SimplePasswordDelegate(username: "foo", password: "bar"))
        XCTAssertEqual(try self.request { offers.firstRequest() }, self.passwordRequest)
        XCTAssertNil(try self.request { offers.nextRequest(after: .init(authentications: ["password"], partialSuccess: false)) })
    }

    func testKeyThatCannotSignIsFollowedByTheNextOffer() throws {
        let key = NIOSSHPrivateKey(custom: SlowPrivateKey(signingMayBlock: false, onSign: { throw SigningError.cancelled }))
        let delegate = RecordingDelegate([.privateKey(.init(privateKey: key)), self.password])
        let offers = self.offers(delegate)

        XCTAssertEqual(try self.request { offers.firstRequest() }, self.passwordRequest)
        self.assertSigningFailed(delegate.progress.last)
        XCTAssertEqual(delegate.progress.last?.availableMethods, .all)
    }

    func testSlowKeyIsNotUsedForAServerThatRefusesIt() throws {
        let key = NIOSSHPrivateKey(custom: SlowPrivateKey(onSign: { XCTFail("Nobody asked for a signature") }))
        let offers = self.offers(RecordingDelegate([.privateKey(.init(privateKey: key)), self.password]))

        let question = SSHMessage.UserAuthRequestMessage(username: "foo", service: "ssh-connection", method: .publicKey(.known(key: key.publicKey, signature: nil)))
        XCTAssertEqual(try self.request { offers.firstRequest() }, question)
        XCTAssertEqual(try self.request { offers.nextRequest(after: .init(authentications: ["password"], partialSuccess: false)) }, self.passwordRequest)

        // An answer about the first key comes too late now.
        XCTAssertThrowsError(try self.request { try offers.signedRequest(for: key.publicKey) }) { error in
            XCTAssertEqual((error as? NIOSSHError)?.type, .protocolViolation)
        }
    }

    func testSlowKeySignsOffTheEventLoop() throws {
        let loop = self.loop
        let wasOnEventLoop = NIOLockedValueBox<Bool?>(nil)
        let key = NIOSSHPrivateKey(custom: SlowPrivateKey(onSign: { wasOnEventLoop.withLockedValue { $0 = loop.inEventLoop } }))
        let offers = self.offers(RecordingDelegate([.privateKey(.init(privateKey: key))]))

        _ = try self.request { offers.firstRequest() }
        let request = try self.request { try offers.signedRequest(for: key.publicKey) }
        XCTAssertEqual(wasOnEventLoop.withLockedValue { $0 }, false)

        guard case .some(.publicKey(.known(key: let signingKey, signature: .some(let signature)))) = request?.method else {
            return XCTFail("Unexpected request: \(String(describing: request))")
        }
        let payload = UserAuthSignablePayload(sessionIdentifier: self.sessionID, userName: "foo", serviceName: "ssh-connection", publicKey: key.publicKey)
        XCTAssertEqual(signingKey, key.publicKey)
        XCTAssertTrue(key.publicKey.isValidSignature(signature, for: payload))
    }

    func testCancelledSignatureIsFollowedByTheNextOffer() throws {
        let key = NIOSSHPrivateKey(custom: SlowPrivateKey(onSign: { throw SigningError.cancelled }))
        let delegate = RecordingDelegate([self.password, .privateKey(.init(privateKey: key)), self.password])
        let offers = self.offers(delegate)

        _ = try self.request { offers.firstRequest() }
        _ = try self.request { offers.nextRequest(after: .init(authentications: ["publickey", "password"], partialSuccess: false)) }
        XCTAssertEqual(try self.request { try offers.signedRequest(for: key.publicKey) }, self.passwordRequest)

        // The server has said nothing new, so its last answer still counts.
        self.assertSigningFailed(delegate.progress.last)
        XCTAssertEqual(delegate.progress.last?.serverMethodNames, ["publickey", "password"])
    }

    private func assertSigningFailed(_ progress: NIOSSHUserAuthenticationProgress?, line: UInt = #line) {
        guard case .some(.signingFailed(let error)) = progress?.lastStep else {
            return XCTFail("Unexpected step: \(String(describing: progress))", line: line)
        }
        XCTAssertEqual(error as? SigningError, .cancelled, line: line)
    }

    func testAnswerAboutACertifiedKeyCanBeRead() throws {
        let userKey = NIOSSHPrivateKey(p256Key: .init())
        var certificate = try InfiniteCertificateDelegate().certifiedKey
        certificate.key = userKey.publicKey
        let message = SSHMessage.userAuthPKOK(.init(key: NIOSSHPublicKey(certificate)))

        var buffer = ByteBuffer()
        buffer.writeSSHMessage(message)
        XCTAssertEqual(try buffer.readSSHMessage(), message)
    }

    // MARK: A login over a real connection

    /// Logs in with `key` on a server that accepts only this key. `duringLogin` runs meanwhile, on the test's thread.
    private func logIn(with key: NIOSSHPrivateKey, duringLogin: () throws -> Void = {}) throws {
        let server = try ServerBootstrap(group: self.group)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let configuration = SSHServerConfiguration(hostKeys: [.init(ed25519Key: .init())], userAuthDelegate: ExpectPublicKeyAuth(key.publicKey))
                    try channel.pipeline.syncOperations.addHandler(
                        NIOSSHHandler(role: .server(configuration), allocator: channel.allocator, inboundChildChannelInitializer: nil)
                    )
                }
            }
            .bind(host: "127.0.0.1", port: 0).wait()
        defer { try? server.close().wait() }

        let login = self.loop.makePromise(of: Void.self)
        let client = try ClientBootstrap(group: self.group)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let configuration = SSHClientConfiguration(userAuthDelegate: PrivateKeyClientAuth(key), serverAuthDelegate: AcceptAllHostKeysDelegate())
                    try channel.pipeline.syncOperations.addHandler(
                        NIOSSHHandler(role: .client(configuration), allocator: channel.allocator, inboundChildChannelInitializer: nil)
                    )
                    try channel.pipeline.syncOperations.addHandler(LoginWaiter(login))
                }
            }
            .connect(to: try XCTUnwrap(server.localAddress)).wait()
        defer { try? client.close().wait() }

        try duringLogin()
        try login.futureResult.wait()
    }

    func testOtherConnectionsGoOnWhileASlowKeySigns() throws {
        let signingBegan = DispatchSemaphore(value: 0)
        let userAnswered = DispatchSemaphore(value: 0)
        let key = NIOSSHPrivateKey(custom: SlowPrivateKey(onSign: {
            signingBegan.signal()
            userAnswered.wait()
        }))

        try self.logIn(with: key) {
            defer { userAnswered.signal() }
            XCTAssertEqual(signingBegan.wait(timeout: .now() + 10), .success)

            // The only event loop thread is free while the key waits.
            let loopRan = DispatchSemaphore(value: 0)
            self.loop.execute { loopRan.signal() }
            XCTAssertEqual(loopRan.wait(timeout: .now() + 10), .success)
        }
    }

    func testSecureEnclaveKeyLogsIn() throws {
        #if canImport(Darwin)
        // Without a Secure Enclave there is nothing to test.
        guard let key = try? SecureEnclave.P256.Signing.PrivateKey() else {
            throw XCTSkip("No Secure Enclave")
        }
        try self.logIn(with: NIOSSHPrivateKey(secureEnclaveP256Key: key))
        #else
        throw XCTSkip("No Secure Enclave")
        #endif
    }
}
