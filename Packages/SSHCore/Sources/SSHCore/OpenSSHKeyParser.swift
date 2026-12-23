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

/// A key file that was understood but cannot be used, with a text that says what to do.
public enum OpenSSHKeyFileError: LocalizedError, Equatable, Sendable {
    case wrongPassphrase
    case publicKeyMismatch
    case encryptedPEM
    case unsupportedRSAKeySize

    public var errorDescription: String? {
        switch self {
        case .wrongPassphrase:
            return "The passphrase did not unlock this key."
        case .publicKeyMismatch:
            return "The public and private parts of this key file do not belong together, so the file was damaged or changed."
        case .encryptedPEM:
            return "This key is encrypted in an older format that Termex can't open. "
                + "Run `ssh-keygen -p -f <file>` on a computer to rewrite it in OpenSSH format, then import it again."
        case .unsupportedRSAKeySize:
            return "Termex supports RSA keys from 2048 to 8192 bits."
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
    /// The largest RSA key file has a few kilobytes. Anything far above that is not a key.
    static let maximumKeyFileBytes = 256 * 1024

    private static let supportedKeyTypes: Set<String> = [
        "ssh-ed25519",
        "ecdsa-sha2-nistp256",
        "ecdsa-sha2-nistp384",
        "ecdsa-sha2-nistp521",
        "ssh-rsa",
        "sk-ssh-ed25519@openssh.com",
        "sk-ecdsa-sha2-nistp256@openssh.com",
    ]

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

    /// The public key as the file states it. In an encrypted file nothing proves that it belongs to the private key,
    /// so use `verifiedPublicKeyInfo` before a server is told to trust it.
    public static func publicKeyInfo(_ data: Data) throws -> OpenSSHPublicKeyInfo {
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return try publicKeyInfo(text)
    }

    public static func publicKeyInfo(_ text: String) throws -> OpenSSHPublicKeyInfo {
        if let pemKey = try parsePEMKey(from: text) {
            let publicKeyData = try signer(from: pemKey).publicKeyBlob()
            guard let keyType = readKeyType(from: publicKeyData) else {
                throw OpenSSHKeyParserError.invalidKeyData
            }
            return OpenSSHPublicKeyInfo(type: keyType, data: publicKeyData)
        }
        let header = try parseHeader(from: text)
        guard header.publicKeys.count == 1,
              let publicKeyData = header.publicKeys.first else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        guard let keyType = readKeyType(from: publicKeyData) else {
            throw OpenSSHKeyParserError.invalidKeyData
        }
        guard supportedKeyTypes.contains(keyType) else {
            throw OpenSSHKeyParserError.invalidKeyType
        }
        return OpenSSHPublicKeyInfo(type: keyType, data: publicKeyData)
    }

    /// The public key after a check that it belongs to the private key. An encrypted key needs its passphrase.
    public static func verifiedPublicKeyInfo(_ data: Data, passphrase: String?) throws -> OpenSSHPublicKeyInfo {
        let info = try publicKeyInfo(data)
        // Reading the private key throws when the two do not belong together.
        if info.type.hasPrefix("sk-") {
            _ = try securityKeyInfo(data, passphrase: passphrase)
        } else {
            _ = try parse(data, passphrase: passphrase)
        }
        return info
    }

    public static func securityKeyInfo(_ data: Data, passphrase: String?) throws -> OpenSSHSecurityKeyInfo {
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return try securityKeyInfo(text, passphrase: passphrase)
    }

    public static func securityKeyInfo(_ text: String, passphrase: String?) throws -> OpenSSHSecurityKeyInfo {
        let unlocked = try parsePrivateKeyBuffer(from: text, passphrase: passphrase)
        var privateKeyBuffer = unlocked.privateKey
        guard let keyType = privateKeyBuffer.readSSHStringAsString() else {
            throw OpenSSHKeyParserError.invalidKeyType
        }
        let info: OpenSSHSecurityKeyInfo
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
            info = OpenSSHSecurityKeyInfo(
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
            info = OpenSSHSecurityKeyInfo(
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

        var publicKeyBlob = SSHWireWriter()
        publicKeyBlob.writeString(info.type.utf8)
        if let curveName = info.curveName {
            publicKeyBlob.writeString(curveName.utf8)
        }
        publicKeyBlob.writeString(info.publicKey)
        publicKeyBlob.writeString(info.application.utf8)
        guard publicKeyBlob.data == unlocked.publicKey else {
            throw OpenSSHKeyFileError.publicKeyMismatch
        }
        return info
    }

    public static func isEncrypted(_ data: Data) throws -> Bool {
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return try isEncrypted(text)
    }

    public static func isEncrypted(_ text: String) throws -> Bool {
        if try parsePEMKey(from: text) != nil {
            return false
        }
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
        guard text.utf8.count <= maximumKeyFileBytes else {
            throw OpenSSHKeyParserError.invalidFormat
        }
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
        if let pemKey = try parsePEMKey(from: text) {
            return pemKey
        }
        let unlocked = try parsePrivateKeyBuffer(from: text, passphrase: passphrase)
        var privateKeyBuffer = unlocked.privateKey
        guard let keyType = privateKeyBuffer.readSSHStringAsString() else {
            throw OpenSSHKeyParserError.invalidKeyType
        }

        let parsed: ParsedKeyMaterial
        switch keyType {
        case "ssh-ed25519":
            parsed = .ed25519(try parseEd25519Key(from: &privateKeyBuffer))
        case "ecdsa-sha2-nistp256":
            parsed = try parseECDSAKey(from: &privateKeyBuffer, curve: .p256)
        case "ecdsa-sha2-nistp384":
            parsed = try parseECDSAKey(from: &privateKeyBuffer, curve: .p384)
        case "ecdsa-sha2-nistp521":
            parsed = try parseECDSAKey(from: &privateKeyBuffer, curve: .p521)
        case "ssh-rsa":
            parsed = .rsa(try parseRSAKey(from: &privateKeyBuffer))
        default:
            throw OpenSSHKeyParserError.invalidKeyType
        }

        // The public key is stored outside the encrypted part, so anyone who can write to the file can swap it.
        guard try signer(from: parsed).publicKeyBlob() == unlocked.publicKey else {
            throw OpenSSHKeyFileError.publicKeyMismatch
        }
        return parsed
    }

    /// PEM files as OpenSSL, cloud consoles and old versions of ssh-keygen write them.
    private enum PEMKeyFormat: String, CaseIterable {
        case pkcs1 = "RSA PRIVATE KEY"
        case sec1 = "EC PRIVATE KEY"
        case pkcs8 = "PRIVATE KEY"
        case encryptedPKCS8 = "ENCRYPTED PRIVATE KEY"
    }

    private enum PEMKeyAlgorithm {
        static let rsa: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]
        static let ellipticCurve: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]
        static let ed25519: [UInt8] = [0x2B, 0x65, 0x70]
    }

    /// The key in a PEM file, or nil when the text is not one. Such a file has no separate public key.
    private static func parsePEMKey(from text: String) throws -> ParsedKeyMaterial? {
        guard text.utf8.count <= maximumKeyFileBytes else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        for format in PEMKeyFormat.allCases {
            // Other blocks, such as the curve parameters, can come first.
            guard let begin = text.range(of: "-----BEGIN \(format.rawValue)-----"),
                  let end = text.range(of: "-----END \(format.rawValue)-----", range: begin.upperBound ..< text.endIndex) else {
                continue
            }
            let body = text[begin.upperBound ..< end.lowerBound]
            // Only encrypted keys have headers in front of the base64 text.
            guard format != .encryptedPKCS8, !body.contains("Proc-Type:") else {
                throw OpenSSHKeyFileError.encryptedPEM
            }
            guard let der = Data(base64Encoded: String(body.filter { !$0.isWhitespace })) else {
                throw OpenSSHKeyParserError.invalidFormat
            }
            let bytes = [UInt8](der)[...]
            switch format {
            case .pkcs1:
                return .rsa(try parsePKCS1Key(bytes))
            case .sec1:
                return try parseSEC1Key(bytes, curve: nil)
            case .pkcs8, .encryptedPKCS8:
                return try parsePKCS8Key(bytes)
            }
        }
        return nil
    }

    /// RFC 8017, appendix A.1.2.
    private static func parsePKCS1Key(_ der: ArraySlice<UInt8>) throws -> RSAKeyMaterial {
        var file = DERReader(der)
        var fields = DERReader(file.read(.sequence) ?? [])
        // Another version than 0 has more than two primes.
        guard fields.read(.integer) == [0],
              let modulus = fields.read(.integer),
              let publicExponent = fields.read(.integer),
              let privateExponent = fields.read(.integer),
              let prime1 = fields.read(.integer),
              let prime2 = fields.read(.integer) else {
            throw OpenSSHKeyParserError.invalidKeyData
        }
        let material = RSAKeyMaterial(
            modulus: Data(modulus),
            publicExponent: Data(publicExponent),
            privateExponent: Data(privateExponent),
            prime1: Data(prime1),
            prime2: Data(prime2)
        )
        try RSAKeySupport.checkPrivateKey(material)
        return material
    }

    /// RFC 5915. Inside PKCS #8 the curve is named outside of this structure.
    private static func parseSEC1Key(_ der: ArraySlice<UInt8>, curve: ECDSACurve?) throws -> ParsedKeyMaterial {
        var file = DERReader(der)
        var fields = DERReader(file.read(.sequence) ?? [])
        guard fields.read(.integer) == [1], let scalar = fields.read(.octetString) else {
            throw OpenSSHKeyParserError.invalidKeyData
        }
        var parameters = DERReader(fields.read(.curveParameters) ?? [])
        guard let curve = curve ?? parameters.read(.objectIdentifier).flatMap(ECDSACurve.init(objectIdentifier:)) else {
            throw OpenSSHKeyParserError.invalidKeyType
        }
        return try makeECDSAKey(scalar: Data(scalar), curve: curve)
    }

    /// RFC 5958.
    private static func parsePKCS8Key(_ der: ArraySlice<UInt8>) throws -> ParsedKeyMaterial {
        var file = DERReader(der)
        var fields = DERReader(file.read(.sequence) ?? [])
        guard fields.read(.integer) != nil,
              let algorithm = fields.read(.sequence),
              let key = fields.read(.octetString) else {
            throw OpenSSHKeyParserError.invalidKeyData
        }
        var identifiers = DERReader(algorithm)
        let algorithmIdentifier = [UInt8](identifiers.read(.objectIdentifier) ?? [])
        switch algorithmIdentifier {
        case PEMKeyAlgorithm.rsa:
            return .rsa(try parsePKCS1Key(key))
        case PEMKeyAlgorithm.ellipticCurve:
            let curve = identifiers.read(.objectIdentifier).flatMap(ECDSACurve.init(objectIdentifier:))
            return try parseSEC1Key(key, curve: curve)
        case PEMKeyAlgorithm.ed25519:
            var inner = DERReader(key)
            guard let seed = inner.read(.octetString), seed.count == 32 else {
                throw OpenSSHKeyParserError.invalidKeyData
            }
            return .ed25519(try Curve25519.Signing.PrivateKey(rawRepresentation: Data(seed)))
        default:
            throw OpenSSHKeyParserError.invalidKeyType
        }
    }

    private static func parsePrivateKeyBuffer(
        from text: String,
        passphrase: String?
    ) throws -> (privateKey: ByteBuffer, publicKey: Data) {
        let header = try parseHeader(from: text)
        if header.cipherName != "none", passphrase == nil {
            throw OpenSSHKeyParserError.encryptedKeyUnsupported
        }

        guard header.publicKeys.count == 1, let publicKey = header.publicKeys.first else {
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
            guard !passphrase.isEmpty else {
                throw OpenSSHKeyFileError.wrongPassphrase
            }
            let passwordData = Data(passphrase.utf8)
            var keyMaterial: Data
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
            // SymmetricKey wipes its own copy.
            let key = SymmetricKey(data: keyMaterial.prefix(cipher.keyLength))
            let nonce = try AES._CTR.Nonce(nonceBytes: keyMaterial.suffix(cipher.ivLength))
            keyMaterial.resetBytes(in: keyMaterial.startIndex ..< keyMaterial.endIndex)
            privateKeyData = try AES._CTR.decrypt(header.privateKeyData, using: key, nonce: nonce)
        }

        var privateKeyBuffer = ByteBuffer(data: privateKeyData)

        guard let check1 = privateKeyBuffer.readInteger(as: UInt32.self),
              let check2 = privateKeyBuffer.readInteger(as: UInt32.self),
              check1 == check2 else {
            if header.cipherName != "none" {
                throw OpenSSHKeyFileError.wrongPassphrase
            }
            throw OpenSSHKeyParserError.invalidKeyData
        }

        return (privateKeyBuffer, publicKey)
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

    fileprivate enum ECDSACurve: CaseIterable {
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

        private var objectIdentifier: [UInt8] {
            switch self {
            case .p256: return [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]
            case .p384: return [0x2B, 0x81, 0x04, 0x00, 0x22]
            case .p521: return [0x2B, 0x81, 0x04, 0x00, 0x23]
            }
        }

        init?(objectIdentifier: ArraySlice<UInt8>) {
            guard let curve = Self.allCases.first(where: { $0.objectIdentifier.elementsEqual(objectIdentifier) }) else {
                return nil
            }
            self = curve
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

        return try makeECDSAKey(scalar: privateKeyMPInt, curve: curve)
    }

    private static func makeECDSAKey(scalar: Data, curve: ECDSACurve) throws -> ParsedKeyMaterial {
        let raw = try normalizeBigInt(scalar, to: curve.keySize)
        do {
            switch curve {
            case .p256:
                return .ecdsaP256(try P256.Signing.PrivateKey(rawRepresentation: raw))
            case .p384:
                return .ecdsaP384(try P384.Signing.PrivateKey(rawRepresentation: raw))
            case .p521:
                return .ecdsaP521(try P521.Signing.PrivateKey(rawRepresentation: raw))
            }
        } catch {
            // The number is zero or larger than the curve allows.
            throw OpenSSHKeyParserError.invalidKeyData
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

        let material = RSAKeyMaterial(
            modulus: modulus,
            publicExponent: publicExponent,
            privateExponent: privateExponent,
            prime1: prime1,
            prime2: prime2
        )
        try RSAKeySupport.checkPrivateKey(material)
        return material
    }

    /// The number with exactly `size` bytes. A longer one is refused, because cutting it would make another key.
    private static func normalizeBigInt(_ data: Data, to size: Int) throws -> Data {
        let significant = data.drop(while: { $0 == 0 })
        guard significant.count <= size else {
            throw OpenSSHKeyParserError.invalidKeyData
        }
        return Data(repeating: 0, count: size - significant.count) + significant
    }

    private static func signer(from parsed: ParsedKeyMaterial) -> SSHKeySigner {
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
        signer(from: try parseKeyMaterial(from: text, passphrase: passphrase))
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

/// Reads the few DER elements that PEM private keys are made of.
private struct DERReader {
    enum Tag: UInt8 {
        case integer = 0x02
        case octetString = 0x04
        case objectIdentifier = 0x06
        case sequence = 0x30
        /// Context tag 0 of an elliptic curve key.
        case curveParameters = 0xA0
    }

    private var bytes: ArraySlice<UInt8>

    init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
    }

    /// The content of the next element. It is nil, and nothing is read, when that has another tag or does not fit.
    mutating func read(_ tag: Tag) -> ArraySlice<UInt8>? {
        var rest = bytes
        guard rest.popFirst() == tag.rawValue, let first = rest.popFirst() else { return nil }
        var length = Int(first)
        if first >= 0x80 {
            let lengthBytes = rest.prefix(length - 0x80)
            // Three bytes cover the largest key file.
            guard (1 ... 3).contains(lengthBytes.count), lengthBytes.count == length - 0x80 else { return nil }
            rest = rest.dropFirst(lengthBytes.count)
            length = lengthBytes.reduce(0) { $0 << 8 | Int($1) }
        }
        guard length <= rest.count else { return nil }
        bytes = rest.dropFirst(length)
        return rest.prefix(length)
    }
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
