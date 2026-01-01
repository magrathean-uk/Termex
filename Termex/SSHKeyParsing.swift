import Foundation
@preconcurrency import NIOSSH
import Crypto

// MARK: - Public API

func parsePrivateKey(from pem: String, passphrase: String?) throws -> NIOSSHPrivateKey {
    let trimmed = pem.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
        throw SSHKeyParsingError.invalidEncoding
    }
    _ = passphrase

    if let key = parseECDSAKey(from: trimmed) {
        return key
    }

    if isLikelyEncryptedKey(trimmed) {
        throw SSHKeyParsingError.encryptedUnsupported
    }

    throw SSHKeyParsingError.unsupportedFormat
}

// MARK: - Private Helpers

private func parseECDSAKey(from pem: String) -> NIOSSHPrivateKey? {
    if let key = try? P256.Signing.PrivateKey(pemRepresentation: pem) {
        return NIOSSHPrivateKey(p256Key: key)
    }
    if let key = try? P384.Signing.PrivateKey(pemRepresentation: pem) {
        return NIOSSHPrivateKey(p384Key: key)
    }
    if let key = try? P521.Signing.PrivateKey(pemRepresentation: pem) {
        return NIOSSHPrivateKey(p521Key: key)
    }
    return nil
}

private func isLikelyEncryptedKey(_ pem: String) -> Bool {
    pem.localizedCaseInsensitiveContains("ENCRYPTED")
}

private enum SSHKeyParsingError: LocalizedError {
    case invalidEncoding
    case encryptedUnsupported
    case unsupportedFormat

    var errorDescription: String? {
        switch self {
        case .invalidEncoding:
            return "Key data must be valid UTF-8."
        case .encryptedUnsupported:
            return "Encrypted private keys aren't supported in this build."
        case .unsupportedFormat:
            return "Unsupported private key format. Supported PEM keys include ECDSA (P-256/P-384/P-521)."
        }
    }
}
