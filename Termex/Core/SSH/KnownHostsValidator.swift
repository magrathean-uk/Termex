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
        try await trust.validate(
            hostname: host.hostname,
            port: host.port,
            publicKey: key,
            container: container,
            sshfpPolicy: host.sshfpCheck ? SSHFPPolicy(resolver: sshfpResolver) : nil
        )
    }
}
