import Combine
import Foundation
import os
import SwiftUI

@MainActor
final class KnownHostsPromptCoordinator: ObservableObject {
    static let shared = KnownHostsPromptCoordinator()

    @Published var pendingRequest: KnownHostPromptRequest?
    private var queue: [KnownHostPromptRequest] = []

    private init() {}

    func requestDecision(
        hostname: String,
        port: Int,
        fingerprint: String,
        keyType: String
    ) async -> Bool {
        Log.ssh.debug(" requestDecision called for \(hostname):\(port)")
        let request = KnownHostPromptRequest(
            hostname: hostname,
            port: port,
            fingerprint: fingerprint,
            keyType: keyType
        )
        let requestID = request.id
        Log.ssh.debug(" requestDecision - created request \(requestID)")
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                Log.ssh.debug(" requestDecision - in continuation, setting up request")
                request.continuation = continuation
                if Task.isCancelled {
                    Log.ssh.debug(" requestDecision - task was cancelled")
                    request.continuation?.resume(returning: false)
                    request.continuation = nil
                    return
                }
                self.queue.append(request)
                Log.ssh.debug(" requestDecision - added to queue, queue size: \(self.queue.count)")
                self.showNextIfNeeded()
            }
        }, onCancel: {
            Log.ssh.debug(" requestDecision - onCancel called for \(requestID)")
            Task { @MainActor in
                KnownHostsPromptCoordinator.shared.cancel(requestID: requestID)
            }
        })
    }

    func respond(to request: KnownHostPromptRequest, approved: Bool) {
        Log.ssh.debug(" respond called, approved=\(approved), request.id=\(request.id)")
        // Use the captured request directly - SwiftUI may have already cleared pendingRequest
        Log.ssh.debug(" respond - resuming continuation with approved=\(approved)")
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
        Log.ssh.debug(" showNextIfNeeded - pendingRequest=\(self.pendingRequest != nil ? "set" : "nil"), queue.count=\(self.queue.count)")
        guard pendingRequest == nil, !queue.isEmpty else {
            Log.ssh.debug(" showNextIfNeeded - nothing to do")
            return
        }
        pendingRequest = queue.removeFirst()
        Log.ssh.debug(" showNextIfNeeded - set pendingRequest to \(self.pendingRequest!.id)")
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
    @ObservedObject var coordinator: KnownHostsPromptCoordinator

    var body: some View {
        EmptyView()
            .alert(item: $coordinator.pendingRequest) { request in
                Alert(
                    title: Text("Trust Host Key?"),
                    message: Text(message(for: request)),
                    primaryButton: .destructive(Text("Deny")) {
                        coordinator.respond(to: request, approved: false)
                    },
                    secondaryButton: .default(Text("Trust")) {
                        coordinator.respond(to: request, approved: true)
                    }
                )
            }
    }

    private func message(for request: KnownHostPromptRequest) -> String {
        "Host \(request.hostname):\(request.port) presented a \(request.keyType) key.\nFingerprint: \(request.fingerprint)"
    }
}
