import Foundation
import NIOCore
import Crypto
import CryptoExtras

public final class AgentServerHandler: ChannelDuplexHandler, @unchecked Sendable {
    public typealias InboundIn = ByteBuffer
    public typealias OutboundIn = ByteBuffer
    public typealias OutboundOut = ByteBuffer

    private let provider: AgentIdentityProvider
    // OpenSSH limits agent messages to 256 KiB. Keep the same bound before
    // accumulating an incomplete frame from an agent-forwarding peer.
    private static let maximumFrameLength = 256 * 1024
    // The server sends requests as fast as it likes, but each one waits in
    // memory until it is answered. At this many the channel stops reading.
    static let maximumPendingRequests = 8
    private var buffer = ByteBuffer()
    private var sessionBindings: Set<Data> = []
    private var authBound = false
    private var isClosing = false
    // Replies are delivered in request order. Identity and sign requests
    // finish asynchronously, so each request reserves a slot and replies are
    // flushed strictly by slot. All of this state lives on the event loop.
    private var channelContext: ChannelHandlerContext?
    private var nextSlot = 0
    private var nextSlotToFlush = 0
    private var readyReplies: [Int: (payload: Data, closeAfter: Bool)] = [:]
    private var runningTasks: [Int: Task<Void, Never>] = [:]
    private var isReadHeld = false

    public init(provider: AgentIdentityProvider) {
        self.provider = provider
    }

    public func handlerAdded(context: ChannelHandlerContext) {
        channelContext = context
    }

    public func handlerRemoved(context: ChannelHandlerContext) {
        channelContext = nil
        abandonRequests()
    }

    public func channelInactive(context: ChannelHandlerContext) {
        abandonRequests()
        context.fireChannelInactive()
    }

    /// Nobody can receive the replies any more, so nothing may go on signing for them.
    private func abandonRequests() {
        isClosing = true
        buffer.clear()
        readyReplies.removeAll()
        runningTasks.values.forEach { $0.cancel() }
        runningTasks.removeAll()
    }

    /// Also true while the server does not take the replies, because those wait in memory as well.
    private var isPaused: Bool {
        nextSlot - nextSlotToFlush >= Self.maximumPendingRequests
            || channelContext?.channel.isWritable == false
    }

    public func read(context: ChannelHandlerContext) {
        // Without a read the channel does not refill its window, and the server has to wait.
        if isPaused, !isClosing {
            isReadHeld = true
        } else {
            context.read()
        }
    }

    public func channelWritabilityChanged(context: ChannelHandlerContext) {
        resumeIfPossible()
        context.fireChannelWritabilityChanged()
    }

    private func resumeIfPossible() {
        guard let context = channelContext else { return }
        processBufferedRequests(context: context)
        if isReadHeld, !isPaused || isClosing {
            isReadHeld = false
            context.read()
        }
    }

    private func reserveSlot() -> Int {
        defer { nextSlot += 1 }
        return nextSlot
    }

    private func complete(slot: Int, payload: Data, closeAfter: Bool = false) {
        // A reply that finishes after the channel went away is dropped.
        guard let context = channelContext else { return }
        readyReplies[slot] = (payload, closeAfter)
        while let reply = readyReplies.removeValue(forKey: nextSlotToFlush) {
            nextSlotToFlush += 1
            Self.writeResponse(reply.payload, context: context)
            if reply.closeAfter {
                context.close(promise: nil)
                readyReplies.removeAll()
                return
            }
        }
    }

    private func finishTask(slot: Int, payload: Data) {
        runningTasks[slot] = nil
        complete(slot: slot, payload: payload)
        resumeIfPossible()
    }

    private static var failurePayload: Data {
        var writer = AgentWireWriter()
        writer.writeByte(AgentMessageType.failure.rawValue)
        return writer.data
    }

    private static var successPayload: Data {
        var writer = AgentWireWriter()
        writer.writeByte(AgentMessageType.success.rawValue)
        return writer.data
    }

    public func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !isClosing else { return }
        var inbound = unwrapInboundIn(data)
        buffer.discardReadBytes()
        buffer.writeBuffer(&inbound)
        processBufferedRequests(context: context)
    }

    private func processBufferedRequests(context: ChannelHandlerContext) {
        while !isClosing, !isPaused {
            guard let length: UInt32 = buffer.getInteger(at: buffer.readerIndex) else { return }
            let frameLength = Int(length)
            guard frameLength <= Self.maximumFrameLength else {
                isClosing = true
                buffer.clear()
                complete(slot: reserveSlot(), payload: Self.failurePayload, closeAfter: true)
                return
            }
            guard buffer.readableBytes >= frameLength + 4 else { return }
            _ = buffer.readInteger(as: UInt32.self)
            guard let payloadBuffer = buffer.readSlice(length: frameLength) else { return }
            let payload = Data(payloadBuffer.readableBytesView)
            handleMessage(payload, context: context)
            buffer.discardReadBytes()
        }
    }

    private func handleMessage(_ payload: Data, context: ChannelHandlerContext) {
        let slot = reserveSlot()
        var reader = AgentWireReader(payload)
        guard let typeByte = reader.readByte(), let messageType = AgentMessageType(rawValue: typeByte) else {
            complete(slot: slot, payload: Self.failurePayload)
            return
        }

        switch messageType {
        case .requestIdentities:
            requestIdentitiesAsync(slot: slot, channel: context.channel)
        case .signRequest:
            guard let keyBlob = reader.readString(),
                  let data = reader.readString(),
                  let flags = reader.readUInt32() else {
                complete(slot: slot, payload: Self.failurePayload)
                return
            }
            signAsync(slot: slot, keyBlob: keyBlob, data: data, flags: flags, channel: context.channel)
        case .extensionRequest:
            guard let nameData = reader.readString(),
                  let name = String(data: nameData, encoding: .utf8) else {
                complete(slot: slot, payload: Self.failurePayload)
                return
            }
            handleExtension(name: name, reader: &reader, slot: slot)
        default:
            complete(slot: slot, payload: Self.failurePayload)
        }
    }

    private func handleExtension(name: String, reader: inout AgentWireReader, slot: Int) {
        guard let extensionType = AgentExtension(rawValue: name) else {
            complete(slot: slot, payload: Self.failurePayload)
            return
        }

        switch extensionType {
        case .sessionBind:
            guard let hostKeyBlob = reader.readString(),
                  let sessionId = reader.readString(),
                  let signatureBlob = reader.readString(),
                  let isForwarding = reader.readBool() else {
                complete(slot: slot, payload: Self.failurePayload)
                return
            }

            do {
                try validateSessionBind(
                    hostKeyBlob: hostKeyBlob,
                    sessionId: sessionId,
                    signatureBlob: signatureBlob,
                    isForwarding: isForwarding
                )
                complete(slot: slot, payload: Self.successPayload)
            } catch {
                complete(slot: slot, payload: Self.failurePayload)
            }
        }
    }

    private func validateSessionBind(
        hostKeyBlob: Data,
        sessionId: Data,
        signatureBlob: Data,
        isForwarding: Bool
    ) throws {
        if authBound {
            throw AgentProtocolError.sessionBindFailed
        }
        if sessionBindings.contains(sessionId) {
            throw AgentProtocolError.sessionBindFailed
        }

        guard verifySessionSignature(
            hostKeyBlob: hostKeyBlob,
            sessionId: sessionId,
            signatureBlob: signatureBlob
        ) else {
            throw AgentProtocolError.sessionBindFailed
        }

        sessionBindings.insert(sessionId)
        if !isForwarding {
            authBound = true
        }
    }

    private func verifySessionSignature(hostKeyBlob: Data, sessionId: Data, signatureBlob: Data) -> Bool {
        guard let hostKey = parseHostKey(blob: hostKeyBlob) else { return false }
        guard let signature = parseSignature(blob: signatureBlob) else { return false }
        return hostKey.verify(signature: signature, data: sessionId)
    }

    private func requestIdentitiesAsync(slot: Int, channel: any Channel) {
        let provider = provider
        runningTasks[slot] = Task {
            let response: Data
            do {
                response = Self.encodeIdentities(try await provider.listIdentities())
            } catch {
                response = Self.failurePayload
            }
            channel.eventLoop.execute { self.finishTask(slot: slot, payload: response) }
        }
    }

    private func signAsync(slot: Int, keyBlob: Data, data: Data, flags: UInt32, channel: any Channel) {
        let provider = provider
        runningTasks[slot] = Task {
            let response: Data
            do {
                let signature = try await provider.sign(publicKey: keyBlob, data: data, flags: flags)
                response = Self.encodeSignature(signature)
            } catch {
                response = Self.failurePayload
            }
            channel.eventLoop.execute { self.finishTask(slot: slot, payload: response) }
        }
    }

    private static func encodeIdentities(_ identities: [AgentIdentity]) -> Data {
        var writer = AgentWireWriter()
        writer.writeByte(AgentMessageType.identitiesAnswer.rawValue)
        writer.writeUInt32(UInt32(identities.count))
        for identity in identities {
            writer.writeString(identity.publicKey)
            writer.writeString(identity.comment.data(using: .utf8) ?? Data())
        }
        return writer.data
    }

    private static func encodeSignature(_ signature: Data) -> Data {
        var writer = AgentWireWriter()
        writer.writeByte(AgentMessageType.signResponse.rawValue)
        writer.writeString(signature)
        return writer.data
    }

    private static func writeResponse(_ payload: Data, context: ChannelHandlerContext) {
        var buffer = context.channel.allocator.buffer(capacity: payload.count + 4)
        buffer.writeInteger(UInt32(payload.count))
        buffer.writeBytes(payload)
        context.writeAndFlush(NIOAny(buffer), promise: nil)
    }
}

private enum ParsedHostKey {
    case ed25519(Curve25519.Signing.PublicKey)
    case ecdsaP256(P256.Signing.PublicKey)
    case ecdsaP384(P384.Signing.PublicKey)
    case ecdsaP521(P521.Signing.PublicKey)
    case rsa(RSAKeyMaterial)

    func verify(signature: ParsedSignature, data: Data) -> Bool {
        switch (self, signature) {
        case (.ed25519(let key), .ed25519(let sig)):
            return key.isValidSignature(sig, for: data)
        case (.ecdsaP256(let key), .ecdsaP256(let sig)):
            return key.isValidSignature(sig, for: data)
        case (.ecdsaP384(let key), .ecdsaP384(let sig)):
            return key.isValidSignature(sig, for: data)
        case (.ecdsaP521(let key), .ecdsaP521(let sig)):
            return key.isValidSignature(sig, for: data)
        case (.rsa(let key), .rsa(let signature, let algorithm)):
            return verifyRSASignature(
                signature: signature,
                algorithm: algorithm,
                key: key,
                data: data
            )
        default:
            return false
        }
    }
}

private enum ParsedSignature {
    case ed25519(Data)
    case ecdsaP256(P256.Signing.ECDSASignature)
    case ecdsaP384(P384.Signing.ECDSASignature)
    case ecdsaP521(P521.Signing.ECDSASignature)
    case rsa(Data, RSAAgentAlgorithm)
}

private struct RSAKeyMaterial {
    let modulus: Data
    let publicExponent: Data
}

private enum RSAAgentAlgorithm {
    case sshRsa
    case rsaSha256
    case rsaSha512
}

private func parseHostKey(blob: Data) -> ParsedHostKey? {
    var reader = AgentWireReader(blob)
    guard let typeData = reader.readString(),
          let type = String(data: typeData, encoding: .utf8) else {
        return nil
    }

    switch type {
    case "ssh-ed25519":
        guard let keyData = reader.readString() else { return nil }
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else { return nil }
        return .ed25519(key)
    case "ecdsa-sha2-nistp256":
        guard let curveData = reader.readString(),
              let curveName = String(data: curveData, encoding: .utf8),
              curveName == "nistp256",
              let keyData = reader.readString() else { return nil }
        guard let key = try? P256.Signing.PublicKey(x963Representation: keyData) else { return nil }
        return .ecdsaP256(key)
    case "ecdsa-sha2-nistp384":
        guard let curveData = reader.readString(),
              let curveName = String(data: curveData, encoding: .utf8),
              curveName == "nistp384",
              let keyData = reader.readString() else { return nil }
        guard let key = try? P384.Signing.PublicKey(x963Representation: keyData) else { return nil }
        return .ecdsaP384(key)
    case "ecdsa-sha2-nistp521":
        guard let curveData = reader.readString(),
              let curveName = String(data: curveData, encoding: .utf8),
              curveName == "nistp521",
              let keyData = reader.readString() else { return nil }
        guard let key = try? P521.Signing.PublicKey(x963Representation: keyData) else { return nil }
        return .ecdsaP521(key)
    case "ssh-rsa", "rsa-sha2-256", "rsa-sha2-512":
        guard let publicExponent = reader.readString(),
              let modulus = reader.readString() else { return nil }
        return .rsa(RSAKeyMaterial(modulus: modulus, publicExponent: publicExponent))
    default:
        return nil
    }
}

private func parseSignature(blob: Data) -> ParsedSignature? {
    var reader = AgentWireReader(blob)
    guard let typeData = reader.readString(),
          let type = String(data: typeData, encoding: .utf8),
          let sigData = reader.readString() else {
        return nil
    }

    switch type {
    case "ssh-ed25519":
        return .ed25519(sigData)
    case "ecdsa-sha2-nistp256":
        return parseECDSASignatureP256(sigData)
    case "ecdsa-sha2-nistp384":
        return parseECDSASignatureP384(sigData)
    case "ecdsa-sha2-nistp521":
        return parseECDSASignatureP521(sigData)
    case "ssh-rsa":
        return .rsa(sigData, .sshRsa)
    case "rsa-sha2-256":
        return .rsa(sigData, .rsaSha256)
    case "rsa-sha2-512":
        return .rsa(sigData, .rsaSha512)
    default:
        return nil
    }
}

private func parseECDSASignatureP256(_ data: Data) -> ParsedSignature? {
    var reader = AgentWireReader(data)
    guard let r = reader.readString(),
          let s = reader.readString() else { return nil }
    let rBytes = normalizeMPInt(r, size: 32)
    let sBytes = normalizeMPInt(s, size: 32)
    let raw = rBytes + sBytes
    guard let sig = try? P256.Signing.ECDSASignature(rawRepresentation: raw) else { return nil }
    return .ecdsaP256(sig)
}

private func parseECDSASignatureP384(_ data: Data) -> ParsedSignature? {
    var reader = AgentWireReader(data)
    guard let r = reader.readString(),
          let s = reader.readString() else { return nil }
    let rBytes = normalizeMPInt(r, size: 48)
    let sBytes = normalizeMPInt(s, size: 48)
    let raw = rBytes + sBytes
    guard let sig = try? P384.Signing.ECDSASignature(rawRepresentation: raw) else { return nil }
    return .ecdsaP384(sig)
}

private func parseECDSASignatureP521(_ data: Data) -> ParsedSignature? {
    var reader = AgentWireReader(data)
    guard let r = reader.readString(),
          let s = reader.readString() else { return nil }
    let rBytes = normalizeMPInt(r, size: 66)
    let sBytes = normalizeMPInt(s, size: 66)
    let raw = rBytes + sBytes
    guard let sig = try? P521.Signing.ECDSASignature(rawRepresentation: raw) else { return nil }
    return .ecdsaP521(sig)
}

private func normalizeMPInt(_ data: Data, size: Int) -> Data {
    var bytes = [UInt8](data)
    while bytes.first == 0 && bytes.count > 1 {
        bytes.removeFirst()
    }
    if bytes.count < size {
        let padding = Array(repeating: UInt8(0), count: size - bytes.count)
        bytes = padding + bytes
    }
    if bytes.count > size {
        bytes = Array(bytes.suffix(size))
    }
    return Data(bytes)
}

private func verifyRSASignature(
    signature: Data,
    algorithm: RSAAgentAlgorithm,
    key: RSAKeyMaterial,
    data: Data
) -> Bool {
    do {
        let publicKey = try _RSA.Signing.PublicKey(n: key.modulus, e: key.publicExponent)
        let rsaSignature = _RSA.Signing.RSASignature(rawRepresentation: signature)

        switch algorithm {
        case .sshRsa:
            let digest = Insecure.SHA1.hash(data: data)
            return publicKey.isValidSignature(rsaSignature, for: digest, padding: .insecurePKCS1v1_5)
        case .rsaSha256:
            let digest = SHA256.hash(data: data)
            return publicKey.isValidSignature(rsaSignature, for: digest, padding: .insecurePKCS1v1_5)
        case .rsaSha512:
            let digest = SHA512.hash(data: data)
            return publicKey.isValidSignature(rsaSignature, for: digest, padding: .insecurePKCS1v1_5)
        }
    } catch {
        return false
    }
}
