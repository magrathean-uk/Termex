import CryptoKit
import Foundation
@preconcurrency import NIOSSH

enum SecureEnclaveKeyStore {
    private static let marker = "termex-secure-enclave-p256-v1\n"

    struct GeneratedKey {
        var keyData: Data
        var publicKeyLine: String
        var publicKeyData: Data
        var fingerprint: String
    }

    static func isStoredReference(_ data: Data) -> Bool {
        String(data: data.prefix(marker.utf8.count), encoding: .utf8) == marker
    }

    /// - Parameter requireUserPresence: When true, every signature with the key
    ///   requires Face ID / Touch ID or the device passcode. Existing keys keep
    ///   the access control they were created with.
    static func generate(comment: String, requireUserPresence: Bool = false) throws -> GeneratedKey {
        #if canImport(Darwin)
            var flags: SecAccessControlCreateFlags = [.privateKeyUsage]
            if requireUserPresence {
                flags.insert(.userPresence)
            }
            var accessError: Unmanaged<CFError>?
            guard let accessControl = SecAccessControlCreateWithFlags(
                kCFAllocatorDefault,
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                flags,
                &accessError
            ) else {
                throw accessError?.takeRetainedValue() ?? NSError(
                    domain: "Termex.SecureEnclaveKeyStore",
                    code: 4,
                    userInfo: [NSLocalizedDescriptionKey: "Could not create Secure Enclave access control."]
                )
            }
            let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: accessControl)
            let privateKey = NIOSSHPrivateKey(secureEnclaveP256Key: key)
            let lineWithoutComment = String(openSSHPublicKey: privateKey.publicKey)
            let publicKeyLine = comment.isEmpty ? lineWithoutComment : "\(lineWithoutComment) \(comment)"
            guard let parsed = OpenSSHPublicKeyParser.parse(publicKeyLine) else {
                throw NSError(domain: "Termex.SecureEnclaveKeyStore", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Could not encode Secure Enclave public key.",
                ])
            }
            return GeneratedKey(
                keyData: storedReference(for: key),
                publicKeyLine: publicKeyLine,
                publicKeyData: parsed.data,
                fingerprint: OpenSSHPublicKeyParser.fingerprint(for: parsed.data)
            )
        #else
            throw NSError(domain: "Termex.SecureEnclaveKeyStore", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Secure Enclave keys are unavailable on this platform.",
            ])
        #endif
    }

    static func privateKey(from data: Data) throws -> NIOSSHPrivateKey? {
        guard isStoredReference(data) else {
            return nil
        }
        #if canImport(Darwin)
            let payload = data.dropFirst(marker.utf8.count)
            guard let encoded = String(data: payload, encoding: .utf8),
                  let keyData = Data(base64Encoded: encoded)
            else {
                throw NSError(domain: "Termex.SecureEnclaveKeyStore", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "Secure Enclave key reference is invalid.",
                ])
            }
            let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: keyData)
            return NIOSSHPrivateKey(secureEnclaveP256Key: key)
        #else
            return nil
        #endif
    }

    #if canImport(Darwin)
        private static func storedReference(for key: SecureEnclave.P256.Signing.PrivateKey) -> Data {
            Data(marker.utf8) + Data(key.dataRepresentation.base64EncodedString().utf8)
        }
    #endif
}
