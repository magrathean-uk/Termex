import Foundation

#if canImport(CryptoKit) && compiler(>=6.2)
import CryptoKit

/// RFC 10042's ML-KEM-768 / X25519 exchange. A client instance is single-use.
@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
public enum MLKEM768X25519 {
    public enum ExchangeError: Error {
        case invalidLength, invalidMLKEMPublicKey, invalidX25519PublicKey, alreadyUsed
    }

    public static let clientFieldLength = 1216
    public static let serverFieldLength = 1120

    public final class Client {
        private var keys: (MLKEM768.PrivateKey, Curve25519.KeyAgreement.PrivateKey)?
        public let publicField: Data

        public init() throws {
            let kem = try MLKEM768.PrivateKey()
            let curve = Curve25519.KeyAgreement.PrivateKey()
            keys = (kem, curve)
            publicField = kem.publicKey.rawRepresentation + curve.publicKey.rawRepresentation
        }

        public func finish(serverField: Data) throws -> SymmetricKey {
            guard let (kem, curve) = keys else { throw ExchangeError.alreadyUsed }
            keys = nil
            guard serverField.count == serverFieldLength else { throw ExchangeError.invalidLength }
            let ciphertext = Data(serverField.prefix(1088))
            let peer = Data(serverField.suffix(32))
            let agreement = try curveSecret(privateKey: curve, peer: peer)
            let secret = try kem.decapsulate(ciphertext)
            return combine(kem: secret, curve: agreement)
        }
    }

    public static func respond(to clientField: Data) throws -> (publicField: Data, sharedSecret: SymmetricKey) {
        guard clientField.count == clientFieldLength else { throw ExchangeError.invalidLength }
        let publicBytes = Data(clientField.prefix(1184))
        guard canonical(publicBytes) else { throw ExchangeError.invalidMLKEMPublicKey }
        let kem = try MLKEM768.PublicKey(rawRepresentation: publicBytes)
        let curve = Curve25519.KeyAgreement.PrivateKey()
        let agreement = try curveSecret(privateKey: curve, peer: Data(clientField.suffix(32)))
        let encapsulated = try kem.encapsulate()
        return (encapsulated.encapsulated + curve.publicKey.rawRepresentation,
                combine(kem: encapsulated.sharedSecret, curve: agreement))
    }

    // FIPS 203: the first 1152 bytes encode 768 12-bit coefficients, each < q.
    private static func canonical(_ key: Data) -> Bool {
        let bytes = [UInt8](key)
        for i in stride(from: 0, to: 1152, by: 3) {
            let a = Int(bytes[i]) | (Int(bytes[i + 1] & 0x0f) << 8)
            let b = Int(bytes[i + 1] >> 4) | (Int(bytes[i + 2]) << 4)
            if a >= 3329 || b >= 3329 { return false }
        }
        return true
    }

    private static func curveSecret(privateKey: Curve25519.KeyAgreement.PrivateKey, peer: Data) throws -> SharedSecret {
        do {
            let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer)
            let secret = try privateKey.sharedSecretFromKeyAgreement(with: publicKey)
            guard secret.withUnsafeBytes({ $0.contains(where: { $0 != 0 }) }) else {
                throw ExchangeError.invalidX25519PublicKey
            }
            return secret
        } catch {
            throw ExchangeError.invalidX25519PublicKey
        }
    }

    private static func combine(kem: SymmetricKey, curve: SharedSecret) -> SymmetricKey {
        var hash = SHA256()
        kem.withUnsafeBytes { hash.update(data: $0) }
        curve.withUnsafeBytes { hash.update(data: $0) }
        return SymmetricKey(data: hash.finalize())
    }
}
#endif
