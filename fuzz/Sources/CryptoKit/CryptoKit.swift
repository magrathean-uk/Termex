// Fuzz-only shim. NOT part of the app.
//
// The product sources SSHHybridKEX (ML-KEM-768 + X25519 exchange, RFC 10042 key schedule) and
// NIOSSH/HybridKeyExchange.swift are guarded by `#if canImport(CryptoKit)` because Apple's CryptoKit is the only
// provider on device. On Linux this module stands in for it by re-exporting swift-crypto, whose `Crypto`
// module has the same API names (SHA256, SymmetricKey, SharedSecret, Curve25519, MLKEM768). That lets the
// unchanged product files compile and run under the fuzzer on Linux (x86_64 and aarch64).
import Foundation
@_exported import Crypto

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// C11 Annex K `memset_s` exists on Apple platforms (SSHKeySchedule uses it to wipe derived key bytes) but not in glibc.
@discardableResult
public func memset_s(_ s: UnsafeMutableRawPointer?, _ smax: Int, _ c: Int32, _ n: Int) -> Int32 {
    guard let s, n >= 0, smax >= n else { return -1 }
    // volatile-style write so the optimiser keeps the wipe
    let p = s.assumingMemoryBound(to: UInt8.self)
    for i in 0..<n { p[i] = UInt8(truncatingIfNeeded: c) }
    return 0
}
