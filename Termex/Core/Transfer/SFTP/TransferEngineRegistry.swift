import Foundation
import AgentKit
import SSHCore
import SwiftData
import SwiftUI

@MainActor
struct OverwritePrompt: Identifiable {
    let id: UUID
    let path: String
    let batchSize: Int
    fileprivate let resume: (OverwritePolicy.UIDecision) -> Void
}

@MainActor
@Observable
final class TransferEngineRegistry {
    static let shared = TransferEngineRegistry()

    @ObservationIgnored let livenessGuard = LivenessGuard()
    /// The conflict on screen. `OverwritePromptPresenter` shows it over
    /// whatever is presented; resolve it with `resolveOverwritePrompt`.
    private(set) var overwritePrompt: OverwritePrompt?
    @ObservationIgnored private var queuedOverwritePrompts: [OverwritePrompt] = []
    private var engines: [String: TransferEngine] = [:]
    /// Where new engines allow downloads to land; tests point it at a scratch folder.
    @ObservationIgnored var downloadRoots: [URL] = TransferEngine.defaultDownloadRoots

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
            livenessGuard: livenessGuard,
            isNetworkAvailable: { NetworkMonitor.shared.isConnected },
            notificationsEnabled: { true },
            notifyBackgroundRetry: { TransferNotifier.notifyBackgroundRetry(count: $0) },
            downloadRoots: downloadRoots
        )
        engines[id] = engine
        configureLivenessCallbacks()
        return engine
    }

    var engineList: [TransferEngine] {
        Array(engines.values)
    }

    var protectedUploadPaths: [String] {
        engines.values.flatMap(\.protectedUploadPaths)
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

    /// Waits for the user to resolve an overwrite conflict. Engines for
    /// different servers can conflict at once, so prompts queue; a cancelled
    /// transfer task resolves its prompt as `.cancel`.
    func presentOverwritePrompt(path: String, batchSize: Int) async -> OverwritePolicy.UIDecision {
        let promptID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let prompt = OverwritePrompt(id: promptID, path: path, batchSize: batchSize) { decision in
                    continuation.resume(returning: decision)
                }
                guard !Task.isCancelled else {
                    prompt.resume(.cancel)
                    return
                }
                queuedOverwritePrompts.append(prompt)
                showNextOverwritePromptIfNeeded()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resolveOverwritePrompt(id: promptID, with: .cancel)
            }
        }
    }

    /// Resumes the waiting transfer once; later calls for the same prompt are ignored.
    func resolveOverwritePrompt(id: UUID, with decision: OverwritePolicy.UIDecision) {
        let prompt: OverwritePrompt
        if overwritePrompt?.id == id, let current = overwritePrompt {
            prompt = current
            overwritePrompt = nil
        } else if let index = queuedOverwritePrompts.firstIndex(where: { $0.id == id }) {
            prompt = queuedOverwritePrompts.remove(at: index)
        } else {
            return
        }
        prompt.resume(decision)
        showNextOverwritePromptIfNeeded()
    }

    private func showNextOverwritePromptIfNeeded() {
        guard overwritePrompt == nil, !queuedOverwritePrompts.isEmpty else { return }
        overwritePrompt = queuedOverwritePrompts.removeFirst()
    }
}
