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
    /// False when the server cannot check the download: Overwrite then keeps
    /// the existing file and saves the new one beside it.
    let canReplace: Bool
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
    private(set) var detachedRemovalRevision = 0
    private var engines: [String: TransferEngine] = [:]
    /// Where new engines allow downloads to land; tests point it at a scratch folder.
    @ObservationIgnored var downloadRoots: [URL] = TransferEngine.defaultDownloadRoots
    /// Where new engines keep unfinished downloads and delete abandoned ones; tests replace it too.
    @ObservationIgnored var downloadStagingRoot: URL = TransferEngine.defaultDownloadStagingRoot
    /// What new engines use in demo mode; tests give it their own sandbox.
    @ObservationIgnored var demoBackend: TransferBackendFactory = TransferEngine.demoBackend
    /// Where new engines copy chosen files and keep their transfer notes; tests replace both.
    @ObservationIgnored var uploadStagingRoot: URL = TransferEngine.defaultUploadStagingRoot
    @ObservationIgnored var defaults: UserDefaults = .standard
    @ObservationIgnored private var followsAppMode = false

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
        if !followsAppMode {
            followsAppMode = true
            followAppMode()
        }
        dropEnginesOfOtherMode()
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
        overwritePolicy.uiPresenter = { [weak self] path, batchSize, canReplace in
            guard let self else { return .cancel }
            return await self.presentOverwritePrompt(path: path, batchSize: batchSize, canReplace: canReplace)
        }
        let isDemo = AppModeManager.isDemoModeEnabled()
        let engine = TransferEngine(
            serverID: id,
            host: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            keepAliveInterval: keepAliveInterval,
            modelContext: modelContext,
            backendFactory: isDemo ? demoBackend : TransferEngine.liveBackend,
            overwritePolicy: overwritePolicy,
            livenessGuard: livenessGuard,
            isNetworkAvailable: { NetworkMonitor.shared.isConnected },
            notificationsEnabled: { true },
            notifyBackgroundRetry: { TransferNotifier.notifyBackgroundRetry(count: $0) },
            downloadRoots: downloadRoots,
            downloadStagingRoot: downloadStagingRoot,
            uploadStagingRoot: uploadStagingRoot,
            isDemo: isDemo,
            defaults: defaults
        )
        // Nothing else transfers yet, so no partial file can be in use.
        if engines.isEmpty {
            engine.removeAbandonedPartialDownloads()
        }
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

    /// Running transfers, unsorted. Cheap: no merge and no sort, for counts and
    /// progress totals that don't care about order.
    var runningTransfers: [TransferRecord] {
        engines.values.flatMap { $0.active.filter { $0.state == .running } }
    }

    /// Queued, running and retrying transfers across engines, unsorted (shared
    /// classification from TransferClassification). For counts and badges.
    var inProgressTransfers: [TransferRecord] {
        TransferClassification.inProgress(engines.values.flatMap { $0.active + $0.recent })
    }

    /// Failed, paused or otherwise stalled transfers (shared classification), for the dashboard summary.
    var needsAttentionTransfers: [TransferRecord] {
        TransferClassification.needsAttention(engines.values.flatMap { $0.active + $0.recent })
    }

    var hasUnfinishedTransfers: Bool {
        engines.values.contains { engine in
            engine.active.contains(where: \.state.isInProgress)
        }
    }

    var recentAcrossAllServers: [TransferRecord] {
        engines.values.flatMap(\.recent)
            .sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
    }

    func cancelAllActive() {
        engines.values.forEach { $0.cancelAll() }
    }

    /// Cancels every transfer and forgets every engine together with its login.
    /// When it returns, no engine touches its records any more, so they can be
    /// deleted.
    func stopAndRemoveAllEngines() async {
        let stopping = engineList
        engines = [:]
        for engine in stopping {
            engine.shutDown()
        }
        for engine in stopping {
            await engine.waitUntilStopped()
        }
    }

    /// Forgets one engine whose transfers have already stopped, for example
    /// after its server and its records were deleted.
    func removeStoppedEngine(_ engine: TransferEngine) {
        engines = engines.filter { $0.value !== engine }
        engine.releaseAfterStop()
    }

    /// Demo mode was switched on or off since the last call. Its transfers must
    /// not reach a real server, and real ones must not run against the demo.
    private func dropEnginesOfOtherMode() {
        let isDemo = AppModeManager.isDemoModeEnabled()
        for (id, engine) in engines where engine.isDemo != isDemo {
            engines[id] = nil
            Task {
                if engine.isDemo {
                    await engine.endDemo()
                } else {
                    await engine.standDown()
                }
            }
        }
    }

    private func followAppMode() {
        withObservationTracking {
            _ = AppModeManager.shared.isDemoMode
        } onChange: { [weak self] in
            guard let self else { return }
            // This comes before the change, the task after it.
            Task { @MainActor in
                self.dropEnginesOfOtherMode()
                self.followAppMode()
            }
        }
    }

    /// The unfinished and failed transfers of servers that were not opened since
    /// the launch. An engine starts what it loads, so only an open connection
    /// makes one, and `saved` has to come from the store.
    func transfersWithoutEngine(in saved: [TransferRecord], defaults: UserDefaults = .standard) -> [TransferRecord] {
        let demoTransfers = TransferMemos(defaults: defaults).demoTransfers
        let isDemo = AppModeManager.isDemoModeEnabled(in: defaults)
        return saved.filter { record in
            (record.state.isUnfinished || record.state == .failed)
                && engines[record.serverID] == nil
                && demoTransfers.contains(record.id) == isDemo
        }
    }

    /// Discard a detached row without leaving changes behind in the context used by the window.
    @discardableResult
    func removeDetachedTransfer(
        id: UUID,
        in container: ModelContainer,
        defaults: UserDefaults = .standard,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws -> Bool {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let descriptor = FetchDescriptor<TransferRecord>(predicate: #Predicate { $0.id == id })
        guard let record = transfersWithoutEngine(in: try context.fetch(descriptor), defaults: defaults).first else {
            return false
        }
        context.delete(record)
        try save(context)
        detachedRemovalRevision += 1
        return true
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
            self?.hasUnfinishedTransfers ?? false
        }
    }

    /// Waits for the user to resolve an overwrite conflict. Engines for
    /// different servers can conflict at once, so prompts queue; a cancelled
    /// transfer task resolves its prompt as `.cancel`.
    func presentOverwritePrompt(
        path: String,
        batchSize: Int,
        canReplace: Bool = true
    ) async -> OverwritePolicy.UIDecision {
        let promptID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let prompt = OverwritePrompt(
                    id: promptID, path: path, batchSize: batchSize, canReplace: canReplace
                ) { decision in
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
