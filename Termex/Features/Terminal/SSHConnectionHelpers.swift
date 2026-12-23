import Foundation
import AgentKit
import ConfigKit
import SSHCore
import SwiftData

func buildConnectionReport(
    server: ServerSnapshot,
    config: ResolvedHostConfig?,
    keepAliveInterval: TimeInterval?
) -> ConnectionReport {
    let effectiveHost = "\(config?.user ?? server.username)@\(config?.hostName ?? server.hostname):\(config?.port ?? server.port)"
    let proxySummary = config?.proxyJump.isEmpty == false ? config?.proxyJump.joined(separator: " -> ") ?? "Direct" : "Direct"
    var configSummary = config.map {
        "alias=\($0.hostAlias), identitiesOnly=\($0.identitiesOnly.map { $0 ? "yes" : "no" } ?? "default"), forwardAgent=\($0.forwardAgent.map { $0 ? "yes" : "no" } ?? "default")"
    } ?? "No SSH config override"
    // The parts of the route that the saved server leaves open and the SSH config fills in.
    if let config {
        if config.hostName.caseInsensitiveCompare(server.hostname) != .orderedSame {
            configSummary += "\nHost name from the SSH config: \(server.hostname) stands for \(config.hostName)"
        }
        if let port = config.port, port != server.port {
            configSummary += "\nPort from the SSH config: \(port)"
        }
        if server.jumpHostID == nil, !config.proxyJump.isEmpty {
            configSummary += "\nJump host from the SSH config: \(config.proxyJump.joined(separator: " -> "))"
        }
    }
    let identitySummary = config?.identityFiles.isEmpty == false ? config?.identityFiles.joined(separator: ", ") ?? "No explicit identity files" : "No explicit identity files"
    let keepAliveSummary = keepAliveInterval.map { "Every \(Int($0))s" } ?? "Disabled"

    return ConnectionReport(
        serverName: server.displayName,
        effectiveHost: effectiveHost,
        authSummary: "Resolving",
        proxySummary: proxySummary,
        configSummary: configSummary,
        identitySummary: identitySummary,
        keepAliveSummary: keepAliveSummary,
        lastStatus: "Preparing connection",
        lastError: nil
    )
}

func authSummary(_ auth: SSHAuthentication) -> String {
    switch auth {
    case .none:
        return "None"
    case .password:
        return "Password"
    case .keys(let materials):
        return "Keys (\(materials.count))"
    case .keysThenPassword(let keys, _):
        return "Keys then password (\(keys.count) keys)"
    }
}

/// The keys that a forwarded agent offers, and why it leaves the others out.
struct AgentKeySelection {
    var entries: [TermexAgentProvider.Entry] = []
    var forwarded: [String] = []
    var leftOut: [String] = []

    /// For the connection report: a key that is missing on the next host has its reason here.
    var summary: String {
        let names = forwarded.isEmpty ? "no usable key" : forwarded.joined(separator: ", ")
        return (["Agent forwarding: \(names)"] + leftOut.map { "Not forwarded: \($0)" }).joined(separator: "\n")
    }
}

func selectAgentKeys(
    context: ModelContext,
    passphraseLookup: [String: TermexAgentProvider.PassphraseSource],
    secureStore: SecureStoreAdapter = .live,
    securityKeyProvider: (any OpenSSHSecurityKeySignProvider)? = nil
) -> AgentKeySelection {
    let descriptor = FetchDescriptor<KeyRecord>(sortBy: [SortDescriptor(\.name)])
    let records = (try? context.fetch(descriptor)) ?? []
    let certificates =
        (try? context.fetch(FetchDescriptor<CertificateRecord>(sortBy: [SortDescriptor(\.name)])))
        ?? []
    let certificateLookup = Dictionary(certificates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    return selectAgentKeys(
        records: records,
        certificateLookup: certificateLookup,
        passphraseLookup: passphraseLookup,
        secureStore: secureStore,
        securityKeyProvider: securityKeyProvider
    )
}

func buildAgentEntries(
    records: [KeyRecord],
    certificateLookup: [UUID: CertificateRecord],
    passphraseLookup: [String: TermexAgentProvider.PassphraseSource],
    secureStore: SecureStoreAdapter = .live,
    securityKeyProvider: (any OpenSSHSecurityKeySignProvider)? = nil
) -> [TermexAgentProvider.Entry] {
    selectAgentKeys(
        records: records,
        certificateLookup: certificateLookup,
        passphraseLookup: passphraseLookup,
        secureStore: secureStore,
        securityKeyProvider: securityKeyProvider
    ).entries
}

private func selectAgentKeys(
    records: [KeyRecord],
    certificateLookup: [UUID: CertificateRecord],
    passphraseLookup: [String: TermexAgentProvider.PassphraseSource],
    secureStore: SecureStoreAdapter,
    securityKeyProvider: (any OpenSSHSecurityKeySignProvider)?
) -> AgentKeySelection {
    var selection = AgentKeySelection()
    for record in records {
        let keyData: Data
        switch secureStore.lookUp(record.keychainID) {
        case .found(let data):
            keyData = data
        case .missing:
            selection.leftOut.append("\(record.displayName) (its data is missing on this device)")
            continue
        case .unavailable(let cause):
            selection.leftOut.append("\(record.displayName) (\(cause.message(for: "its data")))")
            continue
        }
        guard !SecureEnclaveKeyStore.isStoredReference(keyData) else {
            selection.leftOut.append("\(record.displayName) (Secure Enclave keys are never forwarded)")
            continue
        }

        let isEncrypted = (try? OpenSSHPrivateKeyParser.isEncrypted(keyData)) ?? false
        let passphrase = isEncrypted ? passphraseLookup[record.keychainID] : nil
        let publicKey: Data
        if let signer = try? OpenSSHPrivateKeyParser.parseSigner(keyData, passphrase: nil),
           let publicKeyBlob = try? signer.publicKeyBlob() {
            publicKey = publicKeyBlob
        } else if let publicInfo = try? OpenSSHPrivateKeyParser.publicKeyInfo(keyData) {
            // The public half of an encrypted key is readable, so no passphrase is needed yet.
            // Deriving a key from one is slow and would hold up the interface here.
            if case .supported = SecurityKeySSHSupport.detectKeyType(publicInfo.type) {
                guard securityKeyProvider != nil else {
                    selection.leftOut.append("\(record.displayName) (security keys are not supported)")
                    continue
                }
            } else if !isEncrypted || !agentKeyTypes.contains(publicInfo.type) {
                selection.leftOut.append("\(record.displayName) (its key type is not supported)")
                continue
            }
            publicKey = publicInfo.data
        } else {
            selection.leftOut.append("\(record.displayName) (it could not be read)")
            continue
        }
        guard !isEncrypted || passphrase != nil else {
            selection.leftOut.append("\(record.displayName) (locked: its passphrase is neither saved nor in the passphrase cache)")
            continue
        }

        // Synced stores can hold several records for one key.
        guard !selection.entries.contains(where: { $0.publicKey == publicKey }) else { continue }
        selection.entries.append(
            TermexAgentProvider.Entry(
                publicKey: publicKey,
                keychainID: record.keychainID,
                comment: record.displayName,
                passphrase: passphrase
            ))
        selection.forwarded.append(
            passphrase == .unlockCache
                ? "\(record.displayName) (until its passphrase leaves the passphrase cache)"
                : record.displayName
        )

        let certificates = offeredCertificates(
            from: record.certificateIDs.compactMap { certificateLookup[$0] },
            preferredCertificateIDs: []
        )
        for certificate in certificates {
            selection.entries.append(
                TermexAgentProvider.Entry(
                    publicKey: certificate.publicKeyData,
                    keychainID: record.keychainID,
                    comment: certificate.displayName,
                    passphrase: passphrase,
                    // Already past only when none is valid, which can mean a wrong device clock.
                    validBefore: certificate.validBefore.flatMap { $0 > Date() ? $0 : nil }
                ))
        }
    }
    return selection
}

/// The key types that `SSHKeySigner` can sign with.
private let agentKeyTypes: Set<String> = [
    "ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521", "ssh-rsa",
]
