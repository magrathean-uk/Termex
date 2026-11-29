import AgentKit
import ConfigKit
import Foundation
import SSHCore
import SwiftData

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
}

enum ConnectionResolver {
    static func resolve(
        snapshot: ServerSnapshot,
        context: ModelContext,
        keyResolver: KeyMaterialResolver,
        secureStore: SecureStoreAdapter = .live,
        passwordOverride: String? = nil,
        keepAliveInterval: TimeInterval? = nil,
        agentForwardingDefault: Bool = false
    ) async throws -> ConnectionPlan {
        let securityKeyProvider = SecurityKeySignProviderFactory.makeProvider()
        let resolver = keyResolver
            .usingSecureStore(secureStore)
            .usingSecurityKeyProvider(securityKeyProvider)
        let config = try resolveConfig(for: snapshot)
        let authOutcome = try await resolveAuthentication(
            server: snapshot,
            config: config,
            context: context,
            keyResolver: resolver,
            passwordOverride: passwordOverride,
            secureStore: secureStore
        )
        let proxyOutcome = try await resolveProxyHops(
            from: config,
            server: snapshot,
            context: context,
            keyResolver: resolver,
            secureStore: secureStore
        )
        let forwardAgent = snapshot.agentForwardingOverride ?? config?.forwardAgent ?? agentForwardingDefault
        let agentProvider: AgentIdentityProvider?
        if forwardAgent {
            let passphraseLookup = await MainActor.run { KeyUnlockCache.shared.allPassphrases() }
            agentProvider = makeAgentProvider(
                forwardAgent: forwardAgent,
                context: context,
                passphraseLookup: passphraseLookup,
                secureStore: secureStore,
                securityKeyProvider: securityKeyProvider
            )
        } else {
            agentProvider = nil
        }
        let host = SSHHost(
            hostname: config?.hostName ?? snapshot.hostname,
            port: config?.port ?? snapshot.port,
            username: config?.user ?? snapshot.username
        )
        var report = buildConnectionReport(
            server: snapshot,
            config: config,
            keepAliveInterval: snapshot.keepAliveIntervalOverride.map(TimeInterval.init) ?? keepAliveInterval
        )
        report.effectiveHost = "\(host.username)@\(host.hostname):\(host.port)"
        report.authSummary = authSummary(authOutcome.auth)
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
            keepAliveInterval: snapshot.keepAliveIntervalOverride.map(TimeInterval.init) ?? keepAliveInterval,
            report: report,
            unlockFailures: authOutcome.unlockFailures + proxyOutcome.unlockFailures
        )
    }
}
