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
// Modified by MAGRATHEAN UK LTD for Termex, 2026: added tests for keys that are longer than the exchange hash.

import Crypto
import Foundation
import NIOCore
@testable import NIOSSH
import XCTest

final class KeyExchangeTests: XCTestCase {
    private func keyExchangeAgreed(_ first: KeyExchangeResult, _ second: KeyExchangeResult) {
        XCTAssertEqual(first.sessionID, second.sessionID)
        XCTAssertEqual(first.keys.initialInboundIV, second.keys.initialOutboundIV)
        XCTAssertEqual(first.keys.initialOutboundIV, second.keys.initialInboundIV)
        XCTAssertEqual(first.keys.inboundEncryptionKey, second.keys.outboundEncryptionKey)
        XCTAssertEqual(first.keys.outboundEncryptionKey, second.keys.inboundEncryptionKey)
        XCTAssertEqual(first.keys.inboundMACKey, second.keys.outboundMACKey)
        XCTAssertEqual(first.keys.outboundMACKey, second.keys.inboundMACKey)
    }

    private func keyExchangeFailed(_ first: KeyExchangeResult, _ second: KeyExchangeResult) {
        // If key exchange fails, we assert that no secrets match. This is a slightly excessive test, but it'll probably be fine.
        XCTAssertNotEqual(first.sessionID, second.sessionID)
        XCTAssertNotEqual(first.keys.initialInboundIV, second.keys.initialOutboundIV)
        XCTAssertNotEqual(first.keys.initialOutboundIV, second.keys.initialInboundIV)
        XCTAssertNotEqual(first.keys.inboundEncryptionKey, second.keys.outboundEncryptionKey)
        XCTAssertNotEqual(first.keys.outboundEncryptionKey, second.keys.inboundEncryptionKey)
        XCTAssertNotEqual(first.keys.inboundMACKey, second.keys.outboundMACKey)
        XCTAssertNotEqual(first.keys.outboundMACKey, second.keys.inboundMACKey)
    }

    func testBasicSuccessfulKeyExchangeNoPreviousSessionCurve25519() throws {
        try self.basicSuccessfulKeyExchangeNoPreviousSession(Curve25519.KeyAgreement.PrivateKey.self)
    }

    func testBasicSuccessfulKeyExchangeNoPreviousSessionP256() throws {
        try self.basicSuccessfulKeyExchangeNoPreviousSession(P256.KeyAgreement.PrivateKey.self)
    }

    func testBasicSuccessfulKeyExchangeNoPreviousSessionP384() throws {
        try self.basicSuccessfulKeyExchangeNoPreviousSession(P384.KeyAgreement.PrivateKey.self)
    }

    func testBasicSuccessfulKeyExchangeNoPreviousSessionP521() throws {
        try self.basicSuccessfulKeyExchangeNoPreviousSession(P521.KeyAgreement.PrivateKey.self)
    }

    private func basicSuccessfulKeyExchangeNoPreviousSession<KeyType: ECDHCompatiblePrivateKey>(_: KeyType.Type = KeyType.self) throws {
        var server = EllipticCurveKeyExchange<KeyType>(ourRole: .server([.init(ed25519Key: .init())]), previousSessionIdentifier: nil)
        var client = EllipticCurveKeyExchange<KeyType>(ourRole: .client, previousSessionIdentifier: nil)
        let serverHostKey = NIOSSHPrivateKey(ed25519Key: .init())

        var initialExchangeBytes = ByteBufferAllocator().buffer(capacity: 1024)

        let clientMessage = client.initiateKeyExchangeClientSide(allocator: ByteBufferAllocator())
        let (serverKeys, serverResponse) = try assertNoThrowWithValue(
            try server.completeKeyExchangeServerSide(clientKeyExchangeMessage: clientMessage,
                                                     serverHostKey: serverHostKey,
                                                     initialExchangeBytes: &initialExchangeBytes,
                                                     allocator: ByteBufferAllocator(),
                                                     expectedKeySizes: try AES128GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        )

        initialExchangeBytes.clear()

        let clientKeys = try assertNoThrowWithValue(
            try client.receiveServerKeyExchangePayload(serverKeyExchangeMessage: serverResponse,
                                                       initialExchangeBytes: &initialExchangeBytes,
                                                       allocator: ByteBufferAllocator(),
                                                       expectedKeySizes: try AES128GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        )

        // Check we agree on the session ID and the keys.
        self.keyExchangeAgreed(serverKeys, clientKeys)
    }

    func testBasicSuccessfulKeyExchangeWithPreviousSessionCurve25519() throws {
        try self.basicSuccessfulKeyExchangeWithPreviousSession(Curve25519.KeyAgreement.PrivateKey.self)
    }

    func testBasicSuccessfulKeyExchangeWithPreviousSessionP256() throws {
        try self.basicSuccessfulKeyExchangeWithPreviousSession(P256.KeyAgreement.PrivateKey.self)
    }

    func testBasicSuccessfulKeyExchangeWithPreviousSessionP384() throws {
        try self.basicSuccessfulKeyExchangeWithPreviousSession(P384.KeyAgreement.PrivateKey.self)
    }

    func testBasicSuccessfulKeyExchangeWithPreviousSessionP521() throws {
        try self.basicSuccessfulKeyExchangeWithPreviousSession(P521.KeyAgreement.PrivateKey.self)
    }

    func basicSuccessfulKeyExchangeWithPreviousSession<KeyType: ECDHCompatiblePrivateKey>(_: KeyType.Type = KeyType.self) throws {
        var previousSessionIdentifier = ByteBufferAllocator().buffer(capacity: 1024)
        previousSessionIdentifier.writeBytes(0 ... 255)

        var server = EllipticCurveKeyExchange<KeyType>(ourRole: .server([.init(ed25519Key: .init())]), previousSessionIdentifier: previousSessionIdentifier)
        var client = EllipticCurveKeyExchange<KeyType>(ourRole: .client, previousSessionIdentifier: previousSessionIdentifier)
        let serverHostKey = NIOSSHPrivateKey(ed25519Key: .init())

        var initialExchangeBytes = ByteBufferAllocator().buffer(capacity: 1024)

        let clientMessage = client.initiateKeyExchangeClientSide(allocator: ByteBufferAllocator())
        let (serverKeys, serverResponse) = try assertNoThrowWithValue(
            try server.completeKeyExchangeServerSide(clientKeyExchangeMessage: clientMessage,
                                                     serverHostKey: serverHostKey,
                                                     initialExchangeBytes: &initialExchangeBytes,
                                                     allocator: ByteBufferAllocator(),
                                                     expectedKeySizes: try AES128GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        )

        initialExchangeBytes.clear()

        let clientKeys = try assertNoThrowWithValue(
            try client.receiveServerKeyExchangePayload(serverKeyExchangeMessage: serverResponse,
                                                       initialExchangeBytes: &initialExchangeBytes,
                                                       allocator: ByteBufferAllocator(),
                                                       expectedKeySizes: try AES128GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        )

        // Check we agree on the session ID and the keys.
        self.keyExchangeAgreed(serverKeys, clientKeys)
    }

    func testKeyExchangeWithECDSAP256Signatures() throws {
        var server = EllipticCurveKeyExchange<Curve25519.KeyAgreement.PrivateKey>(ourRole: .server([.init(ed25519Key: .init())]), previousSessionIdentifier: nil)
        var client = EllipticCurveKeyExchange<Curve25519.KeyAgreement.PrivateKey>(ourRole: .client, previousSessionIdentifier: nil)
        let serverHostKey = NIOSSHPrivateKey(p256Key: .init())

        var initialExchangeBytes = ByteBufferAllocator().buffer(capacity: 1024)

        let clientMessage = client.initiateKeyExchangeClientSide(allocator: ByteBufferAllocator())
        let (serverKeys, serverResponse) = try assertNoThrowWithValue(
            try server.completeKeyExchangeServerSide(clientKeyExchangeMessage: clientMessage,
                                                     serverHostKey: serverHostKey,
                                                     initialExchangeBytes: &initialExchangeBytes,
                                                     allocator: ByteBufferAllocator(),
                                                     expectedKeySizes: try AES128GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        )

        initialExchangeBytes.clear()

        let clientKeys = try assertNoThrowWithValue(
            try client.receiveServerKeyExchangePayload(serverKeyExchangeMessage: serverResponse,
                                                       initialExchangeBytes: &initialExchangeBytes,
                                                       allocator: ByteBufferAllocator(),
                                                       expectedKeySizes: try AES128GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        )

        // Check we agree on the session ID and the keys.
        self.keyExchangeAgreed(serverKeys, clientKeys)
    }

    func testKeyExchangeWithECDSAP384Signatures() throws {
        var server = EllipticCurveKeyExchange<Curve25519.KeyAgreement.PrivateKey>(ourRole: .server([.init(ed25519Key: .init())]), previousSessionIdentifier: nil)
        var client = EllipticCurveKeyExchange<Curve25519.KeyAgreement.PrivateKey>(ourRole: .client, previousSessionIdentifier: nil)
        let serverHostKey = NIOSSHPrivateKey(p384Key: .init())

        var initialExchangeBytes = ByteBufferAllocator().buffer(capacity: 1024)

        let clientMessage = client.initiateKeyExchangeClientSide(allocator: ByteBufferAllocator())
        let (serverKeys, serverResponse) = try assertNoThrowWithValue(
            try server.completeKeyExchangeServerSide(clientKeyExchangeMessage: clientMessage,
                                                     serverHostKey: serverHostKey,
                                                     initialExchangeBytes: &initialExchangeBytes,
                                                     allocator: ByteBufferAllocator(),
                                                     expectedKeySizes: try AES128GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        )

        initialExchangeBytes.clear()

        let clientKeys = try assertNoThrowWithValue(
            try client.receiveServerKeyExchangePayload(serverKeyExchangeMessage: serverResponse,
                                                       initialExchangeBytes: &initialExchangeBytes,
                                                       allocator: ByteBufferAllocator(),
                                                       expectedKeySizes: try AES128GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        )

        // Check we agree on the session ID and the keys.
        self.keyExchangeAgreed(serverKeys, clientKeys)
    }

    func testKeyExchangeWithECDSAP521Signatures() throws {
        var server = EllipticCurveKeyExchange<Curve25519.KeyAgreement.PrivateKey>(ourRole: .server([.init(ed25519Key: .init())]), previousSessionIdentifier: nil)
        var client = EllipticCurveKeyExchange<Curve25519.KeyAgreement.PrivateKey>(ourRole: .client, previousSessionIdentifier: nil)
        let serverHostKey = NIOSSHPrivateKey(p521Key: .init())

        var initialExchangeBytes = ByteBufferAllocator().buffer(capacity: 1024)

        let clientMessage = client.initiateKeyExchangeClientSide(allocator: ByteBufferAllocator())
        let (serverKeys, serverResponse) = try assertNoThrowWithValue(
            try server.completeKeyExchangeServerSide(clientKeyExchangeMessage: clientMessage,
                                                     serverHostKey: serverHostKey,
                                                     initialExchangeBytes: &initialExchangeBytes,
                                                     allocator: ByteBufferAllocator(),
                                                     expectedKeySizes: try AES128GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        )

        initialExchangeBytes.clear()

        let clientKeys = try assertNoThrowWithValue(
            try client.receiveServerKeyExchangePayload(serverKeyExchangeMessage: serverResponse,
                                                       initialExchangeBytes: &initialExchangeBytes,
                                                       allocator: ByteBufferAllocator(),
                                                       expectedKeySizes: try AES128GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        )

        // Check we agree on the session ID and the keys.
        self.keyExchangeAgreed(serverKeys, clientKeys)
    }

    func testBasicSuccessfulKeyExchangeWithWiderKeys() throws {
        var server = EllipticCurveKeyExchange<Curve25519.KeyAgreement.PrivateKey>(ourRole: .server([.init(ed25519Key: .init())]), previousSessionIdentifier: nil)
        var client = EllipticCurveKeyExchange<Curve25519.KeyAgreement.PrivateKey>(ourRole: .client, previousSessionIdentifier: nil)
        let serverHostKey = NIOSSHPrivateKey(ed25519Key: .init())

        var initialExchangeBytes = ByteBufferAllocator().buffer(capacity: 1024)

        let clientMessage = client.initiateKeyExchangeClientSide(allocator: ByteBufferAllocator())
        let (serverKeys, serverResponse) = try assertNoThrowWithValue(
            try server.completeKeyExchangeServerSide(clientKeyExchangeMessage: clientMessage,
                                                     serverHostKey: serverHostKey,
                                                     initialExchangeBytes: &initialExchangeBytes,
                                                     allocator: ByteBufferAllocator(),
                                                     expectedKeySizes: try AES256GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        )

        initialExchangeBytes.clear()

        let clientKeys = try assertNoThrowWithValue(
            try client.receiveServerKeyExchangePayload(serverKeyExchangeMessage: serverResponse,
                                                       initialExchangeBytes: &initialExchangeBytes,
                                                       allocator: ByteBufferAllocator(),
                                                       expectedKeySizes: try AES256GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        )

        // Check we agree on the session ID and the keys.
        self.keyExchangeAgreed(serverKeys, clientKeys)
    }

    func testDisagreeingOnInitialExchangeBytesLeadsToFailedKeyExchange() throws {
        var server = EllipticCurveKeyExchange<Curve25519.KeyAgreement.PrivateKey>(ourRole: .server([.init(ed25519Key: .init())]), previousSessionIdentifier: nil)
        var client = EllipticCurveKeyExchange<Curve25519.KeyAgreement.PrivateKey>(ourRole: .client, previousSessionIdentifier: nil)
        let serverHostKey = NIOSSHPrivateKey(ed25519Key: .init())

        var serverInitialBytes = ByteBufferAllocator().buffer(capacity: 1024)
        var clientInitialBytes = serverInitialBytes

        serverInitialBytes.writeBytes(0 ..< 128)
        clientInitialBytes.writeBytes(1 ..< 129)

        let clientMessage = client.initiateKeyExchangeClientSide(allocator: ByteBufferAllocator())
        let (_, serverResponse) = try assertNoThrowWithValue(
            try server.completeKeyExchangeServerSide(clientKeyExchangeMessage: clientMessage,
                                                     serverHostKey: serverHostKey,
                                                     initialExchangeBytes: &serverInitialBytes,
                                                     allocator: ByteBufferAllocator(),
                                                     expectedKeySizes: try AES128GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        )

        XCTAssertThrowsError(
            try client.receiveServerKeyExchangePayload(serverKeyExchangeMessage: serverResponse,
                                                       initialExchangeBytes: &clientInitialBytes,
                                                       allocator: ByteBufferAllocator(),
                                                       expectedKeySizes: try AES128GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        ) { error in
            XCTAssertEqual((error as? NIOSSHError).map { $0.type }, .invalidExchangeHashSignature)
        }
    }

    func testWeValidateTheExchangeHash() throws {
        let serverPrivateKey = NIOSSHPrivateKey(ed25519Key: .init())
        var server = EllipticCurveKeyExchange<Curve25519.KeyAgreement.PrivateKey>(ourRole: .server([serverPrivateKey]), previousSessionIdentifier: nil)
        var client = EllipticCurveKeyExchange<Curve25519.KeyAgreement.PrivateKey>(ourRole: .client, previousSessionIdentifier: nil)
        let serverHostKey = NIOSSHPrivateKey(ed25519Key: .init())

        var initialExchangeBytes = ByteBufferAllocator().buffer(capacity: 1024)

        let clientMessage = client.initiateKeyExchangeClientSide(allocator: ByteBufferAllocator())
        var (_, serverResponse) = try assertNoThrowWithValue(
            try server.completeKeyExchangeServerSide(clientKeyExchangeMessage: clientMessage,
                                                     serverHostKey: serverHostKey,
                                                     initialExchangeBytes: &initialExchangeBytes,
                                                     allocator: ByteBufferAllocator(),
                                                     expectedKeySizes: try AES128GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        )

        initialExchangeBytes.clear()

        // Ok, the server has sent a signature over the exchange hash. Let's change that signature.
        let badServerSignature = try serverHostKey.sign(digest: SHA256.hash(data: [1, 2, 3, 4, 5]))
        serverResponse = NIOSSHKeyExchangeServerReply(
            hostKey: serverResponse.hostKey,
            publicKey: serverResponse.publicKey,
            signature: badServerSignature
        )

        XCTAssertThrowsError(
            try client.receiveServerKeyExchangePayload(serverKeyExchangeMessage: serverResponse,
                                                       initialExchangeBytes: &initialExchangeBytes,
                                                       allocator: ByteBufferAllocator(),
                                                       expectedKeySizes: try AES128GCMOpenSSHTransportProtection.keySizes(forMac: nil))
        ) { error in
            XCTAssertEqual((error as? NIOSSHError).map { $0.type }, .invalidExchangeHashSignature)
        }
    }
}

// MARK: Keys that are longer than the hash (RFC 4253 section 7.2)

extension KeyExchangeTests {
    /// Generates the client's keys for AES-256-CTR with HMAC-SHA2-512, which needs 64 bytes for each MAC key.
    private func generateLongKeys<KeyType: ECDHCompatiblePrivateKey>(ourKey: KeyType, theirKey: KeyType) throws -> NIOSSHSessionKeys {
        let exchange = EllipticCurveKeyExchange<KeyType>(ourRole: .client, previousSessionIdentifier: nil)
        return exchange.generateKeys(
            sharedSecret: try ourKey.generatedSharedSecret(with: theirKey.publicKey),
            exchangeHash: KeyType.Hasher.hash(data: Data("exchange hash".utf8)),
            sessionID: ByteBuffer(string: "session identifier"),
            expectedKeySizes: try AES256CTRSHA512TransportProtection.keySizes(forMac: nil)
        )
    }

    // The expected values of both tests come from a separate implementation of the RFC in Python.

    func testKeysLongerThanTheHashCurve25519() throws {
        let keys = try self.generateLongKeys(
            ourKey: Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Array(UInt8(1) ... 32)),
            theirKey: Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Array(UInt8(33) ... 64))
        )

        XCTAssertEqual(hexString(keys.initialOutboundIV), "b196dd8174834a488ea1ad43e5edcd63")
        XCTAssertEqual(hexString(keys.initialInboundIV), "1b9f3c112ad58c273a71ced1d6b6c604")
        XCTAssertEqual(hexString(keys.outboundEncryptionKey), "fa82d61c508207315fcf8acd9dff94f51c3f370574dcac0763b0e267cfbb6416")
        XCTAssertEqual(hexString(keys.inboundEncryptionKey), "2a7079237f927db6581161b0277a399d4f55b7de5a7e81429e5a681215a4f65e")
        XCTAssertEqual(
            hexString(keys.outboundMACKey),
            "cc33f19a016b4ebf1ea77656bfd79371923ec7c6f6af37ad307c574ba3a9f512498e145762e998b0f35dd78810baf9b9ae7c8d5de93d97b494b67008869d1884"
        )
        XCTAssertEqual(
            hexString(keys.inboundMACKey),
            "07a62f5dd4eaf043bbc1ea68be710dffc233945b671225154827978bd452c8fbaad91d062c614b5ad64ced7dee0cf12200135e0b777442e9a65beac7aed9e031"
        )
    }

    func testKeysLongerThanTheHashP384() throws {
        let keys = try self.generateLongKeys(
            ourKey: P384.KeyAgreement.PrivateKey(rawRepresentation: Array(UInt8(1) ... 48)),
            theirKey: P384.KeyAgreement.PrivateKey(rawRepresentation: Array(UInt8(49) ... 96))
        )

        XCTAssertEqual(
            hexString(keys.outboundMACKey),
            "dda6d683fb1c3815c824b67f5ded6aeedb35b539915e86562136eac0cd3c79f475b422b51e6bb2a1bc56795da625d5eb8b797e69bcdc130d7c75f40eb5fc1a7a"
        )
        XCTAssertEqual(
            hexString(keys.inboundMACKey),
            "4c6ce67deb7e4f2d023c95a052117c5878303fa44f584e16696f7af4d5b10fadc4ca300212abfb6e8464587d47af38ff1eecfde0bcbd7f00ce172d5bcb86e33c"
        )
    }
}

private func hexString<Bytes: ContiguousBytes>(_ bytes: Bytes) -> String {
    bytes.withUnsafeBytes { pointer in
        pointer.map { String(format: "%02x", $0) }.joined()
    }
}

/// This helper extension persists the old way of initializing config for this file.
private extension SSHConnectionRole {
    static func server(_ hostKeys: [NIOSSHPrivateKey]) -> SSHConnectionRole {
        .server(SSHServerConfiguration(hostKeys: hostKeys, userAuthDelegate: DenyAllServerAuthDelegate()))
    }

    static let client = SSHConnectionRole.client(SSHClientConfiguration(userAuthDelegate: ExplodingAuthDelegate(), serverAuthDelegate: AcceptAllHostKeysDelegate()))
}
