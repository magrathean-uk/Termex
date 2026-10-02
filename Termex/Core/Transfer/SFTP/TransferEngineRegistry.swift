import Foundation
import AgentKit
import SSHCore
import SwiftData
import SwiftUI

@MainActor
struct OverwritePrompt: Identifiable {
    let id = UUID()
    let path: String
    let batchSize: Int
    let resolve: (OverwritePolicy.UIDecision) -> Void
}

@MainActor
@Observable
final class TransferEngineRegistry {
    static let shared = TransferEngineRegistry()

    @ObservationIgnored let livenessGuard = LivenessGuard()
    var overwritePrompt: OverwritePrompt?
    private var engines: [String: TransferEngine] = [:]

    init() {
        configureLivenessCallbacks()
    }

    func engine(
        forServerID id: String,
        host: SSHHost,
        auth: SSHAuthentication,
        proxyHops: [SSHProxyHop] = [],
        forwardAgent: Bool = false,
        agentProvider: AgentIdentityProvider? = nil,
        keepAliveInterval: TimeInterval? = nil,
        modelContext: ModelContext
    ) -> TransferEngine {
        if let engine = engines[id] {
            engine.updateConnection(
                host: host,
                auth: auth,
                proxyHops: proxyHops,
                forwardAgent: forwardAgent,
                agentProvider: agentProvider,
                keepAliveInterval: keepAliveInterval
            )
            return engine
        }
        let overwritePolicy = OverwritePolicy()
        // No view presents `overwritePrompt` yet, so waiting on it stalled the
        // queue for good. Keep both files (numbered copy) until the sheet is wired.
        overwritePolicy.uiPresenter = { _, _ in .rename(applyToAll: true) }
        let engine = TransferEngine(
            serverID: id,
            host: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            keepAliveInterval: keepAliveInterval,
            modelContext: modelContext,
            overwritePolicy: overwritePolicy,
            livenessGuard: livenessGuard,
            isNetworkAvailable: { NetworkMonitor.shared.isConnected },
            notificationsEnabled: { true },
            notifyBackgroundRetry: { TransferNotifier.notifyBackgroundRetry(count: $0) }
        )
        engines[id] = engine
        configureLivenessCallbacks()
        return engine
    }

    var engineList: [TransferEngine] {
        Array(engines.values)
    }

    var activeAcrossAllServers: [TransferRecord] {
        // Dictionary iteration order shuffles between renders; sort so the
        // transfers sheet doesn't reorder rows mid-transfer.
        engines.values.flatMap(\.active).sorted { $0.createdAt < $1.createdAt }
    }

    var recentAcrossAllServers: [TransferRecord] {
        engines.values.flatMap(\.recent)
            .sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
    }

    func cancelAllActive() {
        engines.values.forEach { $0.cancelAll() }
    }

    func pauseAllActiveForBackgroundExpiration() {
        engines.values.forEach { $0.pauseForBackgroundExpiration() }
    }

    func retryAllResumableIfNetworkAvailable() {
        engines.values.forEach { $0.retryResumableTransfersIfNetworkAvailable() }
    }

    private func configureLivenessCallbacks() {
        livenessGuard.cancelAllActive = { [weak self] in
            self?.cancelAllActive()
        }
        livenessGuard.pauseAllActive = { [weak self] in
            self?.pauseAllActiveForBackgroundExpiration()
        }
        livenessGuard.hasActiveTransfers = { [weak self] in
            self?.activeAcrossAllServers.contains { $0.state == .queued || $0.state == .running || $0.state == .retrying } ?? false
        }
    }

    private func presentOverwritePrompt(path: String, batchSize: Int) async -> OverwritePolicy.UIDecision {
        await withCheckedContinuation { continuation in
            overwritePrompt = OverwritePrompt(path: path, batchSize: batchSize) { [weak self] decision in
                continuation.resume(returning: decision)
                self?.overwritePrompt = nil
            }
        }
    }
}
