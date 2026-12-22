import Crypto
import CryptoExtras
import Foundation
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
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

    func testServerAcceptsALoginWithEveryAlgorithm() throws {
        let keys = RSAKeySupport.privateKeys(from: try makeKeyMaterial())
        for (key, algorithm) in zip(keys, ["rsa-sha2-512", "rsa-sha2-256", "ssh-rsa"]) {
            let loggedIn = try logIn(with: key)
            XCTAssertTrue(loggedIn, algorithm)
        }
    }

    // MARK: Helpers

    /// Runs a client and a server against each other in memory until neither has anything left to say.
    private func logIn(with key: NIOSSHPrivateKey) throws -> Bool {
        let loop = EmbeddedEventLoop()
        let client = EmbeddedChannel(loop: loop)
        let server = EmbeddedChannel(loop: loop)
        let recorder = LoginRecorder()

        try client.pipeline.syncOperations.addHandler(NIOSSHHandler(
            role: .client(SSHClientConfiguration(userAuthDelegate: OfferKeyOnce(key), serverAuthDelegate: AcceptAnyHostKey())),
            allocator: client.allocator,
            inboundChildChannelInitializer: nil
        ))
        try client.pipeline.syncOperations.addHandler(recorder)

        let hostKey = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())
        try server.pipeline.syncOperations.addHandler(NIOSSHHandler(
            role: .server(SSHServerConfiguration(hostKeys: [hostKey], userAuthDelegate: AcceptSignedKeys())),
            allocator: server.allocator,
            inboundChildChannelInitializer: nil
        ))

        let address = try SocketAddress(ipAddress: "127.0.0.1", port: 22)
        try client.connect(to: address).wait()
        try server.connect(to: address).wait()

        var isTalking = true
        while isTalking {
            loop.run()
            let fromClient = try client.readOutbound(as: IOData.self)
            let fromServer = try server.readOutbound(as: IOData.self)
            if let fromClient { try server.writeInbound(fromClient) }
            if let fromServer { try client.writeInbound(fromServer) }
            isTalking = fromClient != nil || fromServer != nil
        }

        _ = try client.finish(acceptAlreadyClosed: true)
        _ = try server.finish(acceptAlreadyClosed: true)
        return recorder.loggedIn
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
