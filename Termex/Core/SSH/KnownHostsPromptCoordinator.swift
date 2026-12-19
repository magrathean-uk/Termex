import Foundation
import os
import Observation
import SwiftUI
import UIKit

struct KnownHostTrustRequest: Equatable, Hashable, Sendable {
    let hostname: String
    let port: Int
    let fingerprint: String
    let keyType: String
    let publicKeyLine: String?

    init(
        hostname: String,
        port: Int,
        fingerprint: String,
        keyType: String,
        publicKeyLine: String? = nil
    ) {
        self.hostname = hostname
        self.port = port
        self.fingerprint = fingerprint
        self.keyType = keyType
        self.publicKeyLine = publicKeyLine
    }
}

enum KnownHostTrustEvent: Equatable, Sendable {
    case queued(KnownHostTrustRequest, queuedCount: Int)
    case presented(KnownHostTrustRequest, queuedCount: Int)
    case resolved(KnownHostTrustRequest, approved: Bool, queuedCount: Int)
    case cancelled(KnownHostTrustRequest, queuedCount: Int)
}

struct KnownHostTrustSnapshot: Equatable, Sendable {
    let activePrompt: KnownHostTrustRequest?
    let queuedRequestCount: Int
    let latestEvent: KnownHostTrustEvent?

    var isPresentingPrompt: Bool {
        activePrompt != nil
    }
}

struct KnownHostsTrustProgressAdapter: Sendable {
    private let snapshotsProvider: @MainActor @Sendable () -> AsyncStream<KnownHostTrustSnapshot>
    private let currentSnapshotProvider: @MainActor @Sendable () -> KnownHostTrustSnapshot

    init(
        snapshots: @escaping @MainActor @Sendable () -> AsyncStream<KnownHostTrustSnapshot>,
        currentSnapshot: @escaping @MainActor @Sendable () -> KnownHostTrustSnapshot
    ) {
        self.snapshotsProvider = snapshots
        self.currentSnapshotProvider = currentSnapshot
    }

    @MainActor
    func snapshots() -> AsyncStream<KnownHostTrustSnapshot> {
        snapshotsProvider()
    }

    @MainActor
    func currentSnapshot() -> KnownHostTrustSnapshot {
        currentSnapshotProvider()
    }

    static let live = KnownHostsTrustProgressAdapter(
        snapshots: {
            KnownHostsPromptCoordinator.shared.observeTrustSnapshots()
        },
        currentSnapshot: {
            KnownHostsPromptCoordinator.shared.trustSnapshot
        }
    )
}

@MainActor @Observable
final class KnownHostsPromptCoordinator {
    static let shared = KnownHostsPromptCoordinator()

    var pendingRequest: KnownHostPromptRequest?
    /// Scenes that currently host a prompt presenter (session persistent ids).
    private(set) var registeredSceneIDs: Set<String> = []
    private var queue: [KnownHostPromptRequest] = []
    private var observers: [UUID: AsyncStream<KnownHostTrustSnapshot>.Continuation] = [:]
    private(set) var latestEvent: KnownHostTrustEvent?

    var trustSnapshot: KnownHostTrustSnapshot {
        KnownHostTrustSnapshot(
            activePrompt: pendingRequest?.trustRequest,
            queuedRequestCount: queue.count,
            latestEvent: latestEvent
        )
    }

    var isPresentingPrompt: Bool { trustSnapshot.isPresentingPrompt }
    var queuedRequestCount: Int { trustSnapshot.queuedRequestCount }

    private init() {}

    func observeTrustSnapshots() -> AsyncStream<KnownHostTrustSnapshot> {
        let observerID = UUID()
        return AsyncStream { continuation in
            observers[observerID] = continuation
            continuation.yield(trustSnapshot)
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in
                    self?.observers[observerID] = nil
                }
            }
        }
    }

    func requestDecision(
        hostname: String,
        port: Int,
        fingerprint: String,
        keyType: String
    ) async -> Bool {
        await requestDecision(
            for: KnownHostTrustRequest(
                hostname: hostname,
                port: port,
                fingerprint: fingerprint,
                keyType: keyType
            )
        )
    }

    /// Scene that owns a prompt: the requesting scene while it still exists,
    /// else the foreground scene, else any remaining scene (stable order).
    nonisolated static func owningScene(
        requested: String?,
        foreground: String?,
        registered: Set<String>
    ) -> String? {
        if let requested, registered.contains(requested) { return requested }
        if let foreground, registered.contains(foreground) { return foreground }
        return registered.sorted().first
    }

    func registerScene(_ id: String) {
        registeredSceneIDs.insert(id)
    }

    func unregisterScene(_ id: String) {
        registeredSceneIDs.remove(id)
    }

    static func foregroundSceneID() -> String? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .session.persistentIdentifier
    }

    /// `sceneID` is the scene that raised the request; when omitted the
    /// foreground scene at request time is taken as the requester.
    func requestDecision(for trustRequest: KnownHostTrustRequest, sceneID: String? = nil) async -> Bool {
        let requestingScene = sceneID ?? Self.foregroundSceneID()
        Log.sshDebug("requestDecision called for \(trustRequest.hostname):\(trustRequest.port)")
        let continuationID = UUID()
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                Log.sshDebug("requestDecision setting up continuation")
                if Task.isCancelled {
                    Log.sshDebug("requestDecision task was cancelled")
                    continuation.resume(returning: false)
                    return
                }

                if let existing = self.matchingRequest(
                    trustRequest: trustRequest
                ) {
                    Log.sshDebug("requestDecision joined duplicate request \(existing.id)")
                    existing.addContinuation(id: continuationID, continuation)
                    return
                }

                let request = KnownHostPromptRequest(trustRequest: trustRequest, sceneID: requestingScene)
                request.addContinuation(id: continuationID, continuation)
                self.queue.append(request)
                self.publish(.queued(trustRequest, queuedCount: self.queue.count))
                Log.sshDebug("requestDecision added to queue size=\(self.queue.count)")
                self.showNextIfNeeded()
            }
        }, onCancel: {
            Log.sshDebug("requestDecision onCancel for \(continuationID)")
            Task { @MainActor in
                KnownHostsPromptCoordinator.shared.cancel(continuationID: continuationID)
            }
        })
    }

    func respond(to request: KnownHostPromptRequest, approved: Bool) {
        Log.sshDebug("respond called approved=\(approved) request=\(request.id)")
        if pendingRequest?.id == request.id {
            pendingRequest = nil
        }
        publish(.resolved(request.trustRequest, approved: approved, queuedCount: queue.count))
        // Use the captured request directly - SwiftUI may have already cleared pendingRequest
        Log.sshDebug("respond resuming continuation approved=\(approved)")
        request.resumeAll(returning: approved)
        showNextIfNeeded()
    }

    // MARK: - Private Helpers

    private func showNextIfNeeded() {
        Log.sshDebug("showNextIfNeeded pendingRequest=\(self.pendingRequest != nil ? "set" : "nil") queue=\(self.queue.count)")
        guard pendingRequest == nil, !queue.isEmpty else {
            Log.sshDebug("showNextIfNeeded nothing to do")
            return
        }
        pendingRequest = queue.removeFirst()
        publish(.presented(pendingRequest!.trustRequest, queuedCount: queue.count))
        Log.sshDebug("showNextIfNeeded set pendingRequest=\(self.pendingRequest?.id.uuidString ?? "nil")")
    }

    private func matchingRequest(trustRequest: KnownHostTrustRequest) -> KnownHostPromptRequest? {
        if let pendingRequest,
           pendingRequest.matches(trustRequest) {
            return pendingRequest
        }
        return queue.first {
            $0.matches(trustRequest)
        }
    }

    private func cancel(continuationID: UUID) {
        if let pending = pendingRequest,
           pending.cancelContinuation(id: continuationID) {
            publish(.cancelled(pending.trustRequest, queuedCount: queue.count))
            pendingRequest = nil
            showNextIfNeeded()
            return
        }

        if let index = queue.firstIndex(where: { $0.containsContinuation(id: continuationID) }) {
            let removed = queue[index]
            if removed.cancelContinuation(id: continuationID) {
                queue.remove(at: index)
                publish(.cancelled(removed.trustRequest, queuedCount: queue.count))
            }
        }
    }

    func resetForTesting() {
        if let pendingRequest {
            pendingRequest.resumeAll(returning: false)
            self.pendingRequest = nil
        }
        for request in queue {
            request.resumeAll(returning: false)
        }
        queue.removeAll()
        latestEvent = nil
        publishSnapshot()
    }

    private func publish(_ event: KnownHostTrustEvent) {
        latestEvent = event
        publishSnapshot()
    }

    private func publishSnapshot() {
        let snapshot = trustSnapshot
        for continuation in observers.values {
            continuation.yield(snapshot)
        }
    }
}

@MainActor
final class KnownHostPromptRequest: Identifiable {
    let id = UUID()
    let trustRequest: KnownHostTrustRequest
    let sceneID: String?
    private var continuations: [UUID: CheckedContinuation<Bool, Never>] = [:]

    init(
        hostname: String,
        port: Int,
        fingerprint: String,
        keyType: String
    ) {
        self.trustRequest = KnownHostTrustRequest(
            hostname: hostname,
            port: port,
            fingerprint: fingerprint,
            keyType: keyType
        )
        self.sceneID = nil
    }

    init(trustRequest: KnownHostTrustRequest, sceneID: String? = nil) {
        self.trustRequest = trustRequest
        self.sceneID = sceneID
    }

    var hostname: String {
        trustRequest.hostname
    }

    var port: Int {
        trustRequest.port
    }

    var fingerprint: String {
        trustRequest.fingerprint
    }

    var keyType: String {
        trustRequest.keyType
    }

    func matches(hostname: String, port: Int, fingerprint: String, keyType: String) -> Bool {
        matches(
            KnownHostTrustRequest(
                hostname: hostname,
                port: port,
                fingerprint: fingerprint,
                keyType: keyType
            )
        )
    }

    func matches(_ trustRequest: KnownHostTrustRequest) -> Bool {
        self.trustRequest == trustRequest
    }

    func addContinuation(id: UUID, _ continuation: CheckedContinuation<Bool, Never>) {
        continuations[id] = continuation
    }

    func containsContinuation(id: UUID) -> Bool {
        continuations[id] != nil
    }

    @discardableResult
    func cancelContinuation(id: UUID) -> Bool {
        continuations.removeValue(forKey: id)?.resume(returning: false)
        return continuations.isEmpty
    }

    func resumeAll(returning value: Bool) {
        let continuations = self.continuations.values
        self.continuations.removeAll()
        for continuation in continuations {
            continuation.resume(returning: value)
        }
    }
}
