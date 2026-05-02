import Foundation
import AgentKit
import Combine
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
final class TransferEngineRegistry: ObservableObject {
    static let shared = TransferEngineRegistry()

    let livenessGuard = LivenessGuard()
    @Published var overwritePrompt: OverwritePrompt?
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
        overwritePolicy.uiPresenter = { [weak self] path, batchSize in
            guard let self else { return .cancel }
            return await self.presentOverwritePrompt(path: path, batchSize: batchSize)
        }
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
            livenessGuard: livenessGuard
        )
        engines[id] = engine
        configureLivenessCallbacks()
        return engine
    }

    var engineList: [TransferEngine] {
        Array(engines.values)
    }

    var activeAcrossAllServers: [TransferRecord] {
        engines.values.flatMap(\.active)
    }

    var recentAcrossAllServers: [TransferRecord] {
        engines.values.flatMap(\.recent)
    }

    func cancelAllActive() {
        engines.values.forEach { $0.cancelAll() }
    }

    func pauseAllActiveForBackgroundExpiration() {
        engines.values.forEach { $0.pauseForBackgroundExpiration() }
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
