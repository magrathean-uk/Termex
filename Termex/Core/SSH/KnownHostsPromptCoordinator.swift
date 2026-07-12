import Foundation
import os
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

    func requestDecision(for trustRequest: KnownHostTrustRequest) async -> Bool {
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

                let request = KnownHostPromptRequest(trustRequest: trustRequest)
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
    }

    init(trustRequest: KnownHostTrustRequest) {
        self.trustRequest = trustRequest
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

struct KnownHostsPromptPresenter: View {
    @Bindable var coordinator: KnownHostsPromptCoordinator
    @State private var keyboardHeight: CGFloat = 0

    var body: some View {
        Group {
            if let request = coordinator.pendingRequest {
                ZStack {
                    Color(.systemBackground)
                        .opacity(0.36)
                        .ignoresSafeArea()

                    Color.black
                        .opacity(0.18)
                        .ignoresSafeArea()

                    VStack {
                        Spacer()

                        TermexGlassCard(padding: TermexDesign.Spacing.m) {
                            Capsule()
                                .fill(Color.secondary.opacity(0.24))
                                .frame(width: 34, height: 5)
                                .frame(maxWidth: .infinity)

                            VStack(alignment: .leading, spacing: 5) {
                                Text("Verify Host Key")
                                    .font(TermexDesign.Typography.sheetTitle)
                                Text("Trust only if this fingerprint matches the server you intended to reach.")
                                    .font(TermexDesign.Typography.helper)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            VStack(alignment: .leading, spacing: 8) {
                                promptDetailRow(label: "Host", value: "\(request.hostname):\(request.port)")
                                promptDetailRow(
                                    label: "Fingerprint",
                                    value: groupedFingerprint(request.fingerprint),
                                    monospaced: true
                                )
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous)
                            )

                            HStack(spacing: 8) {
                                Button("Cancel", role: .cancel) {
                                    coordinator.respond(to: request, approved: false)
                                }
                                .buttonStyle(KnownHostPromptPillButtonStyle(role: .secondary))
                                .accessibilityIdentifier("knownHostsPrompt.cancel")

                                Button("Trust") {
                                    coordinator.respond(to: request, approved: true)
                                }
                                .buttonStyle(KnownHostPromptPillButtonStyle(role: .primary))
                                .accessibilityIdentifier("knownHostsPrompt.trust")
                            }
                        }
                        .frame(maxWidth: 420, alignment: .leading)
                        .shadow(color: .black.opacity(0.12), radius: 18, x: 0, y: 10)
                        .padding(.horizontal, 16)
                        .padding(.bottom, keyboardAvoidanceBottomPadding)
                    }
                }
                .allowsHitTesting(true)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("knownHostsPrompt")
            }
        }
        .animation(.snappy(duration: 0.2), value: coordinator.pendingRequest?.id)
        .allowsHitTesting(coordinator.pendingRequest != nil)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { notification in
            withAnimation(.easeOut(duration: 0.2)) {
                keyboardHeight = Self.keyboardHeight(from: notification)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.easeOut(duration: 0.2)) {
                keyboardHeight = 0
            }
        }
    }

    private var keyboardAvoidanceBottomPadding: CGFloat {
        max(16, keyboardHeight + 12)
    }

    private static func keyboardHeight(from notification: Notification) -> CGFloat {
        guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
            return 0
        }
        let screenHeight = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen.bounds.height }
            .first ?? frame.maxY
        return max(0, screenHeight - frame.minY)
    }

    private func groupedFingerprint(_ fingerprint: String) -> String {
        guard fingerprint.hasPrefix("SHA256:") else {
            return fingerprint
        }
        let prefix = "SHA256:"
        let body = String(fingerprint.dropFirst(prefix.count))
        var groups: [String] = []
        var index = body.startIndex
        while index < body.endIndex {
            let end = body.index(index, offsetBy: 4, limitedBy: body.endIndex) ?? body.endIndex
            groups.append(String(body[index..<end]))
            index = end
        }
        return prefix + groups.joined(separator: " ")
    }

    @ViewBuilder
    private func promptDetailRow(label: String, value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(TermexDesign.Typography.badge)
                .foregroundStyle(.secondary)

            Text(value)
                .font(monospaced ? TermexDesign.Typography.body.monospaced() : TermexDesign.Typography.body)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
    }
}

private struct KnownHostPromptPillButtonStyle: ButtonStyle {
    enum Role {
        case primary
        case secondary
    }

    @Environment(\.colorScheme) private var colorScheme

    let role: Role

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(TermexDesign.Typography.action)
            .frame(maxWidth: .infinity)
            .frame(minHeight: TermexDesign.Control.compactPillMinHeight)
            .padding(.horizontal, TermexDesign.Spacing.m)
            .foregroundStyle(foreground)
            .termexGlassCapsule(tint: background, interactive: true)
            .overlay(
                Capsule(style: .continuous)
                    .stroke(border, lineWidth: 1)
            )
            .contentShape(Capsule(style: .continuous))
            .opacity(configuration.isPressed ? 0.86 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private var background: Color {
        switch role {
        case .primary:
            colorScheme == .dark ? Color.white : Color.black
        case .secondary:
            Color(.secondarySystemBackground)
        }
    }

    private var foreground: Color {
        switch role {
        case .primary:
            colorScheme == .dark ? Color.black : Color.white
        case .secondary:
            .primary
        }
    }

    private var border: Color {
        switch role {
        case .primary:
            .clear
        case .secondary:
            Color(.separator).opacity(0.22)
        }
    }
}
