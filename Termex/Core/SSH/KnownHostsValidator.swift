import SSHCore
@preconcurrency import NIOSSH

struct KnownHostsValidator: SSHHostKeyValidating {
    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        try await KnownHostsStore.shared.validate(
            hostname: host.hostname,
            port: host.port,
            publicKey: key
        )
    }
}
