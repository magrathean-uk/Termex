import Crypto
import Foundation

/// Generates SSH keypairs and serialises them to OpenSSH wire format.
enum KeyGenerator {

    // MARK: - Public API

    /// Generates an Ed25519 keypair.
    /// - Returns: `(privateKeyPEM, authorizedKeysLine)` both as UTF-8 strings.
    static func generateEd25519(name: String = "") -> (privateKey: Data, publicKey: String) {
        let key = Curve25519.Signing.PrivateKey()
        let privateKeyData = encodeOpenSSHPrivateKey(key, comment: name)
        let publicKeyLine = encodeAuthorizedKeysLine(key.publicKey, comment: name)
        return (privateKeyData, publicKeyLine)
    }

    // MARK: - Private key encoding (OpenSSH format, no passphrase)

    private static func encodeOpenSSHPrivateKey(
        _ key: Curve25519.Signing.PrivateKey,
        comment: String
    ) -> Data {
        let pubBytes = Array(key.publicKey.rawRepresentation)  // 32 bytes
        let seedBytes = Array(key.rawRepresentation)            // 32 bytes
        let privBytes = seedBytes + pubBytes                    // 64 bytes

        // Build public key blob: string("ssh-ed25519") + string(pubBytes)
        var pubBlob = Data()
        appendSSHString(&pubBlob, Data("ssh-ed25519".utf8))
        appendSSHString(&pubBlob, Data(pubBytes))

        // Build private key section
        let checkInt = UInt32.random(in: 0 ..< UInt32.max)
        var privSection = Data()
        appendUInt32(&privSection, checkInt)
        appendUInt32(&privSection, checkInt)
        appendSSHString(&privSection, Data("ssh-ed25519".utf8))
        appendSSHString(&privSection, Data(pubBytes))
        appendSSHString(&privSection, Data(privBytes))
        appendSSHString(&privSection, Data(comment.utf8))
        // Pad to multiple of 8 (block size for cipher "none")
        var padByte: UInt8 = 1
        while privSection.count % 8 != 0 {
            privSection.append(padByte)
            padByte += 1
        }

        // Assemble outer structure
        var outer = Data()
        outer.append(contentsOf: Array("openssh-key-v1\0".utf8))
        appendSSHString(&outer, Data("none".utf8))  // ciphername
        appendSSHString(&outer, Data("none".utf8))  // kdfname
        appendSSHString(&outer, Data())              // kdfoptions (empty)
        appendUInt32(&outer, 1)                      // numkeys
        appendSSHString(&outer, pubBlob)
        appendSSHString(&outer, privSection)

        // Wrap in PEM
        let b64 = outer.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        let pem = "-----BEGIN OPENSSH PRIVATE KEY-----\n\(b64)\n-----END OPENSSH PRIVATE KEY-----\n"
        return Data(pem.utf8)
    }

    // MARK: - Public key encoding (authorized_keys format)

    static func encodeAuthorizedKeysLine(
        _ publicKey: Curve25519.Signing.PublicKey,
        comment: String
    ) -> String {
        let pubBytes = Array(publicKey.rawRepresentation)
        var blob = Data()
        appendSSHString(&blob, Data("ssh-ed25519".utf8))
        appendSSHString(&blob, Data(pubBytes))
        let b64 = blob.base64EncodedString()
        let suffix = comment.isEmpty ? "" : " \(comment)"
        return "ssh-ed25519 \(b64)\(suffix)"
    }

    // MARK: - Byte helpers

    private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        var v = value.bigEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    private static func appendSSHString(_ data: inout Data, _ string: Data) {
        appendUInt32(&data, UInt32(string.count))
        data.append(string)
    }
}
