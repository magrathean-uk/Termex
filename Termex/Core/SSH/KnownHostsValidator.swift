import SSHCore
import SwiftData
@preconcurrency import NIOSSH

struct KnownHostsValidator: SSHHostKeyValidating {
    let container: ModelContainer

    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        try await KnownHostsStore.shared.validate(
            hostname: host.hostname,
            port: host.port,
            publicKey: key,
            container: container
        )
    }
}
