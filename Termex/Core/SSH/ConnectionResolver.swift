import AgentKit
import ConfigKit
import Foundation
import SSHCore

struct ConnectionPlan {
    var config: ResolvedHostConfig?
    var host: SSHHost
    var auth: SSHAuthentication
    var proxyHops: [SSHProxyHop]
    var forwardAgent: Bool
    var agentProvider: AgentIdentityProvider?
    var keepAliveInterval: TimeInterval?
    var report: ConnectionReport
    var unlockFailures: [KeyUnlockFailure]
    /// Keys that were left out while another login method remained.
    var readFailures: [KeyReadFailure] = []
}

enum ConnectionResolver {
    /// `passwordOverride` is for the destination and `jumpHostPasswords` for the jump hosts: what the
    /// user typed after exactly that login was refused.
    static func resolve(
        snapshot: ServerSnapshot,
        context: any ConnectionRecordSource,
        keyResolver: KeyMaterialResolver,
        secureStore: SecureStoreAdapter = .live,
        passwordOverride: String? = nil,
        jumpHostPasswords: [JumpHostLogin: String] = [:],
        keepAliveInterval: TimeInterval? = nil,
        agentForwardingDefault: Bool = false,
        configStorage: ConfigStorage = .standard
    ) async throws -> ConnectionPlan {
        let securityKeyProvider = SecurityKeySignProviderFactory.makeProvider()
        let resolver = keyResolver
            .usingSecureStore(secureStore)
            .usingSecurityKeyProvider(securityKeyProvider)
        let config = try resolveConfig(for: snapshot, configStorage: configStorage)
        // The server's own value first, then ServerAliveInterval of the SSH config, then the app setting.
        let effectiveKeepAlive: TimeInterval? = snapshot.keepAliveIntervalOverride.map(ServerKeepAliveInput.interval)
            ?? config?.serverAliveInterval.map(ServerKeepAliveInput.interval)
            ?? keepAliveInterval
        let authOutcome = try await resolveLogin(
            server: snapshot,
            config: config,
            context: context,
            keyResolver: resolver,
            typedPassword: passwordOverride,
            secureStore: secureStore
        )
        let proxyOutcome = try await resolveProxyHops(
            from: config,
            server: snapshot,
            context: context,
            keyResolver: resolver,
            secureStore: secureStore,
            typedPasswords: jumpHostPasswords,
            configStorage: configStorage
        )
        let forwardAgent = snapshot.agentForwardingOverride ?? config?.forwardAgent ?? agentForwardingDefault
        var agentProvider: AgentIdentityProvider?
        var agentSummary: String?
        if forwardAgent {
            let cachedIDs = await MainActor.run { Array(KeyUnlockCache.shared.allPassphrases().keys) }
            var passphraseLookup: [String: TermexAgentProvider.PassphraseSource] = [:]
            for id in cachedIDs {
                passphraseLookup[id] = .unlockCache
            }
            do {
                let (keys, certificateLookup) = try context.savedCredentials()
                // A saved passphrase has no time limit, and a password login puts none in the cache. One
                // that cannot be read now may be readable when the agent has to sign.
                for record in keys {
                    guard let id = record.passphraseKeychainID else { continue }
                    switch secureStore.lookUpText(id) {
                    case .found, .unavailable:
                        passphraseLookup[record.keychainID] = .saved(id)
                    case .missing:
                        break
                    }
                }
                let selection = selectAgentKeys(
                    records: keys,
                    certificateLookup: certificateLookup,
                    passphraseLookup: passphraseLookup,
                    secureStore: secureStore,
                    securityKeyProvider: securityKeyProvider
                )
                agentSummary = selection.summary
                if !selection.entries.isEmpty {
                    agentProvider = TermexAgentProvider(
                        entries: selection.entries,
                        secureStore: secureStore,
                        securityKeyProvider: securityKeyProvider
                    )
                }
            } catch {
                // The login itself needs no agent, so it goes on and the report says why none is there.
                agentSummary = "Agent forwarding: no key. \(error.localizedDescription)"
            }
        }
        let sshfpCheckDefault = await MainActor.run { AppSettings.shared.defaultSSHFPCheck }
        let host = resolvedEndpoint(of: snapshot, config: config, sshfpCheckDefault: sshfpCheckDefault)
        var report = buildConnectionReport(
            server: snapshot,
            config: config,
            keepAliveInterval: effectiveKeepAlive
        )
        report.effectiveHost = "\(host.username)@\(host.hostname):\(host.port)"
        let readFailures = authOutcome.readFailures + proxyOutcome.readFailures
        var authLines = [authSummary(authOutcome.auth)]
        authLines.append(contentsOf: readFailures.map(\.message))
        authLines.append(contentsOf: authOutcome.notes)
        authLines.append(contentsOf: proxyOutcome.notes)
        if let agentSummary {
            authLines.append(agentSummary)
        }
        report.authSummary = authLines.joined(separator: "\n")
        report.proxySummary = proxyOutcome.hops.isEmpty
            ? "Direct"
            : proxyOutcome.hops
                .map { "\($0.host.username)@\($0.host.hostname):\($0.host.port)" }
                .joined(separator: " -> ")

        return ConnectionPlan(
            config: config,
            host: host,
            auth: authOutcome.auth,
            proxyHops: proxyOutcome.hops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            keepAliveInterval: effectiveKeepAlive,
            report: report,
            unlockFailures: authOutcome.unlockFailures + proxyOutcome.unlockFailures,
            readFailures: readFailures
        )
    }
}
