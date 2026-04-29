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
