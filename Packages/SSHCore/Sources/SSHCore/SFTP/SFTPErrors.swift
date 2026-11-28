import Foundation

public enum SFTPError: Error, Equatable, Sendable {
    case invalidPacket
    case unsupportedVersion(received: UInt32)
    case subsystemUnavailable
    case unexpectedPacket
    case channelClosed
    case endOfFile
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

/// A rename that must not replace anything found its target present, for
/// example created by another writer while an upload was staged. Neither file
/// was changed.
public struct SFTPTargetExistsError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    public let path: String

    public init(path: String) {
        self.path = path
    }

    public var description: String {
        "\(path) appeared on the server during the transfer and was not overwritten."
    }

    public var errorDescription: String? { description }
}
