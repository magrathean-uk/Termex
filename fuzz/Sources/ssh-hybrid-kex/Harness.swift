// Fuzz target: SSHHybridKEX (mlkem768x25519-sha256, RFC 10042): the server field decode on the client side
// (`Client.finish`), the client field validation on the server side (`respond(to:)`, the FIPS 203 canonical
// encoding check and the X25519 low-order check), and the SSH string framing / key schedule.
//
// Input: byte 0 = mode, rest = field bytes.
//   mode % 6
//   0  respond(to:)           raw bytes as the client field (any length; exact length 1216 reaches the checks)
//   1  respond(to:)           bytes zero padded or cut to exactly 1216 so every input reaches canonical()/X25519
//   2  Client.finish          raw bytes as the server field
//   3  Client.finish          bytes padded or cut to exactly 1120
//   4  round trip             Client() -> respond(client.publicField) -> finish(serverField) must agree on the
//                             shared secret and a second finish() on the same client must fail; then the input is
//                             XORed into the server field (a modified field must never trap)
//   5  key schedule           exchangeHash(prefix:) / Derivation.derive with input-driven lengths; checks that a
//                             shorter derivation is a prefix of a longer one (RFC 4253 7.2 stream extension),
//                             SSH string framing via the Transcript API with arbitrary field lengths
// Caps: derive length at most 1024 bytes per call; input at most 8 KiB. ML-KEM keygen/encapsulate are
// randomised inside the library, so mode 4 repeats are not bit-identical, only equal in outcome.
import Foundation
import Crypto
import SSHHybridKEX

private func fit(_ bytes: ArraySlice<UInt8>, to length: Int) -> Data {
    var d = Data(bytes.prefix(length))
    if d.count < length { d.append(Data(count: length - d.count)) }
    return d
}

private func secretBytes(_ key: SymmetricKey) -> [UInt8] { key.withUnsafeBytes { Array($0) } }

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ data: UnsafePointer<UInt8>?, _ size: Int) -> CInt {
    guard let data, size >= 1, size <= 8192 else { return 0 }
    let bytes = Array(UnsafeBufferPointer(start: data, count: size))
    let mode = bytes[0] % 6
    let body = bytes[1...]

    switch mode {
    case 0:
        _ = try? MLKEM768X25519.respond(to: Data(body))
    case 1:
        _ = try? MLKEM768X25519.respond(to: fit(body, to: MLKEM768X25519.clientFieldLength))
    case 2:
        guard let client = try? MLKEM768X25519.Client() else { return 0 }
        _ = try? client.finish(serverField: Data(body))
    case 3:
        guard let client = try? MLKEM768X25519.Client() else { return 0 }
        _ = try? client.finish(serverField: fit(body, to: MLKEM768X25519.serverFieldLength))
    case 4:
        guard let client = try? MLKEM768X25519.Client() else { return 0 }
        guard let (serverField, serverSecret) = try? MLKEM768X25519.respond(to: client.publicField) else {
            fatalError("respond() rejected a freshly generated client field")
        }
        guard serverField.count == MLKEM768X25519.serverFieldLength else { fatalError("server field length") }
        let clientSecret: SymmetricKey
        do { clientSecret = try client.finish(serverField: serverField) } catch {
            fatalError("finish() failed on an honest server field: \(error)")
        }
        if secretBytes(clientSecret) != secretBytes(serverSecret) { fatalError("client and server secrets differ") }
        // Second use of a client must fail.
        if (try? client.finish(serverField: serverField)) != nil { fatalError("Client reuse was accepted") }
        // Tamper with the honest field using the input as an XOR mask.
        var tampered = serverField
        for (i, b) in body.prefix(tampered.count).enumerated() { tampered[tampered.startIndex + i] ^= b }
        if let client2 = try? MLKEM768X25519.Client() {
            _ = try? client2.finish(serverField: tampered)
        }
    default:
        guard body.count >= 3 else { return 0 }
        let lenA = Int(body[body.startIndex] % 4) * 32 // 0, 32, 64, 96: session id length
        let derive1 = Int(body[body.startIndex + 1]) * 4 + 1
        let derive2 = Int(body[body.startIndex + 2]) * 4 + 1
        let rest = body.dropFirst(3)
        let secret = SymmetricKey(data: fit(rest, to: 32))
        let hash = fit(rest.dropFirst(32), to: 32)
        let session = lenA == 0 ? nil : fit(rest.dropFirst(64), to: lenA)
        if let schedule = try? SSHKeySchedule.Derivation(sharedSecret: secret, exchangeHash: hash, sessionID: session) {
            let key = SSHKeySchedule.Key.allCases[Int(body[body.startIndex]) / 4 % SSHKeySchedule.Key.allCases.count]
            let short = min(derive1, derive2), long = max(derive1, derive2)
            if let a = try? schedule.derive(key: key, length: short), let b = try? schedule.derive(key: key, length: long) {
                if secretBytes(a).count != short || secretBytes(b).count != long { fatalError("derive length") }
                if Array(secretBytes(b).prefix(short)) != secretBytes(a) { fatalError("derived key is not a prefix extension") }
            } else {
                fatalError("derive failed for valid lengths \(short) \(long)")
            }
            if let zero = try? schedule.derive(key: key, length: 0), zero.bitCount != 0 { fatalError("zero length key") }
            if (try? schedule.derive(key: key, length: -1)) != nil { fatalError("negative length accepted") }
        } else if session != nil || hash.count == 32 {
            // exchangeHash and secret are always valid here, so a failure means the session id was empty.
            if session?.isEmpty == false { fatalError("Derivation init failed for valid input") }
        }
        // Transcript framing: field lengths other than 1216/1120 must be rejected, exact lengths accepted.
        func chunk(_ n: Int) -> Data { fit(rest, to: n) }
        let transcript = SSHKeySchedule.Transcript(
            clientVersion: chunk(8), serverVersion: chunk(12), clientKexInit: chunk(40), serverKexInit: chunk(50),
            hostKey: chunk(51), clientField: chunk(1216), serverField: chunk(1120))
        guard let h = try? SSHKeySchedule.exchangeHash(transcript: transcript, sharedSecret: secret) else {
            fatalError("exchangeHash rejected a well-formed transcript")
        }
        let bad = SSHKeySchedule.Transcript(
            clientVersion: chunk(8), serverVersion: chunk(12), clientKexInit: chunk(40), serverKexInit: chunk(50),
            hostKey: chunk(51), clientField: chunk(Int(body[body.startIndex]) + 1 == 1216 ? 1217 : Int(body[body.startIndex]) + 1),
            serverField: chunk(1120))
        if (try? SSHKeySchedule.exchangeHash(transcript: bad, sharedSecret: secret)) != nil {
            fatalError("exchangeHash accepted a client field of the wrong length")
        }
        _ = h
    }
    return 0
}
