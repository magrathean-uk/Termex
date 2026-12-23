import Foundation

public enum SFTPError: Error, Equatable, Sendable {
    case invalidPacket
    /// A frame longer than any valid reply, or text that was read as a length.
    case oversizedPacket(length: UInt32)
    case unsupportedVersion(received: UInt32)
    case subsystemUnavailable
    case unexpectedPacket
    case channelClosed
    case endOfFile
    /// The server ended a read before the size it reported; the data is incomplete.
    case unexpectedEndOfFile(expected: UInt64, received: UInt64)
    case noSuchFile(path: String?)
    case permissionDenied(path: String?)
    case serverFailure(message: String)
    case badMessage
    case noConnection
    case connectionLost
    case operationUnsupported

    static func status(_ code: SFTPStatusCode, message: String, path: String?) -> SFTPError? {
        switch code {
        case .ok:
            return nil
        case .eof:
            return .endOfFile
        case .noSuchFile:
            return .noSuchFile(path: path)
        case .permissionDenied:
            return .permissionDenied(path: path)
        case .failure:
            return .serverFailure(message: message)
        case .badMessage:
            return .badMessage
        case .noConnection:
            return .noConnection
        case .connectionLost:
            return .connectionLost
        case .operationUnsupported:
            return .operationUnsupported
        }
    }
}

extension SFTPError {
    /// True when the server answered the request with this status, so the
    /// request is known to have failed. Otherwise (channel closed, connection
    /// lost) its outcome on the server is unknown.
    var isServerReply: Bool {
        switch self {
        case .endOfFile, .noSuchFile, .permissionDenied, .serverFailure, .badMessage, .operationUnsupported:
            return true
        default:
            return false
        }
    }
}

/// A rename that must not replace anything found its target present: the new
/// name is taken, or another writer created the file while an upload was
/// staged. Neither file was changed.
public struct SFTPTargetExistsError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    public let path: String

    public init(path: String) {
        self.path = path
    }

    public var description: String {
        "\(path) already exists on the server and was not overwritten."
    }

    public var errorDescription: String? { description }
}

extension SFTPError: LocalizedError {
    /// UI code shows `localizedDescription`, so each case carries its own
    /// detail (server message, path, version) rather than a bare error code.
    public var errorDescription: String? {
        switch self {
        case .invalidPacket:
            return "The SFTP server sent a malformed packet."
        case .oversizedPacket(let length):
            // Text read as a length starts at 0x09 (a tab) in its first byte.
            return length >= 0x0900_0000
                ? "The server sent text instead of SFTP data. A login script on the server probably prints a message; it must stay silent for non-interactive sessions."
                : "The SFTP server sent a packet that is too large (\(length) bytes)."
        case .unsupportedVersion(let received):
            return "The SFTP server speaks protocol version \(received); Termex supports version 3."
        case .subsystemUnavailable:
            return "The server does not offer the SFTP subsystem."
        case .unexpectedPacket:
            return "The SFTP server sent an unexpected reply."
        case .channelClosed:
            return "The SFTP channel closed."
        case .endOfFile:
            return "Reached the end of the remote file."
        case .unexpectedEndOfFile(let expected, let received):
            return "The server ended the file early (\(received) of \(expected) bytes). The transfer is incomplete and can be retried."
        case .noSuchFile(let path):
            return path.map { "No such file or directory: \($0)" } ?? "No such file or directory."
        case .permissionDenied(let path):
            return path.map { "Permission denied: \($0)" } ?? "Permission denied."
        case .serverFailure(let message):
            return message.isEmpty ? "The SFTP server reported a failure." : message
        case .badMessage:
            return "The SFTP server rejected a request as malformed."
        case .noConnection:
            return "There is no SFTP connection."
        case .connectionLost:
            return "The SFTP connection was lost."
        case .operationUnsupported:
            return "The SFTP server does not support this operation."
        }
    }
}
