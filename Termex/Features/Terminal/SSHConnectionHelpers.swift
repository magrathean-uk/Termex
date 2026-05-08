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
    let configSummary = config.map {
        "alias=\($0.hostAlias), identitiesOnly=\($0.identitiesOnly.map { $0 ? "yes" : "no" } ?? "default"), forwardAgent=\($0.forwardAgent.map { $0 ? "yes" : "no" } ?? "default")"
    } ?? "No SSH config override"
    let identitySummary = config?.identityFiles.isEmpty == false ? config?.identityFiles.joined(separator: ", ") ?? "No explicit identity files" : "No explicit identity files"
    let keepAliveSummary = keepAliveInterval.map { "Every \(Int($0))s" } ?? "Disabled"

    return ConnectionReport(
        serverName: server.displayName,
        effectiveHost: effectiveHost,
        authSummary: "Resolving…",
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

func makeAgentProvider(
    config: ResolvedHostConfig?,
    context: ModelContext,
    passphraseLookup: [String: String],
    secureStore: SecureStoreAdapter = .live,
    securityKeyProvider: (any OpenSSHSecurityKeySignProvider)? = nil
) -> AgentIdentityProvider? {
    guard config?.forwardAgent ?? false else { return nil }
    let descriptor = FetchDescriptor<KeyRecord>(sortBy: [SortDescriptor(\.name)])
    let records = (try? context.fetch(descriptor)) ?? []
    let certificates =
        (try? context.fetch(FetchDescriptor<CertificateRecord>(sortBy: [SortDescriptor(\.name)])))
        ?? []
    let certificateLookup = Dictionary(uniqueKeysWithValues: certificates.map { ($0.id, $0) })

    let entries = buildAgentEntries(
        records: records,
        certificateLookup: certificateLookup,
        passphraseLookup: passphraseLookup,
        secureStore: secureStore,
        securityKeyProvider: securityKeyProvider
    )

    if entries.isEmpty { return nil }
    return TermexAgentProvider(
        entries: entries,
        secureStore: secureStore,
        securityKeyProvider: securityKeyProvider
    )
}

func buildAgentEntries(
    records: [KeyRecord],
    certificateLookup: [UUID: CertificateRecord],
    passphraseLookup: [String: String],
    secureStore: SecureStoreAdapter = .live,
    securityKeyProvider: (any OpenSSHSecurityKeySignProvider)? = nil
) -> [TermexAgentProvider.Entry] {
    var entries: [TermexAgentProvider.Entry] = []
    for record in records {
        guard let keyData = secureStore.read(record.keychainID) else { continue }
        let passphrase = passphraseLookup[record.keychainID]
        let signer =
            (try? OpenSSHPrivateKeyParser.parseSigner(keyData, passphrase: nil))
            ?? (passphrase.flatMap {
                try? OpenSSHPrivateKeyParser.parseSigner(keyData, passphrase: $0)
            })
        if signer == nil,
           securityKeyProvider != nil,
           let publicInfo = try? OpenSSHPrivateKeyParser.publicKeyInfo(keyData),
           case .supported = SecurityKeySSHSupport.detectKeyType(publicInfo.type)
        {
            entries.append(
                TermexAgentProvider.Entry(
                    publicKey: publicInfo.data,
                    keychainID: record.keychainID,
                    comment: record.displayName,
                    passphrase: passphrase
                )
            )
            continue
        }

        guard let signer, let publicKey = try? signer.publicKeyBlob() else {
            continue
        }

        entries.append(
            TermexAgentProvider.Entry(
                publicKey: publicKey,
                keychainID: record.keychainID,
                comment: record.displayName,
                passphrase: passphrase
            ))

        let certs = record.certificateIDs.compactMap { certificateLookup[$0] }
        for cert in certs {
            entries.append(
                TermexAgentProvider.Entry(
                    publicKey: cert.publicKeyData,
                    keychainID: record.keychainID,
                    comment: cert.displayName,
                    passphrase: passphrase
                ))
        }
    }
    return entries
}
