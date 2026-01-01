import Foundation
@preconcurrency import NIOSSH
import Crypto

// MARK: - Public API

func parsePrivateKey(from pem: String, passphrase: String?) throws -> NIOSSHPrivateKey {
    let trimmed = pem.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
        throw SSHKeyParsingError.invalidEncoding
    }

    if let key = parseECDSAKey(from: trimmed, passphrase: passphrase) {
        return key
    }

    if let key = parseEd25519Key(from: trimmed, passphrase: passphrase) {
        return key
    }

    if isLikelyEncryptedKey(trimmed) {
        if passphrase == nil {
            throw SSHKeyParsingError.passphraseRequired
        }
        throw SSHKeyParsingError.invalidPassphrase
    }

    throw SSHKeyParsingError.unsupportedFormat
}

// MARK: - Private Helpers

private func parseECDSAKey(from pem: String, passphrase: String?) -> NIOSSHPrivateKey? {
    if let key = parseKey(
        pemRepresentation: pem,
        passphrase: passphrase,
        parse: P256.Signing.PrivateKey.init(pemRepresentation:password:)
    ) ?? (try? P256.Signing.PrivateKey(pemRepresentation: pem)) {
        return NIOSSHPrivateKey(p256Key: key)
    }
    if let key = parseKey(
        pemRepresentation: pem,
        passphrase: passphrase,
        parse: P384.Signing.PrivateKey.init(pemRepresentation:password:)
    ) ?? (try? P384.Signing.PrivateKey(pemRepresentation: pem)) {
        return NIOSSHPrivateKey(p384Key: key)
    }
    if let key = parseKey(
        pemRepresentation: pem,
        passphrase: passphrase,
        parse: P521.Signing.PrivateKey.init(pemRepresentation:password:)
    ) ?? (try? P521.Signing.PrivateKey(pemRepresentation: pem)) {
        return NIOSSHPrivateKey(p521Key: key)
    }
    return nil
}

private func parseEd25519Key(from pem: String, passphrase: String?) -> NIOSSHPrivateKey? {
    if let key = parseKey(
        pemRepresentation: pem,
        passphrase: passphrase,
        parse: Curve25519.Signing.PrivateKey.init(pemRepresentation:password:)
    ) ?? (try? Curve25519.Signing.PrivateKey(pemRepresentation: pem)) {
        return NIOSSHPrivateKey(ed25519Key: key)
    }
    return nil
}

private func parseKey<KeyType>(
    pemRepresentation: String,
    passphrase: String?,
    parse: (String, String) throws -> KeyType
) -> KeyType? {
    guard let passphrase else { return nil }
    return try? parse(pemRepresentation, passphrase)
}

private func isLikelyEncryptedKey(_ pem: String) -> Bool {
    pem.localizedCaseInsensitiveContains("ENCRYPTED")
}

private enum SSHKeyParsingError: LocalizedError {
    case invalidEncoding
    case passphraseRequired
    case invalidPassphrase
    case unsupportedFormat

    var errorDescription: String? {
        switch self {
        case .invalidEncoding:
            return "Key data must be valid UTF-8."
        case .passphraseRequired:
            return "This key appears to be encrypted. Please provide the passphrase."
        case .invalidPassphrase:
            return "Unable to decrypt the key with the provided passphrase."
        case .unsupportedFormat:
            return "Unsupported private key format. Supported PEM keys include ECDSA (P-256/P-384/P-521) and Ed25519 (when available). Encrypted keys require a passphrase."
        }
    }
}
