import SSHCore
import SwiftData
@preconcurrency import NIOSSH

struct KnownHostsValidator: SSHHostKeyValidating {
    let container: ModelContainer
    private let trust: any KnownHostsTrustValidating

    init(container: ModelContainer, trust: any KnownHostsTrustValidating = KnownHostsStore.shared) {
        self.container = container
        self.trust = trust
    }

    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        try await trust.validate(
            hostname: host.hostname,
            port: host.port,
            publicKey: key,
            container: container
        )
    }
}
