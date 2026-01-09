import Foundation
import AgentKit
import SSHCore

actor TermexAgentProvider: AgentIdentityProvider {
    struct Entry: Sendable, Hashable {
        let publicKey: Data
        let keychainID: String
        let comment: String
    }

    private let entries: [Entry]

    init(entries: [Entry]) {
        self.entries = entries
    }

    func listIdentities() async throws -> [AgentIdentity] {
        entries.map { AgentIdentity(publicKey: $0.publicKey, comment: $0.comment) }
    }

    func sign(publicKey: Data, data: Data, flags: UInt32) async throws -> Data {
        guard let entry = entries.first(where: { $0.publicKey == publicKey }) else {
            throw AgentProviderError.keyNotFound
        }
        guard let keyData = LocalSecureStore.read(id: entry.keychainID) else {
            throw AgentProviderError.keyNotFound
        }

        let signer = try OpenSSHPrivateKeyParser.parseSigner(keyData, passphrase: nil)
        let rsaAlgorithm = rsaAlgorithm(for: flags)
        return try signer.sign(data: data, rsaAlgorithm: rsaAlgorithm)
    }
}

enum AgentProviderError: Error {
    case keyNotFound
}

private func rsaAlgorithm(for flags: UInt32) -> RSAKeyAlgorithm? {
    if flags & AgentSignatureFlags.rsaSha2_512 != 0 {
        return .rsaSha512
    }
    if flags & AgentSignatureFlags.rsaSha2_256 != 0 {
        return .rsaSha256
    }
    if flags & AgentSignatureFlags.oldSignature != 0 {
        return .sshRsa
    }
    return nil
}
