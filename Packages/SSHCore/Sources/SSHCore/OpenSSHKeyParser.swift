import Foundation
import NIOCore
import Crypto
import CryptoExtras
@preconcurrency import NIOSSH

public enum OpenSSHKeyParserError: LocalizedError {
    case invalidFormat
    case unsupportedCipher
    case invalidKeyType
    case invalidKeyData
    case encryptedKeyUnsupported
    case unsupportedKDFRounds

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
            return "Passphrase required for encrypted OpenSSH keys."
        case .unsupportedKDFRounds:
            return "This OpenSSH key asks for an unreasonable number of key-derivation rounds and was rejected."
        }
    }
}

public struct OpenSSHPublicKeyInfo: Sendable {
    public let type: String
    public let data: Data

    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }
}

public struct OpenSSHSecurityKeyInfo: Equatable, Sendable {
    public let type: String
    public let publicKey: Data
    public let application: String
    public let flags: UInt8
    public let keyHandle: Data
    public let reserved: Data
    public let curveName: String?

    public init(
        type: String,
        publicKey: Data,
        application: String,
        flags: UInt8,
        keyHandle: Data,
        reserved: Data,
        curveName: String? = nil
    ) {
        self.type = type
        self.publicKey = publicKey
        self.application = application
        self.flags = flags
        self.keyHandle = keyHandle
        self.reserved = reserved
        self.curveName = curveName
    }
}

public enum OpenSSHSecurityKeyAlgorithm: UInt32, Equatable, Sendable {
    case ecdsaP256 = 0
    case ed25519 = 1
}

public struct OpenSSHSecurityKeyFlags: OptionSet, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let userPresenceRequired = OpenSSHSecurityKeyFlags(rawValue: 0x01)
    public static let userVerificationRequired = OpenSSHSecurityKeyFlags(rawValue: 0x04)
    public static let residentKey = OpenSSHSecurityKeyFlags(rawValue: 0x20)
}

public struct OpenSSHSecurityKeySignRequest: Equatable, Sendable {
    public let algorithm: OpenSSHSecurityKeyAlgorithm
    public let application: String
    public let keyHandle: Data
    public let flags: OpenSSHSecurityKeyFlags
    public let message: Data

    public init(
        algorithm: OpenSSHSecurityKeyAlgorithm,
        application: String,
        keyHandle: Data,
        flags: OpenSSHSecurityKeyFlags,
        message: Data
    ) {
        self.algorithm = algorithm
        self.application = application
        self.keyHandle = keyHandle
        self.flags = flags
        self.message = message
    }

    public init(keyInfo: OpenSSHSecurityKeyInfo, message: Data) throws {
        guard let algorithm = keyInfo.algorithm else {
            throw OpenSSHKeyParserError.invalidKeyType
        }
        self.init(
            algorithm: algorithm,
            application: keyInfo.application,
            keyHandle: keyInfo.keyHandle,
            flags: OpenSSHSecurityKeyFlags(rawValue: keyInfo.flags),
            message: message
        )
    }
}

public enum OpenSSHSecurityKeySignatureMaterial: Equatable, Sendable {
    case ed25519(Data)
    case ecdsaP256RFC5656(Data)
    case ecdsaP256RawRS(Data)
}

public struct OpenSSHSecurityKeySignResponse: Equatable, Sendable {
    public let signature: OpenSSHSecurityKeySignatureMaterial
    public let flags: UInt8
    public let counter: UInt32

    public init(
        signature: OpenSSHSecurityKeySignatureMaterial,
        flags: UInt8,
        counter: UInt32
    ) {
        self.signature = signature
        self.flags = flags
        self.counter = counter
    }
}

public protocol OpenSSHSecurityKeySignProvider: Sendable {
    func sign(_ request: OpenSSHSecurityKeySignRequest) async throws -> OpenSSHSecurityKeySignResponse
}

public struct OpenSSHSecurityKeyChallengeSigner: Sendable {
    private let keyInfo: OpenSSHSecurityKeyInfo
    private let provider: any OpenSSHSecurityKeySignProvider

    public init(
        keyInfo: OpenSSHSecurityKeyInfo,
        provider: any OpenSSHSecurityKeySignProvider
    ) {
        self.keyInfo = keyInfo
        self.provider = provider
    }

    public func sign(message: Data) async throws -> Data {
        let request = try OpenSSHSecurityKeySignRequest(keyInfo: keyInfo, message: message)
        let response = try await provider.sign(request)
        return try OpenSSHSecurityKeySignatureEncoder.encode(
            keyInfo: keyInfo,
            signature: response.signature,
            flags: response.flags,
            counter: response.counter
        )
    }
}

public enum OpenSSHSecurityKeySignatureEncoder {
    public static func encode(
        keyInfo: OpenSSHSecurityKeyInfo,
        signature: OpenSSHSecurityKeySignatureMaterial,
        flags: UInt8,
        counter: UInt32
    ) throws -> Data {
        var writer = SSHWireWriter()
        switch (keyInfo.algorithm, signature) {
        case (.some(.ed25519), .ed25519(let value)):
            writer.writeString("sk-ssh-ed25519@openssh.com".utf8)
            writer.writeString(value)
        case (.some(.ecdsaP256), .ecdsaP256RFC5656(let value)):
            writer.writeString("sk-ecdsa-sha2-nistp256@openssh.com".utf8)
            writer.writeString(value)
        case (.some(.ecdsaP256), .ecdsaP256RawRS(let value)):
            guard value.count == 64 else {
                throw OpenSSHKeyParserError.invalidKeyData
            }
            writer.writeString("sk-ecdsa-sha2-nistp256@openssh.com".utf8)
            writer.writeString(encodeECDSASignature(value, partSize: 32))
        case (.none, _):
            throw OpenSSHKeyParserError.invalidKeyType
        default:
            throw OpenSSHKeyParserError.invalidKeyData
        }
        writer.writeUInt8(flags)
        writer.writeUInt32(counter)
        return writer.data
    }
}

public extension OpenSSHSecurityKeyInfo {
    var algorithm: OpenSSHSecurityKeyAlgorithm? {
        switch type {
        case "sk-ecdsa-sha2-nistp256@openssh.com":
            return .ecdsaP256
        case "sk-ssh-ed25519@openssh.com":
            return .ed25519
        default:
            return nil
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
        let parsed = try parseKeyMaterial(from: text, passphrase: passphrase)
        return preferredPrivateKey(from: parsed)
    }

    public static func parseKeyVariants(_ data: Data, passphrase: String?) throws -> [NIOSSHPrivateKey] {
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return try parseKeyVariants(text, passphrase: passphrase)
    }

    public static func parseKeyVariants(_ text: String, passphrase: String?) throws -> [NIOSSHPrivateKey] {
        let parsed = try parseKeyMaterial(from: text, passphrase: passphrase)
        return privateKeys(from: parsed)
    }

    public static func publicKeyInfo(_ data: Data) throws -> OpenSSHPublicKeyInfo {
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return try publicKeyInfo(text)
    }

    public static func publicKeyInfo(_ text: String) throws -> OpenSSHPublicKeyInfo {
        let header = try parseHeader(from: text)
        guard header.publicKeys.count == 1,
              let publicKeyData = header.publicKeys.first else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        guard let keyType = readKeyType(from: publicKeyData) else {
            throw OpenSSHKeyParserError.invalidKeyData
        }
        return OpenSSHPublicKeyInfo(type: keyType, data: publicKeyData)
    }

    public static func securityKeyInfo(_ data: Data, passphrase: String?) throws -> OpenSSHSecurityKeyInfo {
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return try securityKeyInfo(text, passphrase: passphrase)
    }

    public static func securityKeyInfo(_ text: String, passphrase: String?) throws -> OpenSSHSecurityKeyInfo {
        var privateKeyBuffer = try parsePrivateKeyBuffer(from: text, passphrase: passphrase)
        guard let keyType = privateKeyBuffer.readSSHStringAsString() else {
            throw OpenSSHKeyParserError.invalidKeyType
        }
        switch keyType {
        case "sk-ecdsa-sha2-nistp256@openssh.com":
            guard let curveName = privateKeyBuffer.readSSHStringAsString(),
                  let publicKey = privateKeyBuffer.readSSHString(),
                  let application = privateKeyBuffer.readSSHStringAsString(),
                  let flags = privateKeyBuffer.readInteger(as: UInt8.self),
                  let keyHandle = privateKeyBuffer.readSSHString(),
                  let reserved = privateKeyBuffer.readSSHString()
            else {
                throw OpenSSHKeyParserError.invalidKeyData
            }
            return OpenSSHSecurityKeyInfo(
                type: keyType,
                publicKey: publicKey,
                application: application,
                flags: flags,
                keyHandle: keyHandle,
                reserved: reserved,
                curveName: curveName
            )
        case "sk-ssh-ed25519@openssh.com":
            guard let publicKey = privateKeyBuffer.readSSHString(),
                  let application = privateKeyBuffer.readSSHStringAsString(),
                  let flags = privateKeyBuffer.readInteger(as: UInt8.self),
                  let keyHandle = privateKeyBuffer.readSSHString(),
                  let reserved = privateKeyBuffer.readSSHString()
            else {
                throw OpenSSHKeyParserError.invalidKeyData
            }
            return OpenSSHSecurityKeyInfo(
                type: keyType,
                publicKey: publicKey,
                application: application,
                flags: flags,
                keyHandle: keyHandle,
                reserved: reserved
            )
        default:
            throw OpenSSHKeyParserError.invalidKeyType
        }
    }

    public static func isEncrypted(_ data: Data) throws -> Bool {
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return try isEncrypted(text)
    }

    public static func isEncrypted(_ text: String) throws -> Bool {
        let header = try parseHeader(from: text)
        return header.cipherName != "none"
    }

    private enum ParsedKeyMaterial {
        case ed25519(Curve25519.Signing.PrivateKey)
        case ecdsaP256(P256.Signing.PrivateKey)
        case ecdsaP384(P384.Signing.PrivateKey)
        case ecdsaP521(P521.Signing.PrivateKey)
        case rsa(RSAKeyMaterial)
    }

    private struct OpenSSHKeyHeader {
        let cipherName: String
        let kdfName: String
        let kdfOptions: Data
        let publicKeys: [Data]
        let privateKeyData: Data
    }

    private struct CipherInfo {
        let name: String
        let keyLength: Int
        let ivLength: Int

        static func info(for name: String) -> CipherInfo? {
            switch name {
            case "aes128-ctr":
                return CipherInfo(name: name, keyLength: 16, ivLength: 16)
            case "aes256-ctr":
                return CipherInfo(name: name, keyLength: 32, ivLength: 16)
            default:
                return nil
            }
        }
    }

    private struct BcryptOptions {
        let salt: Data
        let rounds: UInt32
    }

    private static func parseHeader(from text: String) throws -> OpenSSHKeyHeader {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----") else {
            throw OpenSSHKeyParserError.invalidFormat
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
              let kdfName = buffer.readSSHStringAsString(),
              let kdfOptions = buffer.readSSHString() else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        // OpenSSH itself only writes and reads one key per file. Reject anything
        // else before it can size an allocation or drive a loop.
        guard let numberOfKeys = buffer.readInteger(as: UInt32.self), numberOfKeys == 1 else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        var publicKeys: [Data] = []
        publicKeys.reserveCapacity(Int(numberOfKeys))
        for _ in 0..<numberOfKeys {
            guard let publicKey = buffer.readSSHString() else {
                throw OpenSSHKeyParserError.invalidFormat
            }
            publicKeys.append(publicKey)
        }

        guard let privateKeyData = buffer.readSSHString() else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        return OpenSSHKeyHeader(
            cipherName: cipherName,
            kdfName: kdfName,
            kdfOptions: kdfOptions,
            publicKeys: publicKeys,
            privateKeyData: privateKeyData
        )
    }

    private static func parseBcryptOptions(from data: Data) throws -> BcryptOptions {
        var buffer = ByteBuffer(data: data)
        guard let salt = buffer.readSSHString(),
              let rounds = buffer.readInteger(as: UInt32.self) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        guard rounds >= 1, rounds <= BcryptKDF.maximumRounds else {
            throw OpenSSHKeyParserError.unsupportedKDFRounds
        }
        return BcryptOptions(salt: salt, rounds: rounds)
    }

    private static func readKeyType(from publicKeyData: Data) -> String? {
        var buffer = ByteBuffer(data: publicKeyData)
        return buffer.readSSHStringAsString()
    }

    private static func parseKeyMaterial(from text: String, passphrase: String?) throws -> ParsedKeyMaterial {
        var privateKeyBuffer = try parsePrivateKeyBuffer(from: text, passphrase: passphrase)
        guard let keyType = privateKeyBuffer.readSSHStringAsString() else {
            throw OpenSSHKeyParserError.invalidKeyType
        }

        switch keyType {
        case "ssh-ed25519":
            return .ed25519(try parseEd25519Key(from: &privateKeyBuffer))
        case "ecdsa-sha2-nistp256":
            return try parseECDSAKey(from: &privateKeyBuffer, curve: .p256)
        case "ecdsa-sha2-nistp384":
            return try parseECDSAKey(from: &privateKeyBuffer, curve: .p384)
        case "ecdsa-sha2-nistp521":
            return try parseECDSAKey(from: &privateKeyBuffer, curve: .p521)
        case "ssh-rsa":
            return .rsa(try parseRSAKey(from: &privateKeyBuffer))
        default:
            throw OpenSSHKeyParserError.invalidKeyType
        }
    }

    private static func parsePrivateKeyBuffer(from text: String, passphrase: String?) throws -> ByteBuffer {
        let header = try parseHeader(from: text)
        if header.cipherName != "none", passphrase == nil {
            throw OpenSSHKeyParserError.encryptedKeyUnsupported
        }

        guard header.publicKeys.count == 1 else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        let privateKeyData: Data
        switch header.cipherName {
        case "none":
            guard header.kdfName == "none" else {
                throw OpenSSHKeyParserError.unsupportedCipher
            }
            privateKeyData = header.privateKeyData
        default:
            guard let cipher = CipherInfo.info(for: header.cipherName),
                  header.kdfName == "bcrypt" else {
                throw OpenSSHKeyParserError.unsupportedCipher
            }
            guard let passphrase else {
                throw OpenSSHKeyParserError.encryptedKeyUnsupported
            }

            let options = try parseBcryptOptions(from: header.kdfOptions)
            let passwordData = Data(passphrase.utf8)
            let keyMaterial: Data
            do {
                keyMaterial = try BcryptKDF.deriveKey(
                    password: passwordData,
                    salt: options.salt,
                    rounds: options.rounds,
                    length: cipher.keyLength + cipher.ivLength
                )
            } catch BcryptKDFError.tooManyRounds {
                throw OpenSSHKeyParserError.unsupportedKDFRounds
            }
            let key = keyMaterial.prefix(cipher.keyLength)
            let iv = keyMaterial.suffix(cipher.ivLength)
            let nonce = try AES._CTR.Nonce(nonceBytes: iv)
            privateKeyData = try AES._CTR.decrypt(header.privateKeyData, using: SymmetricKey(data: key), nonce: nonce)
        }

        var privateKeyBuffer = ByteBuffer(data: privateKeyData)

        guard let check1 = privateKeyBuffer.readInteger(as: UInt32.self),
              let check2 = privateKeyBuffer.readInteger(as: UInt32.self),
              check1 == check2 else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        return privateKeyBuffer
    }

    private static func privateKeys(from parsed: ParsedKeyMaterial) -> [NIOSSHPrivateKey] {
        switch parsed {
        case .ed25519(let key):
            return [NIOSSHPrivateKey(ed25519Key: key)]
        case .ecdsaP256(let key):
            return [NIOSSHPrivateKey(p256Key: key)]
        case .ecdsaP384(let key):
            return [NIOSSHPrivateKey(p384Key: key)]
        case .ecdsaP521(let key):
            return [NIOSSHPrivateKey(p521Key: key)]
        case .rsa(let material):
            return RSAKeySupport.privateKeys(from: material)
        }
    }

    private static func preferredPrivateKey(from parsed: ParsedKeyMaterial) -> NIOSSHPrivateKey {
        switch parsed {
        case .ed25519(let key):
            return NIOSSHPrivateKey(ed25519Key: key)
        case .ecdsaP256(let key):
            return NIOSSHPrivateKey(p256Key: key)
        case .ecdsaP384(let key):
            return NIOSSHPrivateKey(p384Key: key)
        case .ecdsaP521(let key):
            return NIOSSHPrivateKey(p521Key: key)
        case .rsa(let material):
            return RSAKeySupport.preferredPrivateKey(from: material)
        }
    }

    private static func parseEd25519Key(from buffer: inout ByteBuffer) throws -> Curve25519.Signing.PrivateKey {
        guard let _ = buffer.readSSHString(),
              let privateKeyData = buffer.readSSHString() else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        guard privateKeyData.count >= 32 else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        let seed = Data(privateKeyData.prefix(32))
        return try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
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

    private static func parseECDSAKey(from buffer: inout ByteBuffer, curve: ECDSACurve) throws -> ParsedKeyMaterial {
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
            return .ecdsaP256(try P256.Signing.PrivateKey(rawRepresentation: raw))
        case .p384:
            return .ecdsaP384(try P384.Signing.PrivateKey(rawRepresentation: raw))
        case .p521:
            return .ecdsaP521(try P521.Signing.PrivateKey(rawRepresentation: raw))
        }
    }

    private static func parseRSAKey(from buffer: inout ByteBuffer) throws -> RSAKeyMaterial {
        guard let modulus = buffer.readSSHString(),
              let publicExponent = buffer.readSSHString(),
              let privateExponent = buffer.readSSHString(),
              let _ = buffer.readSSHString(),
              let prime1 = buffer.readSSHString(),
              let prime2 = buffer.readSSHString() else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        return RSAKeyMaterial(
            modulus: modulus,
            publicExponent: publicExponent,
            privateExponent: privateExponent,
            prime1: prime1,
            prime2: prime2
        )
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
    case rsa(RSAKeyMaterial)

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
        case .rsa(let material):
            writer.writeString("ssh-rsa".utf8)
            writer.writeString(encodeMPInt(material.publicExponent))
            writer.writeString(encodeMPInt(material.modulus))
        }
        return writer.data
    }

    public func sign(data: Data, rsaAlgorithm: RSAKeyAlgorithm? = nil) throws -> Data {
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
        case .rsa(let material):
            let algorithm = rsaAlgorithm ?? .rsaSha256
            let signature = try RSAKeySupport.sign(data: data, material: material, algorithm: algorithm)
            writer.writeString(algorithm.signaturePrefix.utf8)
            writer.writeString(signature)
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
        let parsed = try OpenSSHPrivateKeyParser.parseKeyMaterial(from: text, passphrase: passphrase)
        switch parsed {
        case .ed25519(let key):
            return .ed25519(key)
        case .ecdsaP256(let key):
            return .ecdsaP256(key)
        case .ecdsaP384(let key):
            return .ecdsaP384(key)
        case .ecdsaP521(let key):
            return .ecdsaP521(key)
        case .rsa(let material):
            return .rsa(material)
        }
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

    mutating func writeUInt8(_ value: UInt8) {
        data.append(value)
    }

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
