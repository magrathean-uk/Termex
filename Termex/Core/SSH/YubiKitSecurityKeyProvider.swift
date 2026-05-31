import Foundation
import CryptoKit
import SSHCore

enum SecurityKeySignProviderFactory {
    static var isCTAPAvailable: Bool {
        if ProcessInfo.processInfo.environment["TERMEX_FAKE_FIDO_SIGNER"] == "1" {
            return true
        }
        return false
    }

    static func makeProvider() -> (any OpenSSHSecurityKeySignProvider)? {
        if ProcessInfo.processInfo.environment["TERMEX_FAKE_FIDO_SIGNER"] == "1" {
            return FakeOpenSSHSecurityKeySignProvider()
        }
        return nil
    }
}

actor FakeOpenSSHSecurityKeySignProvider: OpenSSHSecurityKeySignProvider {
    private var counter: UInt32 = 1

    func sign(_ request: OpenSSHSecurityKeySignRequest) async throws -> OpenSSHSecurityKeySignResponse {
        var payload = request.message
        payload.append(request.keyHandle)
        payload.append(Data(request.application.utf8))
        let digest = Data(SHA256.hash(data: payload))
        let material: OpenSSHSecurityKeySignatureMaterial
        switch request.algorithm {
        case .ed25519:
            material = .ed25519(digest + digest)
        case .ecdsaP256:
            material = .ecdsaP256RawRS(digest + digest)
        }
        defer { counter += 1 }
        return OpenSSHSecurityKeySignResponse(signature: material, flags: 0x01, counter: counter)
    }
}
