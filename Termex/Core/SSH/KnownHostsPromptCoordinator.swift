import Foundation
import os
import SwiftUI

@MainActor @Observable
final class KnownHostsPromptCoordinator {
    static let shared = KnownHostsPromptCoordinator()

    var pendingRequest: KnownHostPromptRequest?
    private var queue: [KnownHostPromptRequest] = []
    var isPresentingPrompt: Bool { pendingRequest != nil }
    var queuedRequestCount: Int { queue.count }

    private init() {}

    func requestDecision(
        hostname: String,
        port: Int,
        fingerprint: String,
        keyType: String
    ) async -> Bool {
        Log.sshDebug("requestDecision called for \(hostname):\(port)")
        let request = KnownHostPromptRequest(
            hostname: hostname,
            port: port,
            fingerprint: fingerprint,
            keyType: keyType
        )
        let requestID = request.id
        Log.sshDebug("requestDecision created request \(requestID)")
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                Log.sshDebug("requestDecision setting up continuation")
                request.continuation = continuation
                if Task.isCancelled {
                    Log.sshDebug("requestDecision task was cancelled")
                    request.continuation?.resume(returning: false)
                    request.continuation = nil
                    return
                }
                self.queue.append(request)
                Log.sshDebug("requestDecision added to queue size=\(self.queue.count)")
                self.showNextIfNeeded()
            }
        }, onCancel: {
            Log.sshDebug("requestDecision onCancel for \(requestID)")
            Task { @MainActor in
                KnownHostsPromptCoordinator.shared.cancel(requestID: requestID)
            }
        })
    }

    func respond(to request: KnownHostPromptRequest, approved: Bool) {
        Log.sshDebug("respond called approved=\(approved) request=\(request.id)")
        // Use the captured request directly - SwiftUI may have already cleared pendingRequest
        Log.sshDebug("respond resuming continuation approved=\(approved)")
        request.continuation?.resume(returning: approved)
        request.continuation = nil
        // Clear pendingRequest if it's still the same request (may already be nil due to SwiftUI)
        if pendingRequest?.id == request.id {
            pendingRequest = nil
        }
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
        Log.sshDebug("showNextIfNeeded set pendingRequest=\(self.pendingRequest?.id.uuidString ?? "nil")")
    }

    private func cancel(requestID: UUID) {
        if let pending = pendingRequest, pending.id == requestID {
            pending.continuation?.resume(returning: false)
            pending.continuation = nil
            pendingRequest = nil
            showNextIfNeeded()
            return
        }

        if let index = queue.firstIndex(where: { $0.id == requestID }) {
            let removed = queue.remove(at: index)
            removed.continuation?.resume(returning: false)
            removed.continuation = nil
        }
    }

    func resetForTesting() {
        if let pendingRequest {
            pendingRequest.continuation?.resume(returning: false)
            pendingRequest.continuation = nil
            self.pendingRequest = nil
        }
        for request in queue {
            request.continuation?.resume(returning: false)
            request.continuation = nil
        }
        queue.removeAll()
    }
}

@MainActor
final class KnownHostPromptRequest: Identifiable {
    let id = UUID()
    let hostname: String
    let port: Int
    let fingerprint: String
    let keyType: String
    var continuation: CheckedContinuation<Bool, Never>?

    init(
        hostname: String,
        port: Int,
        fingerprint: String,
        keyType: String,
        continuation: CheckedContinuation<Bool, Never>? = nil
    ) {
        self.hostname = hostname
        self.port = port
        self.fingerprint = fingerprint
        self.keyType = keyType
        self.continuation = continuation
    }
}

struct KnownHostsPromptPresenter: View {
    @Bindable var coordinator: KnownHostsPromptCoordinator

    var body: some View {
        ZStack {
            if let request = coordinator.pendingRequest {
                Color.black
                    .opacity(0.22)
                    .ignoresSafeArea()

                VStack {
                    Spacer()

                    TermexGlassCard(padding: TermexDesign.Spacing.l) {
                        Capsule()
                            .fill(Color.secondary.opacity(0.24))
                            .frame(width: 34, height: 5)
                            .frame(maxWidth: .infinity)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Verify Host Key")
                                .font(.title3.weight(.bold))
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            promptDetailRow(label: "Host", value: "\(request.hostname):\(request.port)")
                            promptDetailRow(
                                label: "Fingerprint",
                                value: request.fingerprint,
                                monospaced: true
                            )
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            Color(.secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )

                        HStack(spacing: 12) {
                            Button("Cancel", role: .cancel) {
                                coordinator.respond(to: request, approved: false)
                            }
                            .buttonStyle(TermexSecondaryButtonStyle())
                            .accessibilityIdentifier("knownHostsPrompt.cancel")

                            Button("Trust") {
                                coordinator.respond(to: request, approved: true)
                            }
                            .buttonStyle(TermexPrimaryButtonStyle())
                            .accessibilityIdentifier("knownHostsPrompt.trust")
                        }
                    }
                    .frame(maxWidth: 420, alignment: .leading)
                    .shadow(color: .black.opacity(0.12), radius: 18, x: 0, y: 10)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
        }
        .allowsHitTesting(coordinator.pendingRequest != nil)
        .animation(.snappy(duration: 0.2), value: coordinator.pendingRequest?.id)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("knownHostsPrompt")
    }

    @ViewBuilder
    private func promptDetailRow(label: String, value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Text(value)
                .font(monospaced ? .system(.footnote, design: .monospaced) : .body)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
    }
}
