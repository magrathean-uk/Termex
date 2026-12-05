import Foundation

#if canImport(CryptoKit)
import CryptoKit

/// SSH string framing and RFC 10042 SHA-256 transcript/key derivation.
public enum SSHKeySchedule {
    public enum ScheduleError: Error { case invalidLength, stringTooLong }

    /// Values are raw SSH string contents, including the message number in each KEXINIT.
    public struct Transcript {
        public let clientVersion, serverVersion, clientKexInit, serverKexInit: Data
        public let hostKey, clientField, serverField: Data

        public init(clientVersion: Data, serverVersion: Data, clientKexInit: Data,
                    serverKexInit: Data, hostKey: Data, clientField: Data, serverField: Data) {
            self.clientVersion = clientVersion
            self.serverVersion = serverVersion
            self.clientKexInit = clientKexInit
            self.serverKexInit = serverKexInit
            self.hostKey = hostKey
            self.clientField = clientField
            self.serverField = serverField
        }
    }

    public enum Key: UInt8, CaseIterable {
        case clientIV = 65, serverIV, clientEncryption, serverEncryption, clientIntegrity, serverIntegrity
    }

    public static func exchangeHash(transcript: Transcript, sharedSecret: SymmetricKey) throws -> SHA256.Digest {
        guard transcript.clientField.count == 1216, transcript.serverField.count == 1120 else {
            throw ScheduleError.invalidLength
        }
        var prefix = Data()
        for field in [transcript.clientVersion, transcript.serverVersion, transcript.clientKexInit,
                      transcript.serverKexInit, transcript.hostKey, transcript.clientField, transcript.serverField] {
            prefix.append(try sshString(field))
        }
        return try exchangeHash(prefix: prefix, sharedSecret: sharedSecret)
    }

    /// The prefix contains the framed transcript up to, but excluding, K.
    public static func exchangeHash(prefix: Data, sharedSecret: SymmetricKey) throws -> SHA256.Digest {
        guard sharedSecret.bitCount == 256 else { throw ScheduleError.invalidLength }
        var hash = SHA256()
        hash.update(data: prefix)
        updateSecret(&hash, sharedSecret)
        return hash.finalize()
    }

    /// Reuse the K || H state for each letter and each continuation block.
    public struct Derivation {
        private let base: SHA256
        private let session: Data

        public init(sharedSecret: SymmetricKey, exchangeHash: Data, sessionID: Data? = nil) throws {
            let session = sessionID ?? exchangeHash
            guard sharedSecret.bitCount == 256, exchangeHash.count == 32, !session.isEmpty else {
                throw ScheduleError.invalidLength
            }
            var hash = SHA256()
            SSHKeySchedule.updateSecret(&hash, sharedSecret)
            hash.update(data: exchangeHash)
            self.base = hash
            self.session = session
        }

        public func derive(key: Key, length: Int) throws -> SymmetricKey {
            guard length >= 0 else { throw ScheduleError.invalidLength }
            guard length > 0 else { return SymmetricKey(data: Data()) }
            // Allocate once so intermediate derived bytes have no abandoned copies.
            var result = Data(count: length)
            defer {
                result.withUnsafeMutableBytes { bytes in
                    _ = memset_s(bytes.baseAddress!, bytes.count, 0, bytes.count)
                }
            }
            var written = 0
            while written < length {
                var hash = base
                if written == 0 {
                    var letter = key.rawValue
                    withUnsafeBytes(of: &letter) { hash.update(data: $0) }
                    hash.update(data: session)
                } else {
                    result.withUnsafeBytes { hash.update(data: UnsafeRawBufferPointer(rebasing: $0.prefix(written))) }
                }
                let digest = hash.finalize()
                let count = min(SHA256.Digest.byteCount, length - written)
                result.withUnsafeMutableBytes { destination in
                    digest.withUnsafeBytes { source in
                        destination.baseAddress!.advanced(by: written).copyMemory(from: source.baseAddress!, byteCount: count)
                    }
                }
                written += count
            }
            return SymmetricKey(data: result)
        }
    }

    private static func updateSecret(_ hash: inout SHA256, _ secret: SymmetricKey) {
        var length = UInt32(32).bigEndian
        withUnsafeBytes(of: &length) { hash.update(data: $0) }
        secret.withUnsafeBytes { hash.update(data: $0) }
    }

    private static func sshString(_ value: Data) throws -> Data {
        guard let count = UInt32(exactly: value.count) else { throw ScheduleError.stringTooLong }
        var size = count.bigEndian
        var result = withUnsafeBytes(of: &size) { Data($0) }
        result.append(value)
        return result
    }
}
#endif
