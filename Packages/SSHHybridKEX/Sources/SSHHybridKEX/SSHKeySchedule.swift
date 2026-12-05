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

    public static func exchangeHash(transcript: Transcript, sharedSecret: Data) throws -> Data {
        guard sharedSecret.count == 32, transcript.clientField.count == 1216,
              transcript.serverField.count == 1120 else { throw ScheduleError.invalidLength }
        var hash = SHA256()
        for field in [transcript.clientVersion, transcript.serverVersion, transcript.clientKexInit,
                      transcript.serverKexInit, transcript.hostKey, transcript.clientField,
                      transcript.serverField, sharedSecret] {
            hash.update(data: try sshString(field))
        }
        return Data(hash.finalize())
    }

    /// Pass the first exchange hash as sessionID on rekey; nil selects this exchange's hash.
    public static func derive(key: Key, length: Int, sharedSecret: Data,
                              exchangeHash: Data, sessionID: Data? = nil) throws -> Data {
        let session = sessionID ?? exchangeHash
        guard length >= 0, sharedSecret.count == 32, exchangeHash.count == 32,
              !session.isEmpty else { throw ScheduleError.invalidLength }
        if length == 0 { return Data() }
        let encodedSecret = try sshString(sharedSecret)
        var first = SHA256()
        first.update(data: encodedSecret)
        first.update(data: exchangeHash)
        first.update(data: Data([key.rawValue]))
        first.update(data: session)
        var result = Data(first.finalize())
        while result.count < length {
            var next = SHA256()
            next.update(data: encodedSecret)
            next.update(data: exchangeHash)
            next.update(data: result)
            result.append(contentsOf: next.finalize())
        }
        return Data(result.prefix(length))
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
