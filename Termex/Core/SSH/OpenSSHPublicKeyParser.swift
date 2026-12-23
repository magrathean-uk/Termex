import Foundation
import CryptoKit
@preconcurrency import NIOSSH

struct OpenSSHPublicKeyLine {
    let type: String
    let data: Data
    let comment: String?
}

struct OpenSSHCertificateInfo {
    let type: String
    let data: Data
    let comment: String?
    let principals: [String]
    let validAfter: Date?
    let validBefore: Date?
    let signerFingerprint: String?
    let subjectFingerprint: String?
}

/// A certificate that names a type the SSH library cannot use. The file itself may be fine.
struct UnsupportedCertificateTypeError: LocalizedError, Equatable {
    let type: String

    var errorDescription: String? {
        "Termex can't use certificates of the type `\(type)`. Certificates for Ed25519 and ECDSA keys work, RSA certificates are not supported."
    }
}

enum OpenSSHPublicKeyParser {
    private static let maxAuthorizedKeyLineCharacters = 256 * 1024
    private static let maxBase64PayloadCharacters = 256 * 1024
    private static let maxDecodedPayloadBytes = 192 * 1024

    static func parse(_ text: String) -> OpenSSHPublicKeyLine? {
        var parsedLine: OpenSSHPublicKeyLine?
        text.enumerateLines { line, stop in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            parsedLine = parseLine(trimmed)
            stop = true
        }
        return parsedLine
    }

    static func parseCertificate(_ text: String) -> OpenSSHCertificateInfo? {
        guard let line = parse(text) else { return nil }
        guard line.type.hasSuffix("-cert-v01@openssh.com") else { return nil }

        let encoded = line.data.base64EncodedString()
        let openSSHLine = ([line.type, encoded, line.comment].compactMap { $0 }).joined(separator: " ")
        guard let publicKey = try? NIOSSHPublicKey(openSSHPublicKey: openSSHLine),
              let cert = NIOSSHCertifiedPublicKey(publicKey) else {
            return nil
        }

        let signerKeyData = serializedPublicKeyData(from: cert.signatureKey)
        let subjectKeyData = serializedPublicKeyData(from: cert.key)
        let signerFingerprint = fingerprint(for: signerKeyData)
        let subjectFingerprint = fingerprint(for: subjectKeyData)

        return OpenSSHCertificateInfo(
            type: line.type,
            data: line.data,
            comment: line.comment,
            principals: cert.validPrincipals,
            validAfter: date(fromEpoch: cert.validAfter),
            validBefore: date(fromEpoch: cert.validBefore),
            signerFingerprint: signerFingerprint,
            subjectFingerprint: subjectFingerprint
        )
    }

    /// The type of a certificate that `parseCertificate` cannot read because the library does not support that type.
    static func unsupportedCertificateType(_ text: String) -> String? {
        let supportedTypes = [
            "ssh-ed25519-cert-v01@openssh.com",
            "ecdsa-sha2-nistp256-cert-v01@openssh.com",
            "ecdsa-sha2-nistp384-cert-v01@openssh.com",
            "ecdsa-sha2-nistp521-cert-v01@openssh.com",
        ]
        guard let type = parse(text)?.type,
              type.hasSuffix("-cert-v01@openssh.com"),
              !supportedTypes.contains(type) else {
            return nil
        }
        return type
    }

    static func fingerprint(for data: Data) -> String {
        let digest = SHA256.hash(data: data)
        let raw = Data(digest)
        return raw.base64EncodedString()
    }

    static func serializedPublicKeyData(from key: NIOSSHPublicKey) -> Data {
        let line = String(openSSHPublicKey: key)
        return parse(line)?.data ?? Data()
    }

    private static func date(fromEpoch seconds: UInt64) -> Date? {
        if seconds == 0 || seconds == UInt64.max {
            return nil
        }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    private static func parseLine(_ line: String) -> OpenSSHPublicKeyLine? {
        guard line.count <= maxAuthorizedKeyLineCharacters else { return nil }

        let parts = line.split(
            maxSplits: 2,
            omittingEmptySubsequences: true,
            whereSeparator: { $0 == " " || $0 == "\t" }
        )
        guard parts.count >= 2,
              parts[1].count <= maxBase64PayloadCharacters,
              let data = Data(base64Encoded: String(parts[1])),
              data.count <= maxDecodedPayloadBytes else {
            return nil
        }

        let comment = parts.count > 2 ? String(parts[2]) : nil
        return OpenSSHPublicKeyLine(type: String(parts[0]), data: data, comment: comment)
    }
}
