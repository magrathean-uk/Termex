import Crypto
import CryptoExtras
import Foundation
import NIOCore
import NIOEmbedded
@preconcurrency @testable import NIOSSH
import SSHCore
import XCTest

/// RFC 8332 section 3: every RSA signature algorithm uses the public key format "ssh-rsa".
final class RSAPublicKeyFormatTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        RSAKeySupport.registerAlgorithms()
    }

    func testEveryAlgorithmUsesTheSSHRSAKeyFormat() {
        let modulus = Data([0xC1]) + Data(repeating: 0x5A, count: 255)
        let material = RSAKeyMaterial(modulus: modulus, publicExponent: Data([1, 0, 1]))

        var blob = Data([0, 0, 0, 7])
        blob.append(Data("ssh-rsa".utf8))
        blob.append(Data([0, 0, 0, 3, 1, 0, 1]))
        // The first bit of the modulus is set, so a zero byte goes in front.
        blob.append(Data([0, 0, 1, 1, 0]))
        blob.append(modulus)

        let lines = RSAKeySupport.privateKeys(from: material).map { String(openSSHPublicKey: $0.publicKey) }
        XCTAssertEqual(lines, Array(repeating: "ssh-rsa " + blob.base64EncodedString(), count: 3))
    }

    /// The first algorithm in this list that a server knows is used, so SHA-1 must not come before SHA-2.
    func testHostKeyAlgorithmsAreOfferedWithSHA1Last() {
        let offered = SSHKeyExchangeStateMachine.supportedServerHostKeyAlgorithms.map(String.init)
        XCTAssertEqual(
            offered.filter { ["ssh-rsa", "rsa-sha2-256", "rsa-sha2-512"].contains($0) },
            ["rsa-sha2-512", "rsa-sha2-256", "ssh-rsa"]
        )
    }

    /// A server sends its host key before it is trusted.
    func testOversizedHostKeyIsRefused() throws {
        func line(modulusLength: Int) -> String {
            var buffer = ByteBuffer()
            for field in [Data("ssh-rsa".utf8), Data([1, 0, 1]), Data([0]) + Data(repeating: 0xC1, count: modulusLength)] {
                buffer.writeInteger(UInt32(field.count))
                buffer.writeBytes(field)
            }
            return "ssh-rsa " + Data(buffer.readableBytesView).base64EncodedString()
        }

        XCTAssertNoThrow(try NIOSSHPublicKey(openSSHPublicKey: line(modulusLength: 2048)))
        XCTAssertThrowsError(try NIOSSHPublicKey(openSSHPublicKey: line(modulusLength: 2049)))
    }

    func testServerAcceptsALoginWithEveryAlgorithm() throws {
        let keys = RSAKeySupport.privateKeys(from: try makeKeyMaterial())
        for (key, algorithm) in zip(keys, ["rsa-sha2-512", "rsa-sha2-256", "ssh-rsa"]) {
            let loggedIn = try logIn(with: key)
            XCTAssertTrue(loggedIn, algorithm)
        }
    }

    /// The text form only names the format, so that name has to be enough to find the algorithm.
    func testKeySurvivesTheTextFormWhenNoAlgorithmHasTheNameOfItsFormat() throws {
        NIOSSHAlgorithms.register(publicKey: OtherFormatPublicKey.self, signature: OtherFormatSignature.self)
        let key = NIOSSHPublicKey(backingKey: .custom(OtherFormatPublicKey(rawRepresentation: Data([1, 2, 3]))))

        let line = String(openSSHPublicKey: key)
        XCTAssertTrue(line.hasPrefix("test-format@example.com "), line)
        XCTAssertEqual(try NIOSSHPublicKey(openSSHPublicKey: line), key)

        // The text still has to agree with the blob.
        let mislabelled = line.replacingOccurrences(of: "test-format@example.com", with: "test-algorithm@example.com")
        XCTAssertThrowsError(try NIOSSHPublicKey(openSSHPublicKey: mislabelled)) { error in
            XCTAssertEqual((error as? NIOSSHError)?.type, .invalidOpenSSHPublicKey)
        }
    }

    // MARK: Helpers

    private func logIn(with key: NIOSSHPrivateKey) throws -> Bool {
        let connection = try InMemoryConnection(key: key)
        try connection.finish()
        return connection.recorder.loggedIn
    }

    /// Makes a key for one test run. PKCS #1 stores its numbers in the order version, n, e, d, p, q.
    private func makeKeyMaterial() throws -> RSAKeyMaterial {
        var der = ByteBuffer(bytes: try _RSA.Signing.PrivateKey(keySize: .bits2048).derRepresentation)
        _ = try readDERLength(tag: 0x30, from: &der)
        var numbers: [Data] = []
        for _ in 0 ..< 6 {
            let length = try readDERLength(tag: 0x02, from: &der)
            let bytes = try XCTUnwrap(der.readBytes(length: length))
            numbers.append(Data(bytes.drop(while: { $0 == 0 })))
        }
        return RSAKeyMaterial(
            modulus: numbers[1],
            publicExponent: numbers[2],
            privateExponent: numbers[3],
            prime1: numbers[4],
            prime2: numbers[5]
        )
    }

    private func readDERLength(tag: UInt8, from der: inout ByteBuffer) throws -> Int {
        let actualTag = der.readInteger(as: UInt8.self)
        XCTAssertEqual(actualTag, tag)
        let first = Int(try XCTUnwrap(der.readInteger(as: UInt8.self)))
        guard first >= 0x80 else { return first }
        let lengthBytes = try XCTUnwrap(der.readBytes(length: first - 0x80))
        return lengthBytes.reduce(0) { $0 << 8 | Int($1) }
    }
}

/// Replies wait for a running key re-exchange, and no window limits the requests that cause them.
final class HeldReplyLimitTests: XCTestCase {
    private let limit = NIOSSHHandler.maximumHeldReplies

    func testRepliesUpToTheLimitGoOutAfterTheKeyReExchange() throws {
        let connection = try makeConnection()

        // The second round only works if the first one left nothing counted.
        for _ in 0 ..< 2 {
            let answers = AnswerCounter()
            try connection.clientHandler._rekey()
            for _ in 0 ..< limit {
                connection.serverHandler.sendKeepAlive().whenSuccess { answers.count += 1 }
            }
            try connection.exchange()
            XCTAssertEqual(answers.count, limit)
        }

        XCTAssertTrue(connection.client.isActive)
        try connection.finish()
    }

    func testTooManyGlobalRequestsDuringAKeyReExchangeCloseTheConnection() throws {
        let connection = try makeConnection()

        try connection.clientHandler._rekey()
        for _ in 0 ... limit {
            connection.serverHandler.sendKeepAlive()
        }

        assertTheClientGivesUp(connection)
        try connection.finish()
    }

    func testTooManyChannelRequestsDuringAKeyReExchangeCloseTheConnection() throws {
        let connection = try makeConnection()
        connection.clientHandler.createChannel(nil, nil)
        try connection.exchange()
        let serverChannel = try XCTUnwrap(connection.serverChannels.opened.first)

        // The client refuses this request, because only a client may send it.
        try connection.clientHandler._rekey()
        for _ in 0 ... limit {
            serverChannel.triggerUserOutboundEvent(SSHChannelRequestEvent.AgentForwardingRequest(wantReply: true), promise: nil)
        }

        assertTheClientGivesUp(connection)
        try connection.finish()
    }

    private func makeConnection() throws -> InMemoryConnection {
        let connection = try InMemoryConnection(key: NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey()))
        XCTAssertTrue(connection.recorder.loggedIn)
        return connection
    }

    private func assertTheClientGivesUp(_ connection: InMemoryConnection, line: UInt = #line) {
        XCTAssertThrowsError(try connection.exchange(), line: line) { error in
            XCTAssertEqual((error as? NIOSSHError)?.type, .protocolViolation, line: line)
        }
        XCTAssertFalse(connection.client.isActive, line: line)
    }
}

/// A client and a server that talk to each other in memory, after the client has tried to log in with a key.
private final class InMemoryConnection {
    let client: EmbeddedChannel
    let server: EmbeddedChannel
    let clientHandler: NIOSSHHandler
    let serverHandler: NIOSSHHandler
    let recorder = LoginRecorder()
    let serverChannels = OpenedChannels()
    private let loop: EmbeddedEventLoop

    init(key: NIOSSHPrivateKey) throws {
        let loop = EmbeddedEventLoop()
        let client = EmbeddedChannel(loop: loop)
        let server = EmbeddedChannel(loop: loop)
        let hostKey = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())
        let serverChannels = self.serverChannels

        self.loop = loop
        self.client = client
        self.server = server
        self.clientHandler = NIOSSHHandler(
            role: .client(SSHClientConfiguration(userAuthDelegate: OfferKeyOnce(key), serverAuthDelegate: AcceptAnyHostKey())),
            allocator: client.allocator,
            inboundChildChannelInitializer: nil
        )
        self.serverHandler = NIOSSHHandler(
            role: .server(SSHServerConfiguration(hostKeys: [hostKey], userAuthDelegate: AcceptSignedKeys())),
            allocator: server.allocator,
            inboundChildChannelInitializer: { channel, _ in
                serverChannels.opened.append(channel)
                return channel.eventLoop.makeSucceededFuture(())
            }
        )

        try client.pipeline.syncOperations.addHandler(clientHandler)
        try client.pipeline.syncOperations.addHandler(recorder)
        try server.pipeline.syncOperations.addHandler(serverHandler)

        let address = try SocketAddress(ipAddress: "127.0.0.1", port: 22)
        try client.connect(to: address).wait()
        try server.connect(to: address).wait()
        try exchange()
    }

    /// Runs both sides until neither has anything left to say.
    func exchange() throws {
        var isTalking = true
        while isTalking {
            loop.run()
            let fromClient = try client.readOutbound(as: IOData.self)
            let fromServer = try server.readOutbound(as: IOData.self)
            if let fromClient { try server.writeInbound(fromClient) }
            if let fromServer { try client.writeInbound(fromServer) }
            isTalking = fromClient != nil || fromServer != nil
        }
    }

    func finish() throws {
        _ = try client.finish(acceptAlreadyClosed: true)
        _ = try server.finish(acceptAlreadyClosed: true)
    }
}

private final class OpenedChannels {
    var opened: [Channel] = []
}

/// Only used on the event loop of the test, which is its own thread.
private final class AnswerCounter: @unchecked Sendable {
    var count = 0
}

/// A key whose format has another name than its algorithm, while no algorithm has the name of the format.
private struct OtherFormatPublicKey: NIOSSHPublicKeyProtocol, Sendable {
    static var publicKeyPrefix: String { "test-algorithm@example.com" }
    static var publicKeyBlobPrefix: String { "test-format@example.com" }

    let rawRepresentation: Data

    func isValidSignature<D: DataProtocol>(_ signature: NIOSSHSignatureProtocol, for data: D) -> Bool { false }

    func write(to buffer: inout ByteBuffer) -> Int {
        buffer.writeBytes(rawRepresentation)
    }

    static func read(from buffer: inout ByteBuffer) throws -> OtherFormatPublicKey {
        OtherFormatPublicKey(rawRepresentation: Data(buffer.readBytes(length: buffer.readableBytes) ?? []))
    }
}

/// Registering a key needs a signature type. No test signs with it.
private struct OtherFormatSignature: NIOSSHSignatureProtocol, Sendable {
    static var signaturePrefix: String { "test-algorithm@example.com" }

    let rawRepresentation: Data

    func write(to buffer: inout ByteBuffer) -> Int {
        buffer.writeBytes(rawRepresentation)
    }

    static func read(from buffer: inout ByteBuffer) throws -> OtherFormatSignature {
        OtherFormatSignature(rawRepresentation: Data(buffer.readBytes(length: buffer.readableBytes) ?? []))
    }
}

private final class LoginRecorder: ChannelInboundHandler {
    typealias InboundIn = Any
    private(set) var loggedIn = false

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent {
            loggedIn = true
        }
        context.fireUserInboundEventTriggered(event)
    }
}

private final class OfferKeyOnce: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private var key: NIOSSHPrivateKey?

    init(_ key: NIOSSHPrivateKey) {
        self.key = key
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        let offer = key.map {
            NIOSSHUserAuthenticationOffer(username: "u", serviceName: "ssh-connection", offer: .privateKey(.init(privateKey: $0)))
        }
        key = nil
        nextChallengePromise.succeed(offer)
    }
}

private final class AcceptAnyHostKey: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        validationCompletePromise.succeed(())
    }
}

/// NIOSSH checks the signature before it asks this delegate.
private final class AcceptSignedKeys: NIOSSHServerUserAuthenticationDelegate, @unchecked Sendable {
    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .publicKey }

    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
        if case .publicKey = request.request {
            responsePromise.succeed(.success)
        } else {
            responsePromise.succeed(.failure)
        }
    }
}
