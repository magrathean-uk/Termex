import Foundation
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
}
