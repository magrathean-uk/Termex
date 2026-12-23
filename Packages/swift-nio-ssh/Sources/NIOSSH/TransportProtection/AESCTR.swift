//===----------------------------------------------------------------------===//
//
// Termex addition to the vendored swift-nio-ssh fork.
// Written by MAGRATHEAN UK LTD for Termex, 2026; not part of the upstream project.
//
// Adds AES-CTR ciphers with HMAC-SHA2 in encrypt-then-MAC (ETM) mode, the
// modern construction OpenSSH prefers for CTR. This restores interop with
// servers and embedded/network gear that do not offer AES-GCM.
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

import Crypto
import Foundation
import NIOCore
import NIOFoundationCompat
import CryptoExtras

/// A 128-bit big-endian counter for AES-CTR. SSH advances the counter by one
/// per encrypted 16-byte block across the whole connection (not reset per
/// packet), so we track it explicitly and serialize it for each one-shot call.
private struct SSHCTRCounter {
    private var high: UInt64
    private var low: UInt64

    init(iv: [UInt8]) throws {
        guard iv.count == 16 else { throw NIOSSHError.invalidNonceLength }
        high = iv.prefix(8).reduce(0) { ($0 << 8) | UInt64($1) }
        low = iv.suffix(8).reduce(0) { ($0 << 8) | UInt64($1) }
    }

    var nonceBytes: [UInt8] {
        var out = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            out[i] = UInt8((high >> (8 * (7 - i))) & 0xff)
            out[8 + i] = UInt8((low >> (8 * (7 - i))) & 0xff)
        }
        return out
    }

    mutating func increment(byBlocks blocks: Int) {
        let n = UInt64(blocks)
        let (sum, overflow) = low.addingReportingOverflow(n)
        low = sum
        if overflow { high &+= 1 }
    }
}

/// Shared logic for AES-CTR + HMAC-SHA2 (ETM). Subclasses provide key/MAC sizes.
internal class AESCTRTransportProtection {
    private var outboundKey: SymmetricKey
    private var inboundKey: SymmetricKey
    private var outboundCounter: SSHCTRCounter
    private var inboundCounter: SSHCTRCounter
    private var outboundMACKey: SymmetricKey
    private var inboundMACKey: SymmetricKey
    private let keySizes: ExpectedKeySizes

    class var cipherName: String { fatalError("override") }
    class var macNames: [String] { fatalError("override") }
    class var macOutputBytes: Int { fatalError("override") }
    class func keySizes(forMac mac: String?) throws -> ExpectedKeySizes { fatalError("override") }
    class func computeMAC(key: SymmetricKey, message: [UInt8]) -> [UInt8] { fatalError("override") }

    required init(initialKeys: NIOSSHSessionKeys, mac: String?) throws {
        let sizes = try Self.keySizes(forMac: mac)
        guard initialKeys.outboundEncryptionKey.bitCount == sizes.encryptionKeySize * 8,
              initialKeys.inboundEncryptionKey.bitCount == sizes.encryptionKeySize * 8,
              initialKeys.outboundMACKey.bitCount == sizes.macKeySize * 8,
              initialKeys.inboundMACKey.bitCount == sizes.macKeySize * 8 else {
            throw NIOSSHError.invalidKeySize
        }
        self.keySizes = sizes
        self.outboundKey = initialKeys.outboundEncryptionKey
        self.inboundKey = initialKeys.inboundEncryptionKey
        self.outboundCounter = try SSHCTRCounter(iv: initialKeys.initialOutboundIV)
        self.inboundCounter = try SSHCTRCounter(iv: initialKeys.initialInboundIV)
        self.outboundMACKey = initialKeys.outboundMACKey
        self.inboundMACKey = initialKeys.inboundMACKey
    }
}

extension AESCTRTransportProtection: NIOSSHTransportProtection {
    static var cipherBlockSize: Int { 16 }

    var macBytes: Int { Self.macOutputBytes }

    func updateKeys(_ newKeys: NIOSSHSessionKeys) throws {
        guard newKeys.outboundEncryptionKey.bitCount == keySizes.encryptionKeySize * 8,
              newKeys.inboundEncryptionKey.bitCount == keySizes.encryptionKeySize * 8,
              newKeys.outboundMACKey.bitCount == keySizes.macKeySize * 8,
              newKeys.inboundMACKey.bitCount == keySizes.macKeySize * 8 else {
            throw NIOSSHError.invalidKeySize
        }
        self.outboundKey = newKeys.outboundEncryptionKey
        self.inboundKey = newKeys.inboundEncryptionKey
        self.outboundCounter = try SSHCTRCounter(iv: newKeys.initialOutboundIV)
        self.inboundCounter = try SSHCTRCounter(iv: newKeys.initialInboundIV)
        self.outboundMACKey = newKeys.outboundMACKey
        self.inboundMACKey = newKeys.inboundMACKey
    }

    func decryptFirstBlock(_: inout ByteBuffer) throws {
        // ETM: the packet length is transmitted in the clear, so there is
        // nothing to decrypt up front (same as the @openssh AEAD modes).
    }

    func decryptAndVerifyRemainingPacket(_ source: inout ByteBuffer, sequenceNumber: UInt32) throws -> ByteBuffer {
        let macLength = Self.macOutputBytes
        var plaintext: Data

        do {
            guard let lengthView = source.readSlice(length: 4)?.readableBytesView else {
                throw NIOSSHError.invalidEncryptedPacketLength
            }
            let length = lengthView.reduce(0) { (UInt32($0) << 8) | UInt32($1) }
            let lengthBytes = Array(lengthView)

            guard length > 0, length % UInt32(Self.cipherBlockSize) == 0,
                  let ciphertextView = source.readSlice(length: Int(length))?.readableBytesView,
                  let macView = source.readSlice(length: macLength)?.readableBytesView else {
                throw NIOSSHError.invalidEncryptedPacketLength
            }
            let ciphertext = Array(ciphertextView)
            let receivedMAC = Array(macView)

            // ETM: verify HMAC over seqnum || length || ciphertext BEFORE
            // decrypting, in constant time.
            var macInput = sequenceNumber.bigEndianBytes
            macInput.append(contentsOf: lengthBytes)
            macInput.append(contentsOf: ciphertext)
            guard Self.verifyMAC(key: inboundMACKey, message: macInput, expected: receivedMAC, outputBytes: macLength) else {
                throw NIOSSHError.invalidDecryptedPlaintextLength
            }

            let nonce = try AES._CTR.Nonce(nonceBytes: inboundCounter.nonceBytes)
            plaintext = try AES._CTR.decrypt(ciphertext, using: inboundKey, nonce: nonce)
            inboundCounter.increment(byBlocks: ciphertext.count / Self.cipherBlockSize)

            guard plaintext.count == ciphertext.count else {
                throw NIOSSHError.invalidDecryptedPlaintextLength
            }
        }

        try plaintext.removePaddingBytes()
        source.prependData(plaintext)
        return source.readSlice(length: plaintext.count)!
    }

    func encryptPacket(_ packet: NIOSSHEncryptablePayload, to outboundBuffer: inout ByteBuffer, sequenceNumber: UInt32) throws {
        let packetLengthIndex = outboundBuffer.writerIndex
        let packetLengthLength = MemoryLayout<UInt32>.size
        let packetPaddingIndex = outboundBuffer.writerIndex + packetLengthLength
        let packetPaddingLength = MemoryLayout<UInt8>.size

        outboundBuffer.moveWriterIndex(forwardBy: packetLengthLength + packetPaddingLength)
        let payloadBytes = outboundBuffer.writeEncryptablePayload(packet)

        // ETM: the length is not encrypted, so only the padding-length byte,
        // payload, and padding form the encrypted region; pad that to a block
        // multiple with at least 4 padding bytes.
        var encryptedBufferSize = payloadBytes + packetPaddingLength
        var necessaryPaddingBytes = Self.cipherBlockSize - (encryptedBufferSize % Self.cipherBlockSize)
        if necessaryPaddingBytes < 4 {
            necessaryPaddingBytes += Self.cipherBlockSize
        }
        encryptedBufferSize += outboundBuffer.writeSSHPaddingBytes(count: necessaryPaddingBytes)
        precondition(encryptedBufferSize % Self.cipherBlockSize == 0)

        outboundBuffer.setInteger(UInt32(encryptedBufferSize), at: packetLengthIndex)
        outboundBuffer.setInteger(UInt8(necessaryPaddingBytes), at: packetPaddingIndex)

        let plaintext = Array(outboundBuffer.viewBytes(at: packetPaddingIndex, length: encryptedBufferSize)!)
        let nonce = try AES._CTR.Nonce(nonceBytes: outboundCounter.nonceBytes)
        let ciphertext = Array(try AES._CTR.encrypt(plaintext, using: outboundKey, nonce: nonce))
        outboundCounter.increment(byBlocks: encryptedBufferSize / Self.cipherBlockSize)
        outboundBuffer.setContiguousBytes(ciphertext, at: packetPaddingIndex)

        // MAC over seqnum || length(clear) || ciphertext.
        var macInput = sequenceNumber.bigEndianBytes
        macInput.append(contentsOf: outboundBuffer.viewBytes(at: packetLengthIndex, length: packetLengthLength)!)
        macInput.append(contentsOf: ciphertext)
        let mac = Self.computeMAC(key: outboundMACKey, message: macInput)
        _ = outboundBuffer.writeBytes(mac)
    }

    class func verifyMAC(key: SymmetricKey, message: [UInt8], expected: [UInt8], outputBytes: Int) -> Bool {
        let computed = computeMAC(key: key, message: message)
        guard computed.count == expected.count else { return false }
        // Constant-time comparison.
        var diff: UInt8 = 0
        for (a, b) in zip(computed, expected) { diff |= a ^ b }
        return diff == 0
    }
}

private extension UInt32 {
    var bigEndianBytes: [UInt8] {
        [UInt8((self >> 24) & 0xff), UInt8((self >> 16) & 0xff), UInt8((self >> 8) & 0xff), UInt8(self & 0xff)]
    }
}

private extension ByteBuffer {
    mutating func prependData(_ data: Data) {
        self.moveReaderIndex(to: self.readerIndex - data.count)
        self.setContiguousBytes(data, at: self.readerIndex)
    }
}

private extension Data {
    /// Strips SSH padding: the first byte is the padding length; remove it and
    /// that many trailing padding bytes, leaving the payload.
    mutating func removePaddingBytes() throws {
        guard let paddingLength = self.first, paddingLength >= 4 else {
            throw NIOSSHError.insufficientPadding
        }
        let contentStartIndex = self.index(after: self.startIndex)
        guard let contentEndIndex = self.index(self.endIndex, offsetBy: -Int(paddingLength), limitedBy: contentStartIndex) else {
            throw NIOSSHError.excessPadding
        }
        self = self[contentStartIndex ..< contentEndIndex]
    }
}

// MARK: - Concrete schemes

final class AES256CTRSHA256TransportProtection: AESCTRTransportProtection {
    override static var cipherName: String { "aes256-ctr" }
    override static var macNames: [String] { ["hmac-sha2-256-etm@openssh.com"] }
    override static var macOutputBytes: Int { 32 }
    override static func keySizes(forMac mac: String?) throws -> ExpectedKeySizes {
        .init(ivSize: 16, encryptionKeySize: 32, macKeySize: 32)
    }
    override static func computeMAC(key: SymmetricKey, message: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
    }
}

final class AES256CTRSHA512TransportProtection: AESCTRTransportProtection {
    override static var cipherName: String { "aes256-ctr" }
    override static var macNames: [String] { ["hmac-sha2-512-etm@openssh.com"] }
    override static var macOutputBytes: Int { 64 }
    override static func keySizes(forMac mac: String?) throws -> ExpectedKeySizes {
        .init(ivSize: 16, encryptionKeySize: 32, macKeySize: 64)
    }
    override static func computeMAC(key: SymmetricKey, message: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
    }
}

final class AES128CTRSHA256TransportProtection: AESCTRTransportProtection {
    override static var cipherName: String { "aes128-ctr" }
    override static var macNames: [String] { ["hmac-sha2-256-etm@openssh.com"] }
    override static var macOutputBytes: Int { 32 }
    override static func keySizes(forMac mac: String?) throws -> ExpectedKeySizes {
        .init(ivSize: 16, encryptionKeySize: 16, macKeySize: 32)
    }
    override static func computeMAC(key: SymmetricKey, message: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
    }
}

final class AES128CTRSHA512TransportProtection: AESCTRTransportProtection {
    override static var cipherName: String { "aes128-ctr" }
    override static var macNames: [String] { ["hmac-sha2-512-etm@openssh.com"] }
    override static var macOutputBytes: Int { 64 }
    override static func keySizes(forMac mac: String?) throws -> ExpectedKeySizes {
        .init(ivSize: 16, encryptionKeySize: 16, macKeySize: 64)
    }
    override static func computeMAC(key: SymmetricKey, message: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
    }
}
