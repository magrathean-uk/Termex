//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2020 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//
// Modified by MAGRATHEAN UK LTD for Termex, 2026: added a transport-protection initialiser, maximum packet size validation, maxAuthAttempts and sendsBannerWithFirstAnswer.

/// Configuration for an SSH server.
public struct SSHServerConfiguration {
    /// The user authentication delegate to be used with this server.
    public var userAuthDelegate: NIOSSHServerUserAuthenticationDelegate
    /// Enabled transport protection schemes; includes Termex's AES-CTR fallback.
    public var transportProtectionSchemes: [NIOSSHTransportProtection.Type]
    /// Enabled key exchange algorithms, including Termex's configured algorithm set.
    public var keyExchangeAlgorithms: [NIOSSHKeyExchangeAlgorithmProtocol.Type] = SSHKeyExchangeStateMachine.bundledKeyExchangeImplementations
    /// The global request delegate to be used with this server.
    public var globalRequestDelegate: GlobalRequestDelegate
    /// The host keys for this server.
    public var hostKeys: [NIOSSHPrivateKey]
    /// Banner shown to clients during authentication.
    public var banner: UserAuthBanner?
    /// Whether clients get the banner with the first answer to a login attempt, even if that answer is a refusal.
    /// By default only a client that has logged in gets it, so that nobody else learns what it says.
    public var sendsBannerWithFirstAnswer = false

    /// Maximum channel data payload size this peer will receive and advertise.
    /// Must be at least 32768 bytes and leave 1024 bytes for SSH framing and padding.
    public var maximumPacketSize: Int = Constants.defaultMaximumChannelPacketSize {
        didSet {
            precondition(self.maximumPacketSize >= Constants.minimumChannelPacketSize,
                         "maximumPacketSize must be at least 32768 bytes (RFC 4253 §6.1)")
            precondition(self.maximumPacketSize <= Int(Constants.maximumChannelPacketSize),
                         "maximumPacketSize must leave room for SSH framing and padding (RFC 4253 §6).")
        }
    }

    /// Maximum SSH_MSG_USERAUTH_REQUEST messages processed on one connection.
    public var maxAuthAttempts: Int? = nil

    public init(
        hostKeys: [NIOSSHPrivateKey],
        userAuthDelegate: NIOSSHServerUserAuthenticationDelegate,
        globalRequestDelegate: GlobalRequestDelegate? = nil,
        banner: UserAuthBanner? = nil
    ) {
        self.init(
            hostKeys: hostKeys,
            userAuthDelegate: userAuthDelegate,
            globalRequestDelegate: globalRequestDelegate,
            banner: banner,
            transportProtectionSchemes: Constants.bundledTransportProtectionSchemes
        )
    }

    public init(
        hostKeys: [NIOSSHPrivateKey],
        userAuthDelegate: NIOSSHServerUserAuthenticationDelegate,
        globalRequestDelegate: GlobalRequestDelegate? = nil,
        banner: UserAuthBanner? = nil,
        transportProtectionSchemes: [NIOSSHTransportProtection.Type]
    ) {
        self.hostKeys = hostKeys
        self.userAuthDelegate = userAuthDelegate
        self.globalRequestDelegate = globalRequestDelegate ?? DefaultGlobalRequestDelegate()
        self.banner = banner
        self.transportProtectionSchemes = transportProtectionSchemes
    }
}

@available(*, unavailable)
extension SSHServerConfiguration: Sendable {}

// MARK: - UserAuthBanner

public extension SSHServerConfiguration {
    struct UserAuthBanner {
        public var message: String
        public var languageTag: String

        public init(message: String, languageTag: String) {
            self.message = message
            self.languageTag = languageTag
        }
    }
}
