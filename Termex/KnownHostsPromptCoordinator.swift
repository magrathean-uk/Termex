import Foundation
import SwiftUI
import Combine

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
        let request = KnownHostPromptRequest(
            hostname: hostname,
            port: port,
            fingerprint: fingerprint,
            keyType: keyType
        )
        let requestID = request.id
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                request.continuation = continuation
                if Task.isCancelled {
                    request.continuation?.resume(returning: false)
                    request.continuation = nil
                    return
                }
                queue.append(request)
                showNextIfNeeded()
            }
        }, onCancel: {
            Task { @MainActor in
                KnownHostsPromptCoordinator.shared.cancel(requestID: requestID)
            }
        })
    }

    func respond(to request: KnownHostPromptRequest, approved: Bool) {
        guard pendingRequest?.id == request.id else { return }
        pendingRequest?.continuation?.resume(returning: approved)
        pendingRequest?.continuation = nil
        pendingRequest = nil
        showNextIfNeeded()
    }

    // MARK: - Private Helpers

    private func showNextIfNeeded() {
        guard pendingRequest == nil, !queue.isEmpty else { return }
        pendingRequest = queue.removeFirst()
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
