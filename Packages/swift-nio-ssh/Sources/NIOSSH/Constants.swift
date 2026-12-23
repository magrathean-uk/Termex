//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2019 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//
// Modified by MAGRATHEAN UK LTD for Termex, 2026: added packet-size, transport-protection and authentication-attempt constants.

enum Constants {
    static let version = "SSH-2.0-SwiftNIOSSH_1.0"

    /// The default maximum size, in bytes, of a channel data payload we advertise we can receive.
    static let defaultMaximumChannelPacketSize: Int = 1 << 17
    /// The smallest channel payload size permitted by RFC 4253 §6.1.
    static let minimumChannelPacketSize: Int = 32768
    /// Leave 1024 bytes for SSH framing and padding.
    static let maximumChannelPacketSize = UInt32.max - 1024
    /// Match OpenSSH's channel window scaling.
    static let channelWindowSizePacketMultiple = 64

    static let bundledTransportProtectionSchemes: [NIOSSHTransportProtection.Type] = [
        AES256GCMOpenSSHTransportProtection.self,
        AES128GCMOpenSSHTransportProtection.self,
        // AES-CTR + HMAC-SHA2 (ETM) for servers and embedded gear without GCM.
        AES256CTRSHA256TransportProtection.self,
        AES256CTRSHA512TransportProtection.self,
        AES128CTRSHA256TransportProtection.self,
        AES128CTRSHA512TransportProtection.self,
    ]

    /// Maximum SSH_MSG_USERAUTH_REQUEST messages handled on one server connection.
    static let defaultMaxAuthAttempts = 1024
}
