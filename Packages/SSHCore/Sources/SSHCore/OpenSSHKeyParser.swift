import Foundation
import NIOCore
import Crypto
@preconcurrency import NIOSSH

public enum OpenSSHKeyParserError: LocalizedError {
    case invalidFormat
    case unsupportedCipher
    case invalidKeyType
    case invalidKeyData
    case encryptedKeyUnsupported

    public var errorDescription: String? {
        switch self {
        case .invalidFormat:
            return "Invalid OpenSSH private key format."
        case .unsupportedCipher:
            return "Unsupported OpenSSH key cipher."
        case .invalidKeyType:
            return "Unsupported key type in OpenSSH key."
        case .invalidKeyData:
            return "OpenSSH key data is invalid."
        case .encryptedKeyUnsupported:
            return "Encrypted OpenSSH keys are not supported yet."
        }
    }
}

public struct OpenSSHPrivateKeyParser {
    public static func parse(_ data: Data, passphrase: String?) throws -> NIOSSHPrivateKey {
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return try parse(text, passphrase: passphrase)
    }

    public static func parse(_ text: String, passphrase: String?) throws -> NIOSSHPrivateKey {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----") else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        if passphrase != nil {
            throw OpenSSHKeyParserError.encryptedKeyUnsupported
        }

        let base64Payload = trimmed
            .replacingOccurrences(of: "-----BEGIN OPENSSH PRIVATE KEY-----", with: "")
            .replacingOccurrences(of: "-----END OPENSSH PRIVATE KEY-----", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")

        guard let raw = Data(base64Encoded: base64Payload) else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        var buffer = ByteBuffer(data: raw)
        guard buffer.readString(length: "openssh-key-v1".utf8.count) == "openssh-key-v1",
              buffer.readInteger(as: UInt8.self) == 0x00 else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        guard let cipherName = buffer.readSSHStringAsString(),
              let _ = buffer.readSSHStringAsString(),
              let _ = buffer.readSSHString() else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        if cipherName != "none" {
            throw OpenSSHKeyParserError.encryptedKeyUnsupported
        }

        guard let numberOfKeys = buffer.readInteger(as: UInt32.self), numberOfKeys == 1 else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        guard let _ = buffer.readSSHString(),
              var privateKeyBuffer = buffer.readSSHStringBuffer() else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        guard let check1 = privateKeyBuffer.readInteger(as: UInt32.self),
              let check2 = privateKeyBuffer.readInteger(as: UInt32.self),
              check1 == check2 else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        guard let keyType = privateKeyBuffer.readSSHStringAsString() else {
            throw OpenSSHKeyParserError.invalidKeyType
        }

        switch keyType {
        case "ssh-ed25519":
            return try parseEd25519(from: &privateKeyBuffer)
        case "ecdsa-sha2-nistp256":
            return try parseECDSA(from: &privateKeyBuffer, curve: .p256)
        case "ecdsa-sha2-nistp384":
            return try parseECDSA(from: &privateKeyBuffer, curve: .p384)
        case "ecdsa-sha2-nistp521":
            return try parseECDSA(from: &privateKeyBuffer, curve: .p521)
        default:
            throw OpenSSHKeyParserError.invalidKeyType
        }
    }

    private static func parseEd25519(from buffer: inout ByteBuffer) throws -> NIOSSHPrivateKey {
        guard let _ = buffer.readSSHString(),
              let privateKeyData = buffer.readSSHString() else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        guard privateKeyData.count >= 32 else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        let seed = Data(privateKeyData.prefix(32))
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        return NIOSSHPrivateKey(ed25519Key: key)
    }

    fileprivate enum ECDSACurve {
        case p256
        case p384
        case p521

        var curveName: String {
            switch self {
            case .p256: return "nistp256"
            case .p384: return "nistp384"
            case .p521: return "nistp521"
            }
        }

        var keySize: Int {
            switch self {
            case .p256: return 32
            case .p384: return 48
            case .p521: return 66
            }
        }
    }

    private static func parseECDSA(from buffer: inout ByteBuffer, curve: ECDSACurve) throws -> NIOSSHPrivateKey {
        guard let curveName = buffer.readSSHStringAsString(), curveName == curve.curveName else {
            throw OpenSSHKeyParserError.invalidKeyData
        }
        guard let _ = buffer.readSSHString(),
              let privateKeyMPInt = buffer.readSSHString() else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        let raw = normalizeBigInt(privateKeyMPInt, to: curve.keySize)

        switch curve {
        case .p256:
            let key = try P256.Signing.PrivateKey(rawRepresentation: raw)
            return NIOSSHPrivateKey(p256Key: key)
        case .p384:
            let key = try P384.Signing.PrivateKey(rawRepresentation: raw)
            return NIOSSHPrivateKey(p384Key: key)
        case .p521:
            let key = try P521.Signing.PrivateKey(rawRepresentation: raw)
            return NIOSSHPrivateKey(p521Key: key)
        }
    }

    fileprivate static func normalizeBigInt(_ data: Data, to size: Int) -> Data {
        var bytes = [UInt8](data)
        while bytes.first == 0 && bytes.count > 1 {
            bytes.removeFirst()
        }
        if bytes.count < size {
            let padding = Array(repeating: UInt8(0), count: size - bytes.count)
            bytes = padding + bytes
        }
        return Data(bytes.prefix(size))
    }
}

public enum SSHKeySigner {
    case ed25519(Curve25519.Signing.PrivateKey)
    case ecdsaP256(P256.Signing.PrivateKey)
    case ecdsaP384(P384.Signing.PrivateKey)
    case ecdsaP521(P521.Signing.PrivateKey)

    public func publicKeyBlob() throws -> Data {
        var writer = SSHWireWriter()
        switch self {
        case .ed25519(let key):
            writer.writeString("ssh-ed25519".utf8)
            writer.writeString(key.publicKey.rawRepresentation)
        case .ecdsaP256(let key):
            writer.writeString("ecdsa-sha2-nistp256".utf8)
            writer.writeString("nistp256".utf8)
            writer.writeString(key.publicKey.x963Representation)
        case .ecdsaP384(let key):
            writer.writeString("ecdsa-sha2-nistp384".utf8)
            writer.writeString("nistp384".utf8)
            writer.writeString(key.publicKey.x963Representation)
        case .ecdsaP521(let key):
            writer.writeString("ecdsa-sha2-nistp521".utf8)
            writer.writeString("nistp521".utf8)
            writer.writeString(key.publicKey.x963Representation)
        }
        return writer.data
    }

    public func sign(data: Data) throws -> Data {
        var writer = SSHWireWriter()
        switch self {
        case .ed25519(let key):
            let signature = try key.signature(for: data)
            writer.writeString("ssh-ed25519".utf8)
            writer.writeString(signature)
        case .ecdsaP256(let key):
            let signature = try key.signature(for: data)
            writer.writeString("ecdsa-sha2-nistp256".utf8)
            writer.writeString(encodeECDSASignature(signature.rawRepresentation, partSize: 32))
        case .ecdsaP384(let key):
            let signature = try key.signature(for: data)
            writer.writeString("ecdsa-sha2-nistp384".utf8)
            writer.writeString(encodeECDSASignature(signature.rawRepresentation, partSize: 48))
        case .ecdsaP521(let key):
            let signature = try key.signature(for: data)
            writer.writeString("ecdsa-sha2-nistp521".utf8)
            writer.writeString(encodeECDSASignature(signature.rawRepresentation, partSize: 66))
        }
        return writer.data
    }
}

public extension OpenSSHPrivateKeyParser {
    static func parseSigner(_ data: Data, passphrase: String?) throws -> SSHKeySigner {
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return try parseSigner(text, passphrase: passphrase)
    }

    static func parseSigner(_ text: String, passphrase: String?) throws -> SSHKeySigner {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----") else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        if passphrase != nil {
            throw OpenSSHKeyParserError.encryptedKeyUnsupported
        }

        let base64Payload = trimmed
            .replacingOccurrences(of: "-----BEGIN OPENSSH PRIVATE KEY-----", with: "")
            .replacingOccurrences(of: "-----END OPENSSH PRIVATE KEY-----", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")

        guard let raw = Data(base64Encoded: base64Payload) else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        var buffer = ByteBuffer(data: raw)
        guard buffer.readString(length: "openssh-key-v1".utf8.count) == "openssh-key-v1",
              buffer.readInteger(as: UInt8.self) == 0x00 else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        guard let cipherName = buffer.readSSHStringAsString(),
              let _ = buffer.readSSHStringAsString(),
              let _ = buffer.readSSHString() else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        if cipherName != "none" {
            throw OpenSSHKeyParserError.encryptedKeyUnsupported
        }

        guard let numberOfKeys = buffer.readInteger(as: UInt32.self), numberOfKeys == 1 else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        guard let _ = buffer.readSSHString(),
              var privateKeyBuffer = buffer.readSSHStringBuffer() else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        guard let check1 = privateKeyBuffer.readInteger(as: UInt32.self),
              let check2 = privateKeyBuffer.readInteger(as: UInt32.self),
              check1 == check2 else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        guard let keyType = privateKeyBuffer.readSSHStringAsString() else {
            throw OpenSSHKeyParserError.invalidKeyType
        }

        switch keyType {
        case "ssh-ed25519":
            guard let _ = privateKeyBuffer.readSSHString(),
                  let privateKeyData = privateKeyBuffer.readSSHString(),
                  privateKeyData.count >= 32 else {
                throw OpenSSHKeyParserError.invalidKeyData
            }
            let seed = Data(privateKeyData.prefix(32))
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
            return .ed25519(key)
        case "ecdsa-sha2-nistp256":
            return try parseECDSASigner(from: &privateKeyBuffer, curve: .p256)
        case "ecdsa-sha2-nistp384":
            return try parseECDSASigner(from: &privateKeyBuffer, curve: .p384)
        case "ecdsa-sha2-nistp521":
            return try parseECDSASigner(from: &privateKeyBuffer, curve: .p521)
        default:
            throw OpenSSHKeyParserError.invalidKeyType
        }
    }
}

private func parseECDSASigner(from buffer: inout ByteBuffer, curve: OpenSSHPrivateKeyParser.ECDSACurve) throws -> SSHKeySigner {
    guard let curveName = buffer.readSSHStringAsString(), curveName == curve.curveName else {
        throw OpenSSHKeyParserError.invalidKeyData
    }
    guard let _ = buffer.readSSHString(),
          let privateKeyMPInt = buffer.readSSHString() else {
        throw OpenSSHKeyParserError.invalidKeyData
    }

    let raw = OpenSSHPrivateKeyParser.normalizeBigInt(privateKeyMPInt, to: curve.keySize)
    switch curve {
    case .p256:
        let key = try P256.Signing.PrivateKey(rawRepresentation: raw)
        return .ecdsaP256(key)
    case .p384:
        let key = try P384.Signing.PrivateKey(rawRepresentation: raw)
        return .ecdsaP384(key)
    case .p521:
        let key = try P521.Signing.PrivateKey(rawRepresentation: raw)
        return .ecdsaP521(key)
    }
}

private func encodeECDSASignature(_ raw: Data, partSize: Int) -> Data {
    let r = raw.prefix(partSize)
    let s = raw.suffix(partSize)
    var writer = SSHWireWriter()
    writer.writeString(encodeMPInt(Data(r)))
    writer.writeString(encodeMPInt(Data(s)))
    return writer.data
}

private func encodeMPInt(_ data: Data) -> Data {
    var bytes = [UInt8](data)
    while bytes.first == 0 && bytes.count > 1 {
        bytes.removeFirst()
    }
    if let first = bytes.first, first & 0x80 != 0 {
        bytes.insert(0, at: 0)
    }
    return Data(bytes)
}

private struct SSHWireWriter {
    private(set) var data = Data()

    mutating func writeUInt32(_ value: UInt32) {
        var bigEndian = value.bigEndian
        data.append(Data(bytes: &bigEndian, count: MemoryLayout<UInt32>.size))
    }

    mutating func writeString<S: Collection>(_ bytes: S) where S.Element == UInt8 {
        writeUInt32(UInt32(bytes.count))
        data.append(contentsOf: bytes)
    }

    mutating func writeString(_ dataValue: Data) {
        writeUInt32(UInt32(dataValue.count))
        data.append(dataValue)
    }
}

private extension ByteBuffer {
    mutating func readSSHString() -> Data? {
        guard let length = readInteger(as: UInt32.self) else { return nil }
        return readData(length: Int(length))
    }

    mutating func readSSHStringAsString() -> String? {
        guard let data = readSSHString() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    mutating func readSSHStringBuffer() -> ByteBuffer? {
        guard let length = readInteger(as: UInt32.self) else { return nil }
        return readSlice(length: Int(length)).map { ByteBuffer(buffer: $0) }
    }
}
