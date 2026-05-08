import Foundation
import AgentKit
import SSHCore

actor TermexAgentProvider: AgentIdentityProvider {
    struct Entry: Sendable, Hashable {
        let publicKey: Data
        let keychainID: String
        let comment: String
        let passphrase: String?
    }

    private let entries: [Entry]
    private let secureStore: SecureStoreAdapter
    private let securityKeyProvider: (any OpenSSHSecurityKeySignProvider)?

    init(
        entries: [Entry],
        secureStore: SecureStoreAdapter = .live,
        securityKeyProvider: (any OpenSSHSecurityKeySignProvider)? = nil
    ) {
        self.entries = entries
        self.secureStore = secureStore
        self.securityKeyProvider = securityKeyProvider
    }

    func listIdentities() async throws -> [AgentIdentity] {
        entries.map { AgentIdentity(publicKey: $0.publicKey, comment: $0.comment) }
    }

    func sign(publicKey: Data, data: Data, flags: UInt32) async throws -> Data {
        guard let entry = entries.first(where: { $0.publicKey == publicKey }) else {
            throw AgentProviderError.keyNotFound
        }
        guard let keyData = secureStore.read(entry.keychainID) else {
            throw AgentProviderError.keyNotFound
        }

        if let securityKeySignature = try await signSecurityKey(
            entry: entry,
            keyData: keyData,
            data: data
        ) {
            return securityKeySignature
        }

        let signer = try makeSigner(for: entry, keyData: keyData)
        let rsaAlgorithm = rsaAlgorithm(for: flags)
        return try signer.sign(data: data, rsaAlgorithm: rsaAlgorithm)
    }

    private func signSecurityKey(entry: Entry, keyData: Data, data: Data) async throws -> Data? {
        guard let securityKeyProvider else { return nil }
        let keyInfo =
            (try? OpenSSHPrivateKeyParser.securityKeyInfo(keyData, passphrase: nil))
            ?? (entry.passphrase.flatMap {
                try? OpenSSHPrivateKeyParser.securityKeyInfo(keyData, passphrase: $0)
            })
        guard let keyInfo else { return nil }

        let publicInfo = try OpenSSHPrivateKeyParser.publicKeyInfo(keyData)
        guard publicInfo.data == entry.publicKey else {
            throw AgentProviderError.keyNotFound
        }
        return try await OpenSSHSecurityKeyChallengeSigner(
            keyInfo: keyInfo,
            provider: securityKeyProvider
        ).sign(message: data)
    }

    private func makeSigner(for entry: Entry, keyData: Data) throws -> SSHKeySigner {
        if let signer = try? OpenSSHPrivateKeyParser.parseSigner(keyData, passphrase: nil) {
            return signer
        }
        if let passphrase = entry.passphrase,
           let signer = try? OpenSSHPrivateKeyParser.parseSigner(
               keyData, passphrase: passphrase)
        {
            return signer
        }
        throw AgentProviderError.keyLocked(entry.comment)
    }
}

enum AgentProviderError: LocalizedError {
    case keyNotFound
    case keyLocked(String)

    var errorDescription: String? {
        switch self {
        case .keyNotFound:
            return "Agent key not found."
        case .keyLocked(let displayName):
            return "Agent key \(displayName) is locked."
        }
    }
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
