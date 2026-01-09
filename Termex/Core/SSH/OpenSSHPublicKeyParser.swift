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

enum OpenSSHPublicKeyParser {
    static func parse(_ text: String) -> OpenSSHPublicKeyLine? {
        let lines = text
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map(String.init)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 2,
                  let data = Data(base64Encoded: parts[1]) else {
                return nil
            }
            let comment = parts.count > 2 ? parts[2...].joined(separator: " ") : nil
            return OpenSSHPublicKeyLine(type: parts[0], data: data, comment: comment)
        }
        return nil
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
}
