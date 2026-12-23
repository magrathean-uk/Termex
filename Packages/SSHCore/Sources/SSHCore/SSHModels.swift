import Foundation
import NIOCore
@preconcurrency import NIOSSH

// MARK: - Public API

public struct SSHHost: Hashable, Sendable {
    public var hostname: String
    public var port: Int
    public var username: String
    public var terminal: String
    public var sshfpCheck: Bool

    public init(
        hostname: String,
        port: Int = 22,
        username: String,
        terminal: String = "xterm-256color",
        sshfpCheck: Bool = false
    ) {
        self.hostname = hostname
        self.port = port
        self.username = username
        self.terminal = terminal
        self.sshfpCheck = sshfpCheck
    }
}

public enum SSHAuthentication: Sendable {
    case password(String)
    case keys([SSHKeyMaterial])
    case keysThenPassword(keys: [SSHKeyMaterial], password: String)
    case none
}

public struct SSHKeyMaterial: Sendable {
    public var keyData: Data?
    public var passphrase: String?
    public var privateKey: NIOSSHPrivateKey?
    public var certifiedKey: NIOSSHCertifiedPublicKey?

    public init(
        keyData: Data? = nil,
        passphrase: String? = nil,
        privateKey: NIOSSHPrivateKey? = nil,
        certifiedKey: NIOSSHCertifiedPublicKey? = nil
    ) {
        self.keyData = keyData
        self.passphrase = passphrase
        self.privateKey = privateKey
        self.certifiedKey = certifiedKey
    }
}

public struct SSHProxyHop: Sendable {
    public var host: SSHHost
    public var authentication: SSHAuthentication
    public var forwardAgent: Bool

    public init(host: SSHHost, authentication: SSHAuthentication, forwardAgent: Bool = false) {
        self.host = host
        self.authentication = authentication
        self.forwardAgent = forwardAgent
    }
}

public struct SSHConnectionTimeouts: Sendable, Equatable {
    public var transportConnect: TimeInterval
    public var interactiveHandshake: TimeInterval
    public var shellChannelOpen: TimeInterval

    public init(
        transportConnect: TimeInterval,
        interactiveHandshake: TimeInterval,
        shellChannelOpen: TimeInterval
    ) {
        self.transportConnect = transportConnect
        self.interactiveHandshake = interactiveHandshake
        self.shellChannelOpen = shellChannelOpen
    }

    public static let `default` = SSHConnectionTimeouts(
        transportConnect: 15,
        interactiveHandshake: 60,
        shellChannelOpen: 15
    )
}

public enum SSHConnectionProgress: Sendable {
    case connectingTransport
    case authenticating
    case openingShell
}

public protocol SSHHostKeyValidating: Sendable {
    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws
    /// `jumpHosts` are the hosts that the connection goes through, in order; empty when direct.
    func validate(host: SSHHost, jumpHosts: [SSHHost], key: NIOSSHPublicKey) async throws
    /// The host key types that are trusted for this host, such as "ssh-rsa". They are offered first,
    /// because a server has one key for each type and another type would look like a changed key.
    func trustedKeyTypes(for host: SSHHost) async -> [String]
}

public extension SSHHostKeyValidating {
    func validate(host: SSHHost, jumpHosts: [SSHHost], key: NIOSSHPublicKey) async throws {
        try await validate(host: host, key: key)
    }

    func trustedKeyTypes(for host: SSHHost) async -> [String] { [] }
}

/// A jump host on the way to the destination. `index` is its place in the
/// route, starting with 0 for the one that is reached first.
public struct SSHJumpHost: Hashable, Sendable {
    public let hostname: String
    public let port: Int
    public let username: String
    public let index: Int

    public init(hostname: String, port: Int, username: String, index: Int) {
        self.hostname = hostname
        self.port = port
        self.username = username
        self.index = index
    }

    /// nil when `index` is not a jump host, which means the destination itself.
    init?(_ hops: [SSHProxyHop], index: Int) {
        guard hops.indices.contains(index) else { return nil }
        let host = hops[index].host
        self.init(hostname: host.hostname, port: host.port, username: host.username, index: index)
    }
}

/// A login that failed, with what the plain `SSHCoreError` cannot say: which
/// jump host it was, and what that server had to tell the user. A failure at
/// the destination of a server without a banner is thrown as the plain error.
public struct SSHConnectionFailure: LocalizedError, Sendable {
    /// `.authenticationFailed`, `.timeout`, `.connectionLost` or `.invalidKey`.
    public let reason: SSHCoreError
    /// The jump host that failed, or nil for the destination. A password that
    /// is typed after a refused login belongs to this server and to no other.
    public let jumpHost: SSHJumpHost?
    /// The login banners of the server that failed, as plain text.
    public let banner: String?

    public init(reason: SSHCoreError, jumpHost: SSHJumpHost?, banner: String?) {
        self.reason = reason
        self.jumpHost = jumpHost
        self.banner = banner
    }

    public var errorDescription: String? {
        guard let jumpHost else { return reason.errorDescription }
        return "Jump host \(jumpHost.hostname):\(jumpHost.port): \(reason.errorDescription ?? "")"
    }

    /// Adds the server and its banner to `error` where they say something new.
    static func describing(_ error: Error, jumpHost: SSHJumpHost?, banner: String?) -> Error {
        let text = banner.map(SSHLoginBanner.plainText) ?? ""
        guard jumpHost != nil || !text.isEmpty, let reason = coreReason(of: error) else { return error }
        return SSHConnectionFailure(reason: reason, jumpHost: jumpHost, banner: text.isEmpty ? nil : text)
    }

    private static func coreReason(of error: Error) -> SSHCoreError? {
        if let error = error as? SSHCoreError {
            switch error {
            case .authenticationFailed, .timeout, .connectionLost, .invalidKey:
                return error
            default:
                return nil
            }
        }
        // What a connection raises that ends under a login.
        if let error = error as? ChannelError {
            switch error {
            case .eof, .ioOnClosedChannel, .inputClosed, .outputClosed:
                return .connectionLost
            default:
                return nil
            }
        }
        if let error = error as? NIOSSHError, error.type == .tcpShutdown {
            return .connectionLost
        }
        return nil
    }
}

public extension SSHCoreError {
    /// The SSH error behind `error`, whether it came with details or without.
    static func reason(of error: any Error) -> SSHCoreError? {
        (error as? SSHConnectionFailure)?.reason ?? (error as? SSHCoreError)
    }
}

/// Text a server shows before the login ends, such as a link to approve it.
public struct SSHLoginBanner: Equatable, Sendable {
    /// The server that sent it: the destination or a jump host.
    public let hostname: String
    public let port: Int
    /// Plain text without control characters. The server has not let the user
    /// in yet and its words are its own, so never show them as those of the app.
    public let text: String

    public init(hostname: String, port: Int, text: String) {
        self.hostname = hostname
        self.port = port
        self.text = text
    }

    /// Keeps line ends and tabs. Drops the other control characters, and those
    /// that reverse the direction of the text around them.
    static func plainText(_ message: String) -> String {
        var text = ""
        for scalar in message.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            switch scalar {
            case "\n", "\t":
                text.unicodeScalars.append(scalar)
            case "\u{202A}"..."\u{202E}", "\u{2066}"..."\u{2069}":
                continue
            default:
                if scalar.properties.generalCategory != .control {
                    text.unicodeScalars.append(scalar)
                }
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A port that no server can have. It can come from a config file, an imported
/// archive or an older profile, so it is refused before anything connects.
public struct SSHInvalidPortError: LocalizedError, Equatable {
    public let port: Int

    public init(port: Int) {
        self.port = port
    }

    public var errorDescription: String? {
        "\(port) is not a valid port. Ports go from 1 to 65535."
    }

    static func accepts(_ port: Int) -> Bool {
        (1...65535).contains(port)
    }

    static func check(_ port: Int) throws {
        guard accepts(port) else { throw SSHInvalidPortError(port: port) }
    }
}
