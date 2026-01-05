import Foundation
import Crypto

public struct AgentIdentity: Sendable, Hashable {
    public var publicKey: Data
    public var comment: String

    public init(publicKey: Data, comment: String) {
        self.publicKey = publicKey
        self.comment = comment
    }
}

public protocol AgentIdentityProvider: Sendable {
    func listIdentities() async throws -> [AgentIdentity]
    func sign(publicKey: Data, data: Data, flags: UInt32) async throws -> Data
}

public enum AgentSignatureFlags {
    public static let oldSignature: UInt32 = 0x01
    public static let rsaSha2_256: UInt32 = 0x02
    public static let rsaSha2_512: UInt32 = 0x04
}

enum AgentMessageType: UInt8 {
    case failure = 5
    case success = 6
    case requestIdentities = 11
    case identitiesAnswer = 12
    case signRequest = 13
    case signResponse = 14
    case extensionRequest = 27
}

enum AgentExtension: String {
    case sessionBind = "session-bind@openssh.com"
}

enum AgentProtocolError: LocalizedError {
    case invalidMessage
    case unsupportedExtension
    case sessionBindFailed

    var errorDescription: String? {
        switch self {
        case .invalidMessage:
            return "Invalid agent message."
        case .unsupportedExtension:
            return "Unsupported agent extension."
        case .sessionBindFailed:
            return "Agent session bind failed."
        }
    }
}

struct AgentWireReader {
    private var data: Data
    private var index: Int = 0

    init(_ data: Data) {
        self.data = data
    }

    mutating func readUInt32() -> UInt32? {
        guard index + 4 <= data.count else { return nil }
        let value = data[index..<(index + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        index += 4
        return value
    }

    mutating func readByte() -> UInt8? {
        guard index + 1 <= data.count else { return nil }
        let value = data[index]
        index += 1
        return value
    }

    mutating func readBool() -> Bool? {
        guard let byte = readByte() else { return nil }
        return byte != 0
    }

    mutating func readString() -> Data? {
        guard let length = readUInt32() else { return nil }
        let lengthInt = Int(length)
        guard index + lengthInt <= data.count else { return nil }
        let value = data[index..<(index + lengthInt)]
        index += lengthInt
        return Data(value)
    }
}

struct AgentWireWriter {
    private(set) var data = Data()

    mutating func writeUInt32(_ value: UInt32) {
        var bigEndian = value.bigEndian
        data.append(Data(bytes: &bigEndian, count: MemoryLayout<UInt32>.size))
    }

    mutating func writeByte(_ value: UInt8) {
        data.append(value)
    }

    mutating func writeBool(_ value: Bool) {
        writeByte(value ? 1 : 0)
    }

    mutating func writeString(_ value: Data) {
        writeUInt32(UInt32(value.count))
        data.append(value)
    }

    mutating func writeString<S: Collection>(_ bytes: S) where S.Element == UInt8 {
        writeUInt32(UInt32(bytes.count))
        data.append(contentsOf: bytes)
    }
}
