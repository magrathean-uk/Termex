import Foundation
import AgentKit
import SSHCore

/// Lives as long as the connection, so it holds no passphrase itself: a copy would outlive the time
/// limit of the passphrase cache.
actor TermexAgentProvider: AgentIdentityProvider {
    /// Where the passphrase of an encrypted key is looked up for each signature.
    enum PassphraseSource: Sendable, Hashable {
        /// The user saved it with the key, under this Keychain identifier.
        case saved(String)
        /// The user typed it. Once the cache has dropped it, the key no longer signs.
        case unlockCache
    }

    struct Entry: Sendable, Hashable {
        let publicKey: Data
        let keychainID: String
        let comment: String
        /// nil for a key without a passphrase.
        let passphrase: PassphraseSource?
        /// The end of a certificate that was valid when the connection was made.
        var validBefore: Date?
    }

    private let entries: [Entry]
    private let secureStore: SecureStoreAdapter
    private let securityKeyProvider: (any OpenSSHSecurityKeySignProvider)?
    private let cachedPassphrase: @Sendable (String) async -> String?

    init(
        entries: [Entry],
        secureStore: SecureStoreAdapter = .live,
        securityKeyProvider: (any OpenSSHSecurityKeySignProvider)? = nil,
        cachedPassphrase: @escaping @Sendable (String) async -> String? = { id in
            await MainActor.run { KeyUnlockCache.shared.passphrase(for: id) }
        }
    ) {
        self.entries = entries
        self.secureStore = secureStore
        self.securityKeyProvider = securityKeyProvider
        self.cachedPassphrase = cachedPassphrase
    }

    /// Leaves out what `sign` would refuse, so that the server goes on to the next key.
    func listIdentities() async throws -> [AgentIdentity] {
        var identities: [AgentIdentity] = []
        for entry in entries where !Self.isExpired(entry) {
            if entry.passphrase != nil, await currentPassphrase(for: entry) == nil { continue }
            identities.append(AgentIdentity(publicKey: entry.publicKey, comment: entry.comment))
        }
        return identities
    }

    func sign(publicKey: Data, data: Data, flags: UInt32) async throws -> Data {
        guard let entry = entries.first(where: { $0.publicKey == publicKey && !Self.isExpired($0) }) else {
            throw AgentProviderError.keyNotFound
        }
        let keyData: Data
        switch secureStore.lookUp(entry.keychainID) {
        case .found(let data):
            keyData = data
        case .missing:
            throw AgentProviderError.keyNotFound
        case .unavailable(let cause):
            throw AgentProviderError.keyUnavailable(entry.comment, cause)
        }

        let passphrase = await currentPassphrase(for: entry)
        if entry.passphrase != nil, passphrase == nil {
            throw AgentProviderError.keyLocked(entry.comment)
        }
        // The server may have gone while the request waited; opening the key is expensive.
        try Task.checkCancellation()

        if let securityKeySignature = try await signSecurityKey(
            entry: entry,
            keyData: keyData,
            passphrase: passphrase,
            data: data
        ) {
            return securityKeySignature
        }

        let signer = try makeSigner(for: entry, keyData: keyData, passphrase: passphrase)
        let rsaAlgorithm = rsaAlgorithm(for: flags)
        return try signer.sign(data: data, rsaAlgorithm: rsaAlgorithm)
    }

    private static func isExpired(_ entry: Entry) -> Bool {
        entry.validBefore.map { $0 <= Date() } ?? false
    }

    private func currentPassphrase(for entry: Entry) async -> String? {
        switch entry.passphrase {
        case .saved(let passphraseID):
            return loadSecureString(id: passphraseID, secureStore: secureStore)
        case .unlockCache:
            return await cachedPassphrase(entry.keychainID)
        case nil:
            return nil
        }
    }

    private func signSecurityKey(
        entry: Entry,
        keyData: Data,
        passphrase: String?,
        data: Data
    ) async throws -> Data? {
        guard let securityKeyProvider else { return nil }
        let keyInfo =
            (try? OpenSSHPrivateKeyParser.securityKeyInfo(keyData, passphrase: nil))
            ?? (passphrase.flatMap {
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

    private func makeSigner(for entry: Entry, keyData: Data, passphrase: String?) throws -> SSHKeySigner {
        if let signer = try? OpenSSHPrivateKeyParser.parseSigner(keyData, passphrase: nil) {
            return signer
        }
        if let passphrase,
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
    /// The key is still stored, unlike for `keyNotFound`.
    case keyUnavailable(String, SecretUnavailability)

    var errorDescription: String? {
        switch self {
        case .keyNotFound:
            return "Agent key not found."
        case .keyLocked(let displayName):
            return "Agent key \(displayName) is locked."
        case .keyUnavailable(let displayName, let cause):
            return cause.message(for: "Agent key \(displayName)") + "."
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
