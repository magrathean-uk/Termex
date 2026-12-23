// Copyright 2026 MAGRATHEAN UK LTD.
// SPDX-License-Identifier: Apache-2.0

import Crypto
import NIOCore
@testable import NIOSSH
import XCTest

final class AESCTRTests: XCTestCase {
    private func generateKeys(macKeySize: Int) -> NIOSSHSessionKeys {
        let macKeyBits = SymmetricKeySize(bitCount: macKeySize * 8)
        return NIOSSHSessionKeys(initialInboundIV: .init(randomBytes: 16),
                                 initialOutboundIV: .init(randomBytes: 16),
                                 inboundEncryptionKey: SymmetricKey(size: .bits256),
                                 outboundEncryptionKey: SymmetricKey(size: .bits256),
                                 inboundMACKey: SymmetricKey(size: macKeyBits),
                                 outboundMACKey: SymmetricKey(size: macKeyBits))
    }

    /// A short MAC key would still make a MAC, just one that no other implementation accepts.
    func testMACKeyMustHaveTheSizeOfTheScheme() throws {
        XCTAssertThrowsError(try AES256CTRSHA512TransportProtection(initialKeys: self.generateKeys(macKeySize: 32), mac: nil)) { error in
            XCTAssertEqual((error as? NIOSSHError)?.type, .invalidKeySize)
        }

        let protection = try AES256CTRSHA512TransportProtection(initialKeys: self.generateKeys(macKeySize: 64), mac: nil)
        XCTAssertThrowsError(try protection.updateKeys(self.generateKeys(macKeySize: 32))) { error in
            XCTAssertEqual((error as? NIOSSHError)?.type, .invalidKeySize)
        }
        XCTAssertNoThrow(try protection.updateKeys(self.generateKeys(macKeySize: 64)))
    }

    /// The lists of ciphers and of MACs are offered separately, so a server can choose any pair of them.
    func testEveryOfferedCipherAndMACPairHasAScheme() {
        for schemes in [Constants.bundledTransportProtectionSchemes, SSHConnectionStateMachine.bundledTransportProtectionSchemes] {
            let withMAC = schemes.filter { !$0.macNames.isEmpty }
            for cipher in Set(withMAC.map { $0.cipherName }) {
                for mac in Set(withMAC.flatMap { $0.macNames }) {
                    XCTAssertTrue(schemes.contains { $0.cipherName == cipher && $0.macNames.contains(mac) }, "\(cipher) with \(mac)")
                }
            }
        }
    }

    func testRoundTripOfAES128WithSHA512() throws {
        let keys = NIOSSHSessionKeys(initialInboundIV: .init(randomBytes: 16),
                                     initialOutboundIV: .init(randomBytes: 16),
                                     inboundEncryptionKey: SymmetricKey(size: .bits128),
                                     outboundEncryptionKey: SymmetricKey(size: .bits128),
                                     inboundMACKey: SymmetricKey(size: .init(bitCount: 512)),
                                     outboundMACKey: SymmetricKey(size: .init(bitCount: 512)))
        let sender = try AES128CTRSHA512TransportProtection(initialKeys: keys, mac: nil)
        let receiver = try AES128CTRSHA512TransportProtection(initialKeys: keys.inverted, mac: nil)

        for sequenceNumber in UInt32(0) ..< 3 {
            var buffer = ByteBufferAllocator().buffer(capacity: 256)
            try sender.encryptPacket(NIOSSHEncryptablePayload(message: .newKeys), to: &buffer, sequenceNumber: sequenceNumber)
            // The length, one block, and the MAC of 64 bytes.
            XCTAssertEqual(buffer.readableBytes, 4 + 16 + 64)
            try receiver.decryptFirstBlock(&buffer)
            var plaintext = try receiver.decryptAndVerifyRemainingPacket(&buffer, sequenceNumber: sequenceNumber)
            guard case .newKeys? = try plaintext.readSSHMessage() else {
                return XCTFail("The message changed on its way")
            }
        }
    }
}
