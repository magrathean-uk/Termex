import Foundation
@preconcurrency import NIOSSH
import SSHCore

/// The public key that may be added to a server's `authorized_keys`.
///
/// It is checked against the private key. A record only holds what the imported file claimed, and a file that somebody
/// changed can claim a foreign key, which would then be able to log in to the server.
struct InstallablePublicKey: Equatable, Sendable {
    enum ReadError: LocalizedError, Equatable {
        case privateKeyMissing
        case invalidSecureEnclaveKey

        var errorDescription: String? {
            switch self {
            case .privateKeyMissing:
                return "The private key is not on this device, so Termex can't confirm which public key belongs to it."
            case .invalidSecureEnclaveKey:
                return "Termex can't read this Secure Enclave key."
            }
        }
    }

    /// One `authorized_keys` line.
    let line: String
    /// In the form that `OpenSSHPublicKeyParser` returns, without a prefix.
    let fingerprint: String

    /// Slow for an encrypted key, so call it off the main thread. Without the passphrase that such a key needs it throws
    /// `OpenSSHKeyParserError.encryptedKeyUnsupported`.
    init(keyData: Data?, passphrase: String?, comment: String) throws {
        guard let keyData else { throw ReadError.privateKeyMissing }

        let type: String
        let publicKey: Data
        if SecureEnclaveKeyStore.isStoredReference(keyData) {
            guard let key = try SecureEnclaveKeyStore.privateKey(from: keyData),
                  let parsed = OpenSSHPublicKeyParser.parse(String(openSSHPublicKey: key.publicKey)) else {
                throw ReadError.invalidSecureEnclaveKey
            }
            type = parsed.type
            publicKey = parsed.data
        } else {
            let info = try OpenSSHPrivateKeyParser.verifiedPublicKeyInfo(keyData, passphrase: passphrase)
            type = info.type
            publicKey = info.data
        }

        // A line break in the name would start a second entry.
        let safeComment = comment.components(separatedBy: .newlines).joined(separator: " ")
        line = [type, publicKey.base64EncodedString(), safeComment].joined(separator: " ")
        fingerprint = OpenSSHPublicKeyParser.fingerprint(for: publicKey)
    }
}
