import Foundation
@preconcurrency import NIOSSH

// MARK: - Public API

public struct SSHHost: Hashable, Sendable {
    public var hostname: String
    public var port: Int
    public var username: String
    public var terminal: String

    public init(
        hostname: String,
        port: Int = 22,
        username: String,
        terminal: String = "xterm-256color"
    ) {
        self.hostname = hostname
        self.port = port
        self.username = username
        self.terminal = terminal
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

public protocol SSHHostKeyValidating: Sendable {
    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws
}
