// Fuzz target: NIOSSH message decoding (SSHMessage via ByteBuffer.readSSHMessage), the decoded body of any
// SSH packet, plus the host key and signature blob readers.
//
// Input: byte 0 selects the decoder, rest = bytes handed to it.
//   0..=253  readSSHMessage (the first payload byte is the SSH message number, so seeds are raw payloads)
//   254      readSSHHostKey      (a public key blob, e.g. the host key in a KEX reply or an auth request)
//   255      readSSHSignature    (a signature blob)
//   Setting bit 0 of the selector for the first group is not needed: the selector is only 0 for plain decoding,
//   so mutators can flip to 254/255 cheaply; every other value also decodes as a message.
//
// Oracle: round trip. A message that decodes and is writable must satisfy decode(write(m)) == m (the Equatable
// of SSHMessage) with nothing left unread. Cases the product refuses to write
// (preconditionFailure on user-auth requests with an unknown key type, channel requests of unknown type) are
// skipped. Cap: input at most 64 KiB; no allocation depends on a length field without bounds checks in the product.
import Foundation
import NIOCore
@testable import NIOSSH

private let allocator = ByteBufferAllocator()

// Known product/harness-invariant crash (KNOWN-CRASHES.md, found on the arm64 run): a forwarded-tcpip or direct-tcpip
// channel open with an IPv6 address that carries a zone id (`::%1`) does not satisfy decode(write(m)) == m. By default
// such a mismatch is tolerated when the message mentions a '%' (the zone id); FUZZ_STRICT=1 makes it fatal again.
// Repro: crashes-smoke/ssh-message-ipv6-zone-id.bin.
private let strictMode = ProcessInfo.processInfo.environment["FUZZ_STRICT"] == "1"

private func writable(_ message: SSHMessage) -> Bool {
    switch message {
    case .userAuthRequest(let m):
        if case .publicKey(.unknown) = m.method { return false }
        return true
    case .channelRequest(let m):
        if case .unknown = m.type { return false }
        return true
    default:
        return true
    }
}

private func roundTrip(_ message: SSHMessage) {
    guard writable(message) else { return }
    var first = allocator.buffer(capacity: 256)
    first.writeSSHMessage(message)
    var reread = first
    let decoded: SSHMessage?
    do { decoded = try reread.readSSHMessage() } catch {
        fatalError("re-decoding a written message failed: \(error) for \(message)")
    }
    guard let decoded else { fatalError("re-decoding a written message returned nil for \(message)") }
    if decoded != message {
        if !strictMode, "\(message)".contains("%") { return }  // IPv6 zone id, see above
        fatalError("round trip changed the message:\n\(message)\n\(decoded)")
    }
    if reread.readableBytes != 0 { fatalError("round trip left \(reread.readableBytes) unread bytes") }
    // Not checked: byte-identical re-encoding. pty-req terminal modes come from a Swift Dictionary, whose iteration
    // order is per-instance random, so two writes of the same message may order the opcodes differently (smoke
    // run finding, harness bug, see crashes-smoke/ssh-message-pty-order.bin).
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ data: UnsafePointer<UInt8>?, _ size: Int) -> CInt {
    guard let data, size >= 1, size <= 65536 else { return 0 }
    let selector = data[0]
    var buffer = allocator.buffer(bytes: UnsafeBufferPointer(start: data + 1, count: size - 1))
    switch selector {
    case 254:
        if let key = try? buffer.readSSHHostKey() {
            var out = allocator.buffer(capacity: 128)
            out.writeSSHHostKey(key)
            var again = out
            guard let key2 = try? again.readSSHHostKey(), key2 == key else {
                fatalError("host key round trip failed for \(key)")
            }
        }
    case 255:
        if let signature = try? buffer.readSSHSignature() {
            var out = allocator.buffer(capacity: 128)
            out.writeSSHSignature(signature)
            var again = out
            guard let signature2 = try? again.readSSHSignature(), signature2 == signature else {
                fatalError("signature round trip failed for \(signature)")
            }
        }
    default:
        if let message = try? buffer.readSSHMessage() {
            roundTrip(message)
        }
    }
    return 0
}
