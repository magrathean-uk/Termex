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
    /// The hosts that the connection goes through before it reaches this one; empty when direct.
    let jumpHosts: [String]
    /// What DNS says about the key; nil when the SSHFP check is off.
    var sshfpResult: SSHFPCheckResult?

    init(
        hostname: String,
        port: Int,
        fingerprint: String,
        keyType: String,
        publicKeyLine: String? = nil,
        jumpHosts: [String] = [],
        sshfpResult: SSHFPCheckResult? = nil
    ) {
        self.hostname = hostname
        self.port = port
        self.fingerprint = fingerprint
        self.keyType = keyType
        self.publicKeyLine = publicKeyLine
        self.jumpHosts = jumpHosts
        self.sshfpResult = sshfpResult
    }

    var endpointKey: KnownHostEndpointKey {
        KnownHostEndpointKey(hostname: hostname, port: port)
    }

    /// Whether one answer covers both requests. The spelling of the host name does not matter,
    /// because the store does not look at it either.
    func asksAboutSameKey(as other: KnownHostTrustRequest) -> Bool {
        endpointKey == other.endpointKey
            && keyType == other.keyType
            && ImportPlan.canonicalFingerprint(fingerprint) == ImportPlan.canonicalFingerprint(other.fingerprint)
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
    /// Every request without an answer, in all windows, whether its prompt is on screen or queued.
    let waitingRequests: [KnownHostTrustRequest]

    init(
        activePrompt: KnownHostTrustRequest?,
        queuedRequestCount: Int,
        latestEvent: KnownHostTrustEvent?,
        waitingRequests: [KnownHostTrustRequest]? = nil
    ) {
        self.activePrompt = activePrompt
        self.queuedRequestCount = queuedRequestCount
        self.latestEvent = latestEvent
        self.waitingRequests = waitingRequests ?? activePrompt.map { [$0] } ?? []
    }

    var isPresentingPrompt: Bool {
        activePrompt != nil
    }

    /// Whether a connection that goes through or to these endpoints waits for the user's answer.
    func isWaiting(for endpoints: Set<KnownHostEndpointKey>) -> Bool {
        waitingRequests.contains { endpoints.contains($0.endpointKey) }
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

    /// Every request without an answer, in the order of arrival. Each window shows its own first
    /// one, so a prompt in a window that is not on screen never holds up another window.
    private(set) var requests: [KnownHostPromptRequest] = []
    /// Scenes that currently host a prompt presenter (session persistent ids).
    private(set) var registeredSceneIDs: Set<String> = []
    /// Connections that are being opened, and the window that shows each of them.
    @ObservationIgnored private var openingConnections: [OpeningConnection] = []
    private var observers: [UUID: AsyncStream<KnownHostTrustSnapshot>.Continuation] = [:]
    private(set) var latestEvent: KnownHostTrustEvent?

    var trustSnapshot: KnownHostTrustSnapshot {
        KnownHostTrustSnapshot(
            activePrompt: pendingRequest?.trustRequest,
            queuedRequestCount: requests.count - shownRequests.count,
            latestEvent: latestEvent,
            waitingRequests: requests.map(\.trustRequest)
        )
    }

    /// The oldest request without an answer.
    var pendingRequest: KnownHostPromptRequest? { requests.first }

    /// The first request of each window. The others wait behind it.
    private var shownRequests: [KnownHostPromptRequest] {
        var scenes: Set<String?> = []
        return requests.filter { scenes.insert(owningScene(of: $0)).inserted }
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

    /// The request that this window has to show now.
    func requestToShow(in sceneID: String) -> KnownHostPromptRequest? {
        requests.first { owningScene(of: $0) == sceneID }
    }

    func isWaiting(_ request: KnownHostPromptRequest) -> Bool {
        requests.contains { $0 === request }
    }

    /// Notes that a connection is being opened, so that a prompt for one of its endpoints appears
    /// in the window that shows the connection. `scene` returns that window's session identifier.
    /// Call `connectionAttemptEnded` with the result when the attempt succeeds, fails or is cancelled.
    func connectionAttemptStarted(
        to endpoints: Set<KnownHostEndpointKey>,
        scene: @escaping @MainActor () -> String?
    ) -> UUID {
        let connection = OpeningConnection(endpoints: endpoints, scene: scene)
        openingConnections.append(connection)
        return connection.id
    }

    func connectionAttemptEnded(_ id: UUID) {
        openingConnections.removeAll { $0.id == id }
    }

    private struct OpeningConnection {
        let id = UUID()
        let endpoints: Set<KnownHostEndpointKey>
        let scene: @MainActor () -> String?
    }

    private func sceneOfOpeningConnection(to endpoint: KnownHostEndpointKey) -> String? {
        for connection in openingConnections where connection.endpoints.contains(endpoint) {
            if let scene = connection.scene() { return scene }
        }
        return nil
    }

    private func owningScene(of request: KnownHostPromptRequest) -> String? {
        Self.owningScene(
            requested: request.sceneID,
            foreground: Self.foregroundSceneID(),
            registered: registeredSceneIDs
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

    /// `sceneID` is the scene that raised the request. When omitted, it is the scene that shows the
    /// connection to this endpoint, and only when no such connection is known the foreground scene.
    func requestDecision(for trustRequest: KnownHostTrustRequest, sceneID: String? = nil) async -> Bool {
        let requestingScene = sceneID
            ?? sceneOfOpeningConnection(to: trustRequest.endpointKey)
            ?? Self.foregroundSceneID()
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

                let request = KnownHostPromptRequest(trustRequest: trustRequest, sceneID: requestingScene)
                if let existing = self.joinableRequest(for: request) {
                    Log.sshDebug("requestDecision joined duplicate request \(existing.id)")
                    existing.addContinuation(id: continuationID, continuation)
                    return
                }

                request.addContinuation(id: continuationID, continuation)
                self.requests.append(request)
                self.publish(.queued(trustRequest, queuedCount: self.queuedRequestCount))
                Log.sshDebug("requestDecision added, waiting=\(self.requests.count)")
                self.announceShownRequests()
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
        // The key is stored once for all windows, so Trust also answers the same question elsewhere.
        // Cancel refuses only the connections of this prompt.
        let answered = [request] + requests.filter {
            $0 !== request && approved && $0.matches(request.trustRequest)
        }
        requests.removeAll { waiting in answered.contains { $0 === waiting } }
        publish(.resolved(request.trustRequest, approved: approved, queuedCount: queuedRequestCount))
        Log.sshDebug("respond resuming continuation approved=\(approved)")
        for request in answered {
            request.resumeAll(returning: approved)
        }
        announceShownRequests()
    }

    // MARK: - Private Helpers

    private func announceShownRequests() {
        for request in shownRequests where !request.wasAnnounced {
            request.wasAnnounced = true
            publish(.presented(request.trustRequest, queuedCount: queuedRequestCount))
        }
    }

    /// The same question in the same window. In another window it gets a prompt of its own,
    /// because the first one may not be on screen.
    private func joinableRequest(for request: KnownHostPromptRequest) -> KnownHostPromptRequest? {
        let scene = owningScene(of: request)
        return requests.first {
            $0.matches(request.trustRequest) && owningScene(of: $0) == scene
        }
    }

    private func cancel(continuationID: UUID) {
        guard let request = requests.first(where: { $0.containsContinuation(id: continuationID) }),
              request.cancelContinuation(id: continuationID)
        else { return }
        requests.removeAll { $0 === request }
        publish(.cancelled(request.trustRequest, queuedCount: queuedRequestCount))
        announceShownRequests()
    }

    func resetForTesting() {
        for request in requests {
            request.resumeAll(returning: false)
        }
        requests.removeAll()
        openingConnections.removeAll()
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
    /// Whether the event for its appearance has been published.
    fileprivate(set) var wasAnnounced = false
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
        self.trustRequest.asksAboutSameKey(as: trustRequest)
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
