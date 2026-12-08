// Seed generator for the targets that need real ML-KEM/X25519 material. Not a fuzz target.
// Usage: seedgen <seeds-dir>     (writes <seeds-dir>/ssh-hybrid-kex/*, <seeds-dir>/ssh-kex/hybrid-*)
// All keys are generated on the spot and thrown away; nothing here is a real credential.
import Foundation
import SSHHybridKEX

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "seeds")
func put(_ dir: String, _ name: String, _ bytes: [UInt8]) {
    let d = root.appendingPathComponent(dir)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    try? Data(bytes).write(to: d.appendingPathComponent(name))
}

let client = try! MLKEM768X25519.Client()
let (serverField, secret) = try! MLKEM768X25519.respond(to: client.publicField)
_ = secret
let clientField = [UInt8](client.publicField)
let serverBytes = [UInt8](serverField)

// ssh-hybrid-kex: mode byte then field. Modes: 0/1 respond, 2/3 finish, 4 round trip, 5 key schedule.
put("ssh-hybrid-kex", "respond-valid-raw", [0] + clientField)
put("ssh-hybrid-kex", "respond-valid-fit", [1] + clientField)
put("ssh-hybrid-kex", "respond-short", [0] + clientField.prefix(100))
var badCoeff = clientField
badCoeff[0] = 0xFF; badCoeff[1] = 0xFF   // coefficient >= q, must be rejected as non-canonical
put("ssh-hybrid-kex", "respond-noncanonical", [1] + badCoeff)
var lowOrder = clientField
for i in 1184..<1216 { lowOrder[i] = 0 }   // X25519 point of order 1: all-zero shared secret
put("ssh-hybrid-kex", "respond-lowparity-x25519", [1] + lowOrder)
put("ssh-hybrid-kex", "finish-valid-raw", [2] + serverBytes)
put("ssh-hybrid-kex", "finish-valid-fit", [3] + serverBytes)
put("ssh-hybrid-kex", "finish-short", [2] + serverBytes.prefix(1000))
put("ssh-hybrid-kex", "roundtrip", [4] + Array(repeating: 0, count: 8))
put("ssh-hybrid-kex", "roundtrip-xor", [4] + (0..<64).map { UInt8(truncatingIfNeeded: $0 &* 7) })
put("ssh-hybrid-kex", "schedule-a", [5, 0, 10, 20] + (0..<128).map { UInt8($0) })
put("ssh-hybrid-kex", "schedule-b", [5, 3, 255, 1] + (0..<128).map { UInt8(255 - $0) })
put("ssh-hybrid-kex", "schedule-c", [5, 1, 64, 65] + Array(repeating: 0x41, count: 100))

// ssh-kex: [flags][u16 L][KEXINIT payload][second message payload].
func str(_ s: String) -> [UInt8] { let b = Array(s.utf8); return u32(b.count) + b }
func u32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }
func kexInit(kex: String, hostKey: String, cipher: String, mac: String) -> [UInt8] {
    [20] + (0..<16).map { UInt8($0) } + str(kex) + str(hostKey) + str(cipher) + str(cipher) + str(mac) + str(mac)
        + str("none") + str("none") + str("") + str("") + [0] + u32(0)
}
func frame(_ flags: UInt8, _ first: [UInt8], _ second: [UInt8]) -> [UInt8] {
    [flags, UInt8(first.count >> 8), UInt8(first.count & 255)] + first + second
}
func publicKeyBlobEd25519() -> [UInt8] { str("ssh-ed25519") + str(String(decoding: [UInt8](repeating: 0x61, count: 32), as: UTF8.self)) }
let hostBlob = publicKeyBlobEd25519()
let sigBlob = str("ssh-ed25519") + u32(64) + [UInt8](repeating: 0x62, count: 64)
func reply(_ pub: [UInt8]) -> [UInt8] { [31] + u32(hostBlob.count) + hostBlob + u32(pub.count) + pub + u32(sigBlob.count) + sigBlob }
func ecdhInit(_ pub: [UInt8]) -> [UInt8] { [30] + u32(pub.count) + pub }

let hybridKex = kexInit(kex: "mlkem768x25519-sha256", hostKey: "ssh-ed25519", cipher: "aes128-gcm@openssh.com", mac: "hmac-sha2-256")
let curveKex = kexInit(kex: "curve25519-sha256", hostKey: "ssh-ed25519", cipher: "aes256-gcm@openssh.com", mac: "hmac-sha2-256")
put("ssh-kex", "client-hybrid-reply", frame(2, hybridKex, reply(serverBytes)))
put("ssh-kex", "client-hybrid-reply-short", frame(2, hybridKex, reply(Array(serverBytes.prefix(500)))))
put("ssh-kex", "client-curve-reply", frame(0, curveKex, reply([UInt8](repeating: 9, count: 32))))
put("ssh-kex", "server-hybrid-init", frame(3, hybridKex, ecdhInit(clientField)))
put("ssh-kex", "server-hybrid-init-noncanonical", frame(3, hybridKex, ecdhInit(badCoeff)))
put("ssh-kex", "server-curve-init", frame(1, curveKex, ecdhInit([UInt8](repeating: 7, count: 32))))
put("ssh-kex", "server-curve-init-ctr", frame(5, curveKex, ecdhInit([UInt8](repeating: 7, count: 32))))
put("ssh-kex", "client-nego-fail", frame(0, kexInit(kex: "diffie-hellman-group1-sha1", hostKey: "ssh-dss", cipher: "3des-cbc", mac: "hmac-md5"), reply([1, 2, 3])))
print("seeds written to \(root.path)")
