// Fuzz target: Termex OpenSSHPrivateKeyParser (SSHCore) including BcryptKDF and the C bcrypt_pbkdf.
// Input: the text of an OpenSSH private key file ("-----BEGIN OPENSSH PRIVATE KEY-----" ... base64 ...).
//
// KDF cap: the parser accepts up to 1024 bcrypt rounds, which would turn the run into a KDF benchmark. Before
// parsing, the harness decodes the key envelope and rewrites 3 to 1024 rounds to 2. Every other value, and every
// key count, reaches the parser unchanged, so that its own limits are exercised.
// The passphrase is the fixed string "fuzz" (the seeds are encrypted with it) and the same input is also parsed
// with no passphrase. Input cap 8 KiB; RSA keys are parsed but never used to sign (RSA signing and key
// validation cost grows with the modulus the fuzzer invents).
//
// Oracles beyond crashes: parse() with no passphrase may only succeed on an unencrypted key (isEncrypted false);
// parse(Data) and parse(String) agree; parse() success implies parseKeyVariants() returns at least one key;
// securityKeyInfo and publicKeyInfo must not trap on any header.
import Foundation
import NIOCore
import NIOSSH
import SSHKeyParse

private let beginMarker = "-----BEGIN OPENSSH PRIVATE KEY-----"
private let endMarker = "-----END OPENSSH PRIVATE KEY-----"

/// Same value as `BcryptKDF.maximumRounds`; larger counts must be rejected by the parser.
private let maximumAcceptedRounds = 1024

/// Returns the key text with 3 to `maximumAcceptedRounds` bcrypt rounds replaced by 2, or the original text.
private func clampBcryptRounds(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix(beginMarker) else { return text }
    let payload = trimmed
        .replacingOccurrences(of: beginMarker, with: "")
        .replacingOccurrences(of: endMarker, with: "")
        .replacingOccurrences(of: "\n", with: "")
        .replacingOccurrences(of: "\r", with: "")
    guard var raw = Data(base64Encoded: payload) else { return text }
    let magic = Array("openssh-key-v1".utf8) + [0]
    guard raw.count > magic.count, Array(raw.prefix(magic.count)) == magic else { return text }
    var offset = magic.count

    func readU32(_ at: Int) -> Int? {
        guard at >= 0, at + 4 <= raw.count else { return nil }
        return Int(raw[raw.startIndex + at]) << 24 | Int(raw[raw.startIndex + at + 1]) << 16
            | Int(raw[raw.startIndex + at + 2]) << 8 | Int(raw[raw.startIndex + at + 3])
    }
    func skipString() -> (start: Int, length: Int)? {
        guard let length = readU32(offset), length <= raw.count - offset - 4 else { return nil }
        let start = offset + 4
        offset = start + length
        return (start, length)
    }

    guard skipString() != nil, let kdf = skipString(), let options = skipString() else { return text }
    guard String(decoding: raw[(raw.startIndex + kdf.start)..<(raw.startIndex + kdf.start + kdf.length)], as: UTF8.self) == "bcrypt",
          let saltLength = readU32(options.start), saltLength <= options.length - 8
    else { return text }
    let roundsAt = options.start + 4 + saltLength
    guard let rounds = readU32(roundsAt), rounds > 2, rounds <= maximumAcceptedRounds else { return text }
    raw[raw.startIndex + roundsAt] = 0
    raw[raw.startIndex + roundsAt + 1] = 0
    raw[raw.startIndex + roundsAt + 2] = 0
    raw[raw.startIndex + roundsAt + 3] = 2
    return beginMarker + "\n" + raw.base64EncodedString() + "\n" + endMarker + "\n"
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ data: UnsafePointer<UInt8>?, _ size: Int) -> CInt {
    guard let data, size >= 1, size <= 8192 else { return 0 }
    let bytes = Data(UnsafeBufferPointer(start: data, count: size))
    guard let original = String(data: bytes, encoding: .utf8) else {
        // Data overloads must reject invalid UTF-8 without trapping.
        _ = try? OpenSSHPrivateKeyParser.parse(bytes, passphrase: nil)
        return 0
    }
    let text = clampBcryptRounds(original)

    let encrypted = try? OpenSSHPrivateKeyParser.isEncrypted(text)
    _ = try? OpenSSHPrivateKeyParser.publicKeyInfo(text)

    for passphrase in [nil, "fuzz"] as [String?] {
        _ = try? OpenSSHPrivateKeyParser.securityKeyInfo(text, passphrase: passphrase)
        let key = try? OpenSSHPrivateKeyParser.parse(text, passphrase: passphrase)
        if key != nil {
            if passphrase == nil, encrypted != false {
                fatalError("parse() without a passphrase succeeded although isEncrypted is \(String(describing: encrypted))")
            }
            // Each call on an encrypted key runs bcrypt again, so the cross-checks below run on unencrypted keys only.
            if encrypted == false {
                let variants = try? OpenSSHPrivateKeyParser.parseKeyVariants(text, passphrase: passphrase)
                guard let variants, !variants.isEmpty else { fatalError("parse() succeeded but parseKeyVariants() is empty") }
                if (try? OpenSSHPrivateKeyParser.parse(Data(text.utf8), passphrase: passphrase)) == nil {
                    fatalError("parse(String) succeeded but parse(Data) failed")
                }
            }
            if let signer = try? OpenSSHPrivateKeyParser.parseSigner(text, passphrase: passphrase) {
                _ = try? signer.publicKeyBlob()
                switch signer {
                case .rsa: break
                default: _ = try? signer.sign(data: Data("termex fuzz".utf8))
                }
            }
        }
    }
    return 0
}
