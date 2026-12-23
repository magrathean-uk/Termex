import Foundation
import Crypto
import CBcrypt

enum BcryptKDFError: Error {
    case deriveFailed
    case tooManyRounds
}

enum BcryptKDF {
    private static let initializeHash: Bool = {
        citadel_set_crypto_hash_sha512(termex_sha512)
        return true
    }()

    /// OpenSSH's default is 16 rounds; 1024 leaves generous headroom while
    /// stopping a crafted key from pinning a CPU for minutes.
    static let maximumRounds: UInt32 = 1024

    /// Synchronous and CPU-bound: call it off the NIO event loop. The C
    /// routine cannot be interrupted between rounds, so the cap above is what
    /// bounds the work; cancellation is honoured before it starts.
    static func deriveKey(password: Data, salt: Data, rounds: UInt32, length: Int) throws -> Data {
        guard rounds <= maximumRounds else {
            throw BcryptKDFError.tooManyRounds
        }
        try Task.checkCancellation()
        _ = initializeHash
        var derived = Data(count: length)
        let result = derived.withUnsafeMutableBytes { derivedBuffer in
            password.withUnsafeBytes { passwordBuffer in
                salt.withUnsafeBytes { saltBuffer in
                    citadel_bcrypt_pbkdf(
                        passwordBuffer.bindMemory(to: UInt8.self).baseAddress,
                        password.count,
                        saltBuffer.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        derivedBuffer.bindMemory(to: UInt8.self).baseAddress,
                        length,
                        rounds
                    )
                }
            }
        }

        guard result == 0 else {
            throw BcryptKDFError.deriveFailed
        }
        return derived
    }
}

// Registered as a C callback and invoked from libbcrypt on whichever thread is doing
// key parsing. Keep this function pure and stateless so crossing Swift actor isolation
// here stays safe even though @_cdecl bypasses Swift's usual concurrency checking.
@_cdecl("termex_sha512")
private func termex_sha512(
    _ output: UnsafeMutablePointer<UInt8>?,
    _ input: UnsafePointer<UInt8>?,
    _ inputLength: UInt64
) {
    guard let output, let input else {
        return
    }

    // The input can be the passphrase, so it is hashed in place and not copied.
    var hasher = SHA512()
    hasher.update(bufferPointer: UnsafeRawBufferPointer(start: input, count: Int(inputLength)))
    let digest = hasher.finalize()
    digest.withUnsafeBytes { digestBuffer in
        output.update(from: digestBuffer.bindMemory(to: UInt8.self).baseAddress!, count: digestBuffer.count)
    }
}
