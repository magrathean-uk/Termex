#if canImport(CryptoKit) && compiler(>=6.2)
import Crypto
import Foundation
import NIOCore
import SSHHybridKEX

/// Explicitly selectable RFC 10042 key exchange. It is not in the default list.
@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
public struct NIOSSHMLKEM768X25519: NIOSSHKeyExchangeAlgorithmProtocol {
    public static let keyExchangeInitMessageId: UInt8 = 30
    public static let keyExchangeReplyMessageId: UInt8 = 31
    public static let keyExchangeAlgorithmNames: [Substring] = ["mlkem768x25519-sha256"]

    private let role: SSHConnectionRole
    private let previousSessionIdentifier: ByteBuffer?
    private var client: MLKEM768X25519.Client?

    public init(ourRole: SSHConnectionRole, previousSessionIdentifier: ByteBuffer?) throws {
        self.role = ourRole
        self.previousSessionIdentifier = previousSessionIdentifier
        self.client = ourRole.isClient ? try MLKEM768X25519.Client() : nil
    }

    public func initiateKeyExchangeClientSide(allocator: ByteBufferAllocator) -> ByteBuffer {
        precondition(role.isClient)
        return allocator.buffer(bytes: client!.publicField)
    }

    public mutating func completeKeyExchangeServerSide(clientKeyExchangeMessage message: ByteBuffer,
        serverHostKey: NIOSSHPrivateKey, initialExchangeBytes: inout ByteBuffer,
        allocator: ByteBufferAllocator, expectedKeySizes: ExpectedKeySizes) throws -> (KeyExchangeResult, NIOSSHKeyExchangeServerReply) {
        precondition(role.isServer)
        let clientField = Data(message.readableBytesView)
        let response = try MLKEM768X25519.respond(to: clientField)
        let (result, hash) = try finish(clientField: clientField, serverField: response.publicField,
            secret: response.sharedSecret, hostKey: serverHostKey.publicKey, prefix: &initialExchangeBytes,
            allocator: allocator, sizes: expectedKeySizes)
        return (result, .init(hostKey: serverHostKey.publicKey, publicKey: allocator.buffer(bytes: response.publicField),
                              signature: try serverHostKey.sign(digest: hash)))
    }

    public mutating func receiveServerKeyExchangePayload(serverKeyExchangeMessage message: NIOSSHKeyExchangeServerReply,
        initialExchangeBytes: inout ByteBuffer, allocator: ByteBufferAllocator,
        expectedKeySizes: ExpectedKeySizes) throws -> KeyExchangeResult {
        precondition(role.isClient)
        guard let client = self.client else { throw MLKEM768X25519.ExchangeError.alreadyUsed }
        self.client = nil
        let serverField = Data(message.publicKey.readableBytesView)
        let secret = try client.finish(serverField: serverField)
        let (result, hash) = try finish(clientField: client.publicField, serverField: serverField, secret: secret,
            hostKey: message.hostKey, prefix: &initialExchangeBytes, allocator: allocator, sizes: expectedKeySizes)
        guard message.hostKey.isValidSignature(message.signature, for: hash) else { throw NIOSSHError.invalidExchangeHashSignature }
        return result
    }

    private func finish(clientField: Data, serverField: Data, secret: Data, hostKey: NIOSSHPublicKey,
        prefix: inout ByteBuffer, allocator: ByteBufferAllocator, sizes: ExpectedKeySizes) throws -> (KeyExchangeResult, SHA256.Digest) {
        prefix.writeCompositeSSHString { $0.writeSSHHostKey(hostKey) }
        prefix.writeCompositeSSHString { $0.writeBytes(clientField) }
        prefix.writeCompositeSSHString { $0.writeBytes(serverField) }
        prefix.writeCompositeSSHString { $0.writeBytes(secret) }
        let hash = SHA256.hash(data: prefix.readableBytesView)
        let hashData = Data(hash)
        let session = previousSessionIdentifier.map { Data($0.readableBytesView) } ?? hashData
        func key(_ kind: SSHKeySchedule.Key, _ length: Int) throws -> Data {
            try SSHKeySchedule.derive(key: kind, length: length, sharedSecret: secret, exchangeHash: hashData, sessionID: session)
        }
        let a = try key(.clientIV, sizes.ivSize), b = try key(.serverIV, sizes.ivSize)
        let c = try key(.clientEncryption, sizes.encryptionKeySize), d = try key(.serverEncryption, sizes.encryptionKeySize)
        let e = try key(.clientIntegrity, sizes.macKeySize), f = try key(.serverIntegrity, sizes.macKeySize)
        let isClient = role.isClient
        let keys = NIOSSHSessionKeys(initialInboundIV: Array(isClient ? b : a), initialOutboundIV: Array(isClient ? a : b),
            inboundEncryptionKey: SymmetricKey(data: isClient ? d : c), outboundEncryptionKey: SymmetricKey(data: isClient ? c : d),
            inboundMACKey: SymmetricKey(data: isClient ? f : e), outboundMACKey: SymmetricKey(data: isClient ? e : f))
        return (.init(sessionID: allocator.buffer(bytes: session), keys: keys), hash)
    }
}
#endif
