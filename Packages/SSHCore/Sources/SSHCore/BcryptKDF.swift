import Foundation
import Crypto
import CBcrypt

enum BcryptKDFError: Error {
    case deriveFailed
}

enum BcryptKDF {
    private static let initializeHash: Bool = {
        citadel_set_crypto_hash_sha512(termex_sha512)
        return true
    }()

    static func deriveKey(password: Data, salt: Data, rounds: UInt32, length: Int) throws -> Data {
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

@_cdecl("termex_sha512")
private func termex_sha512(
    _ output: UnsafeMutablePointer<UInt8>?,
    _ input: UnsafePointer<UInt8>?,
    _ inputLength: UInt64
) {
    guard let output, let input else {
        return
    }

    let data = Data(bytes: input, count: Int(inputLength))
    let digest = SHA512.hash(data: data)
    digest.withUnsafeBytes { digestBuffer in
        output.update(from: digestBuffer.bindMemory(to: UInt8.self).baseAddress!, count: digestBuffer.count)
    }
}
