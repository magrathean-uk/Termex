// Fuzz target: NIOSSH SSHPacketParser, the inbound byte stream of an SSH connection.
//
// Input layout:  byte 0 = mode flags, byte 1 = chunk size, rest = stream bytes.
//   mode bit 0     : 0 client side parser (accepts a banner preamble), 1 server side parser
//   mode bits 1-2  : 0 plaintext stream from the very first byte (version line, then cleartext packets)
//                    1 version line is supplied by the harness, the rest is parsed through an identity
//                      transport protection (no crypto) so the encrypted-state machine and framing run
//                      on attacker-chosen bytes; mac length = bits 3-6 (0-15)
//                    2 version line supplied, then the harness AES-128-GCM seals records cut out of the input
//                      (each record: one length byte, bit 7 = flip a tag bit, then that many plaintext bytes
//                      zero padded to the 16 byte block), so authenticated decryption succeeds
//                    3 version line supplied, rest fed raw to the AES-128-GCM parser (tag check must fail)
// The rest of the input is fed in chunks of `chunk` bytes (0 = all at once); nextPacket() is drained after each.
//
// Oracles: sequenceNumber advances by exactly one per returned packet; nothing may trap (precondition/overflow);
// buffered state is bounded by the input. Caps: max_len 65536; at most 4096 packets drained per input.
import Foundation
import NIOCore
import Crypto
@testable import NIOSSH

private let allocator = ByteBufferAllocator()

/// Fuzz-only transport protection: framing as in RFC 4253 with no encryption and a configurable MAC length.
private final class IdentityProtection: NIOSSHTransportProtection {
    static var cipherName: String { "identity" }
    static var macNames: [String] { [] }
    static var cipherBlockSize: Int { 8 }
    static func keySizes(forMac mac: String?) throws -> ExpectedKeySizes {
        ExpectedKeySizes(ivSize: 0, encryptionKeySize: 0, macKeySize: 0)
    }
    let macBytes: Int
    init(macBytes: Int) { self.macBytes = macBytes }
    required init(initialKeys: NIOSSHSessionKeys, mac: String?) throws { self.macBytes = 0 }
    func updateKeys(_ newKeys: NIOSSHSessionKeys) throws {}
    func decryptFirstBlock(_ source: inout ByteBuffer) throws {}
    func decryptAndVerifyRemainingPacket(_ source: inout ByteBuffer, sequenceNumber: UInt32) throws -> ByteBuffer {
        guard source.readSlice(length: 4) != nil, source.readableBytes >= macBytes,
              var body = source.readSlice(length: source.readableBytes - macBytes),
              source.readSlice(length: macBytes) != nil
        else { throw NIOSSHError.invalidEncryptedPacketLength }
        guard let padding = body.readInteger(as: UInt8.self) else { throw NIOSSHError.insufficientPadding }
        guard let payload = body.readSlice(length: body.readableBytes - Int(padding)) else {
            throw NIOSSHError.excessPadding
        }
        return payload
    }
    func encryptPacket(_ packet: NIOSSHEncryptablePayload, to outboundBuffer: inout ByteBuffer, sequenceNumber: UInt32) throws {}
}

private let gcmKey = SymmetricKey(data: [UInt8](repeating: 0x42, count: 16))

private func makeGCM() -> AES128GCMOpenSSHTransportProtection {
    let keys = NIOSSHSessionKeys(
        initialInboundIV: [UInt8](repeating: 0, count: 12), initialOutboundIV: [UInt8](repeating: 0, count: 12),
        inboundEncryptionKey: gcmKey, outboundEncryptionKey: gcmKey,
        inboundMACKey: gcmKey, outboundMACKey: gcmKey)
    return try! AES128GCMOpenSSHTransportProtection(initialKeys: keys, mac: nil)
}

/// Seals `records` cut from `body` the way the peer would: length(4) || ciphertext || tag, nonce = counter.
private func sealRecords(_ body: ArraySlice<UInt8>) -> [UInt8] {
    var out: [UInt8] = []
    var i = body.startIndex
    var counter: UInt64 = 0
    var records = 0
    while i < body.endIndex, records < 512 {
        let head = body[i]
        i += 1
        let flip = head & 0x80 != 0
        let want = Int(head & 0x7F)
        let take = min(want, body.endIndex - i)
        var plain = Array(body[i..<(i + take)])
        i += take
        if plain.isEmpty { plain = [0] }
        while plain.count % 16 != 0 { plain.append(0) }
        var nonceBytes = [UInt8](repeating: 0, count: 4)
        withUnsafeBytes(of: counter.bigEndian) { nonceBytes.append(contentsOf: $0) }
        counter &+= 1
        var length = UInt32(plain.count).bigEndian
        let lengthBytes = withUnsafeBytes(of: &length) { Array($0) }
        guard let nonce = try? AES.GCM.Nonce(data: nonceBytes),
              let box = try? AES.GCM.seal(plain, using: gcmKey, nonce: nonce, authenticating: lengthBytes)
        else { continue }
        var tag = Array(box.tag)
        if flip { tag[tag.count - 1] ^= 0x01 }
        out += lengthBytes
        out += Array(box.ciphertext)
        out += tag
        records += 1
    }
    return out
}

private func drain(_ parser: inout SSHPacketParser, installing: (() -> NIOSSHTransportProtection)?, installed: inout Bool) -> Bool {
    var packets = 0
    while packets < 4096 {
        let before = parser.sequenceNumber
        let message: SSHMessage?
        do { message = try parser.nextPacket() } catch { return false }
        guard let message else { return true }
        packets += 1
        if case .version = message {
            if parser.sequenceNumber != before { fatalError("version line must not advance the sequence number") }
            if let installing, !installed {
                parser.addEncryption(installing())
                installed = true
            }
        } else if parser.sequenceNumber != before &+ 1 {
            fatalError("sequence number advanced by \(parser.sequenceNumber &- before) for one packet")
        }
    }
    return true
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ data: UnsafePointer<UInt8>?, _ size: Int) -> CInt {
    guard let data, size >= 2, size <= 65536 else { return 0 }
    let input = UnsafeBufferPointer(start: data, count: size)
    let mode = input[0]
    let chunk = Int(input[1])
    var body = Array(input[2...])

    let isServer = mode & 1 != 0
    let style = (mode >> 1) & 3
    var parser = SSHPacketParser(isServer: isServer, allocator: allocator)
    var installed = false
    var installer: (() -> NIOSSHTransportProtection)?

    if style != 0 {
        // The harness supplies a valid identification line, then switches the parser to the chosen protection.
        var line = allocator.buffer(string: "SSH-2.0-fuzz\r\n")
        parser.append(bytes: &line)
        switch style {
        case 1:
            let macBytes = Int((mode >> 3) & 0x0F)
            installer = { IdentityProtection(macBytes: macBytes) }
        case 2:
            installer = { makeGCM() }
            body = sealRecords(body[...])
        default:
            installer = { makeGCM() }
        }
        if !drain(&parser, installing: installer, installed: &installed) { return 0 }
        if !installed { return 0 }
    }

    var offset = 0
    let step = chunk == 0 ? max(body.count, 1) : chunk
    while offset < body.count {
        let end = min(offset + step, body.count)
        var piece = allocator.buffer(bytes: body[offset..<end])
        parser.append(bytes: &piece)
        offset = end
        if !drain(&parser, installing: nil, installed: &installed) { return 0 }
    }
    return 0
}
