import Foundation
import CryptoKit
import SSHCore

enum SecurityKeySignProviderFactory {
    static var isCTAPAvailable: Bool {
        makeProvider() != nil
    }

    /// Nothing signs with a hardware key yet. Debug builds can use the fake one.
    static func makeProvider() -> (any OpenSSHSecurityKeySignProvider)? {
        #if DEBUG
        if UITestBootstrap.usesFakeSecurityKeySigner {
            return FakeOpenSSHSecurityKeySignProvider()
        }
        #endif
        return nil
    }
}

#if DEBUG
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
#endif
