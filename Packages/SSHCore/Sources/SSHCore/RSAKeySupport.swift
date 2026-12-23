import Foundation
import NIOCore
import Crypto
import CryptoExtras
@preconcurrency import NIOSSH

public enum RSAKeyAlgorithm: Sendable {
    case sshRsa
    case rsaSha256
    case rsaSha512

    var signaturePrefix: String {
        switch self {
        case .sshRsa:
            return "ssh-rsa"
        case .rsaSha256:
            return "rsa-sha2-256"
        case .rsaSha512:
            return "rsa-sha2-512"
        }
    }
}

public struct RSAKeyMaterial: Sendable, Hashable {
    public let modulus: Data
    public let publicExponent: Data
    public let privateExponent: Data?
    public let prime1: Data?
    public let prime2: Data?

    public init(
        modulus: Data,
        publicExponent: Data,
        privateExponent: Data? = nil,
        prime1: Data? = nil,
        prime2: Data? = nil
    ) {
        self.modulus = modulus
        self.publicExponent = publicExponent
        self.privateExponent = privateExponent
        self.prime1 = prime1
        self.prime2 = prime2
    }
}

public enum RSAKeySupport {
    public static func registerAlgorithms() {
        NIOSSHAlgorithms.register(publicKey: RSAPublicKey<RSASHA1Algorithm>.self, signature: RSASignature<RSASHA1Algorithm>.self)
        NIOSSHAlgorithms.register(publicKey: RSAPublicKey<RSASHA256Algorithm>.self, signature: RSASignature<RSASHA256Algorithm>.self)
        NIOSSHAlgorithms.register(publicKey: RSAPublicKey<RSASHA512Algorithm>.self, signature: RSASignature<RSASHA512Algorithm>.self)
    }

    public static func privateKeys(from material: RSAKeyMaterial) -> [NIOSSHPrivateKey] {
        [
            NIOSSHPrivateKey(custom: RSAPrivateKey<RSASHA512Algorithm>(material: material)),
            NIOSSHPrivateKey(custom: RSAPrivateKey<RSASHA256Algorithm>(material: material)),
            NIOSSHPrivateKey(custom: RSAPrivateKey<RSASHA1Algorithm>(material: material))
        ]
    }

    public static func preferredPrivateKey(from material: RSAKeyMaterial) -> NIOSSHPrivateKey {
        NIOSSHPrivateKey(custom: RSAPrivateKey<RSASHA1Algorithm>(material: material))
    }

    public static func sign(data: Data, material: RSAKeyMaterial, algorithm: RSAKeyAlgorithm) throws -> Data {
        switch algorithm {
        case .sshRsa:
            return try rsaSign(data: data, material: material, algorithm: RSASHA1Algorithm.self)
        case .rsaSha256:
            return try rsaSign(data: data, material: material, algorithm: RSASHA256Algorithm.self)
        case .rsaSha512:
            return try rsaSign(data: data, material: material, algorithm: RSASHA512Algorithm.self)
        }
    }
}

enum RSAKeySupportError: Error {
    case invalidKey
    case missingPrivateComponents
}

private protocol RSAAlgorithm {
    associatedtype Hash: Digest
    static var publicKeyPrefix: String { get }
    static var signaturePrefix: String { get }
    static func digest(data: Data) -> Hash
}

private enum RSASHA1Algorithm: RSAAlgorithm {
    typealias Hash = Insecure.SHA1.Digest
    static let publicKeyPrefix = "ssh-rsa"
    static let signaturePrefix = "ssh-rsa"

    static func digest(data: Data) -> Insecure.SHA1.Digest {
        Insecure.SHA1.hash(data: data)
    }
}

private enum RSASHA256Algorithm: RSAAlgorithm {
    typealias Hash = SHA256.Digest
    static let publicKeyPrefix = "rsa-sha2-256"
    static let signaturePrefix = "rsa-sha2-256"

    static func digest(data: Data) -> SHA256.Digest {
        SHA256.hash(data: data)
    }
}

private enum RSASHA512Algorithm: RSAAlgorithm {
    typealias Hash = SHA512.Digest
    static let publicKeyPrefix = "rsa-sha2-512"
    static let signaturePrefix = "rsa-sha2-512"

    static func digest(data: Data) -> SHA512.Digest {
        SHA512.hash(data: data)
    }
}

private struct RSASignature<Algorithm: RSAAlgorithm>: NIOSSHSignatureProtocol, Sendable, Hashable {
    static var signaturePrefix: String { Algorithm.signaturePrefix }
    let rawRepresentation: Data

    init<D: DataProtocol>(rawRepresentation: D) {
        self.rawRepresentation = Data(rawRepresentation)
    }

    func write(to buffer: inout ByteBuffer) -> Int {
        buffer.writeSSHString(rawRepresentation)
    }

    static func read(from buffer: inout ByteBuffer) throws -> RSASignature<Algorithm> {
        guard let signature = buffer.readSSHString() else {
            throw RSAKeySupportError.invalidKey
        }
        return RSASignature(rawRepresentation: signature)
    }
}

private struct RSAPublicKey<Algorithm: RSAAlgorithm>: NIOSSHPublicKeyProtocol, Sendable, Hashable {
    static var publicKeyPrefix: String { Algorithm.publicKeyPrefix }
    // RFC 8332 section 3: the SHA-2 algorithms keep the ssh-rsa key format.
    static var publicKeyBlobPrefix: String { "ssh-rsa" }
    let material: RSAKeyMaterial

    var rawRepresentation: Data {
        var buffer = ByteBuffer()
        _ = buffer.writeMPInt(material.publicExponent)
        _ = buffer.writeMPInt(material.modulus)
        return buffer.readData(length: buffer.readableBytes) ?? Data()
    }

    init(material: RSAKeyMaterial) {
        self.material = material
    }

    func isValidSignature<D: DataProtocol>(_ signature: NIOSSHSignatureProtocol, for data: D) -> Bool {
        // Per RFC 8332, an ssh-rsa key can verify rsa-sha2-256 and rsa-sha2-512
        // signatures. Try all RSA algorithm variants, not just our own.
        if let sig = signature as? RSASignature<Algorithm> {
            return rsaVerify(data: Data(data), signature: sig.rawRepresentation, material: material, algorithm: Algorithm.self)
        }
        if let sig = signature as? RSASignature<RSASHA256Algorithm> {
            return rsaVerify(data: Data(data), signature: sig.rawRepresentation, material: material, algorithm: RSASHA256Algorithm.self)
        }
        if let sig = signature as? RSASignature<RSASHA512Algorithm> {
            return rsaVerify(data: Data(data), signature: sig.rawRepresentation, material: material, algorithm: RSASHA512Algorithm.self)
        }
        if let sig = signature as? RSASignature<RSASHA1Algorithm> {
            return rsaVerify(data: Data(data), signature: sig.rawRepresentation, material: material, algorithm: RSASHA1Algorithm.self)
        }
        return false
    }

    func write(to buffer: inout ByteBuffer) -> Int {
        var written = 0
        written += buffer.writeMPInt(material.publicExponent)
        written += buffer.writeMPInt(material.modulus)
        return written
    }

    static func read(from buffer: inout ByteBuffer) throws -> RSAPublicKey<Algorithm> {
        guard let publicExponent = buffer.readSSHString(),
              let modulus = buffer.readSSHString() else {
            throw RSAKeySupportError.invalidKey
        }
        return RSAPublicKey(material: RSAKeyMaterial(modulus: modulus, publicExponent: publicExponent))
    }
}

private struct RSAPrivateKey<Algorithm: RSAAlgorithm>: NIOSSHPrivateKeyProtocol, Sendable {
    static var keyPrefix: String { Algorithm.signaturePrefix }
    let material: RSAKeyMaterial

    var publicKey: NIOSSHPublicKeyProtocol {
        RSAPublicKey<Algorithm>(material: material)
    }

    func signature<D: DataProtocol>(for data: D) throws -> NIOSSHSignatureProtocol {
        let signature = try rsaSign(
            data: Data(data),
            material: material,
            algorithm: Algorithm.self
        )
        return RSASignature<Algorithm>(rawRepresentation: signature)
    }
}

private func rsaSign<Algorithm: RSAAlgorithm>(
    data: Data,
    material: RSAKeyMaterial,
    algorithm: Algorithm.Type
) throws -> Data {
    guard let privateExponent = material.privateExponent,
          let prime1 = material.prime1,
          let prime2 = material.prime2 else {
        throw RSAKeySupportError.missingPrivateComponents
    }

    let privateKey = try _RSA.Signing.PrivateKey(
        n: material.modulus,
        e: material.publicExponent,
        d: privateExponent,
        p: prime1,
        q: prime2
    )
    let digest = Algorithm.digest(data: data)
    let signature = try privateKey.signature(for: digest, padding: .insecurePKCS1v1_5)
    return signature.rawRepresentation
}

private func rsaVerify<Algorithm: RSAAlgorithm>(
    data: Data,
    signature: Data,
    material: RSAKeyMaterial,
    algorithm: Algorithm.Type
) -> Bool {
    do {
        let publicKey = try _RSA.Signing.PublicKey(n: material.modulus, e: material.publicExponent)
        let digest = Algorithm.digest(data: data)
        let rsaSignature = _RSA.Signing.RSASignature(rawRepresentation: signature)
        return publicKey.isValidSignature(rsaSignature, for: digest, padding: .insecurePKCS1v1_5)
    } catch {
        return false
    }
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

private extension ByteBuffer {
    mutating func writeSSHString(_ data: Data) -> Int {
        var length = UInt32(data.count).bigEndian
        let lengthBytes = withUnsafeBytes(of: &length) { Data($0) }
        writeBytes(lengthBytes)
        writeBytes(data)
        return 4 + data.count
    }

    mutating func readSSHString() -> Data? {
        guard let length = readInteger(as: UInt32.self) else { return nil }
        return readData(length: Int(length))
    }

    mutating func writeMPInt(_ data: Data) -> Int {
        writeSSHString(encodeMPInt(data))
    }
}
