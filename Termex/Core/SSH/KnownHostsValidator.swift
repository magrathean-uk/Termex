import SSHCore
import SwiftData
@preconcurrency import NIOSSH

struct KnownHostsValidator: SSHHostKeyValidating {
    let container: ModelContainer
    private let trust: any KnownHostsTrustValidating
    private let sshfpResolver: any SSHFPResolving

    init(
        container: ModelContainer,
        trust: any KnownHostsTrustValidating = KnownHostsStore.shared,
        sshfpResolver: any SSHFPResolving = DNSOverHTTPSSSHFPResolver()
    ) {
        self.container = container
        self.trust = trust
        self.sshfpResolver = sshfpResolver
    }

    var usesLiveSSHFPResolver: Bool {
        sshfpResolver is DNSOverHTTPSSSHFPResolver
    }

    func validate(host: SSHHost, key: NIOSSHPublicKey) async throws {
        try await validate(host: host, jumpHosts: [], key: key)
    }

    /// `jumpHosts` are the hosts that the connection goes through, in order.
    func validate(host: SSHHost, jumpHosts: [SSHHost], key: NIOSSHPublicKey) async throws {
        try await trust.validate(
            hostname: host.hostname,
            port: host.port,
            publicKey: key,
            container: container,
            sshfpPolicy: host.sshfpCheck ? SSHFPPolicy(resolver: sshfpResolver) : nil,
            jumpHosts: jumpHosts.map { $0.port == 22 ? $0.hostname : "\($0.hostname):\($0.port)" }
        )
    }

    /// The key types to ask the server for first. A server has one key for each type, so asking
    /// for another type than the trusted one makes an unchanged server look changed.
    func trustedKeyTypes(for host: SSHHost) async -> [String] {
        await trust.trustedKeyTypes(hostname: host.hostname, port: host.port, container: container)
    }
}
