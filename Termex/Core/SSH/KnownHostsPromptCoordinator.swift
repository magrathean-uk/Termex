import Foundation
import os
import SwiftUI

@MainActor @Observable
final class KnownHostsPromptCoordinator {
    static let shared = KnownHostsPromptCoordinator()

    var pendingRequest: KnownHostPromptRequest?
    private var queue: [KnownHostPromptRequest] = []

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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if let request = coordinator.pendingRequest {
                Color.black
                    .opacity(colorScheme == .dark ? 0.28 : 0.18)
                    .ignoresSafeArea()

                VStack {
                    Spacer()

                    VStack(alignment: .leading, spacing: 18) {
                        Capsule()
                            .fill(Color.secondary.opacity(0.24))
                            .frame(width: 36, height: 5)
                            .frame(maxWidth: .infinity)

                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(promptIconForeground)
                                .frame(width: 44, height: 44)
                                .background(
                                    promptIconBackground,
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                )

                            VStack(alignment: .leading, spacing: 6) {
                                Text("Verify Host Key")
                                    .font(.title3.weight(.semibold))

                                Text("Termex has not seen this server before. Compare the fingerprint before you trust it.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        HStack(spacing: 8) {
                            promptPill("New Host Key", systemImage: "shield")
                            promptPill(request.keyType, systemImage: "key")
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            promptDetailRow(label: "Host", value: "\(request.hostname):\(request.port)")
                            promptDetailRow(
                                label: "Fingerprint",
                                value: request.fingerprint,
                                monospaced: true
                            )
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            Color(.secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )

                        Text("Trust only if this fingerprint matches the value shown by your server, admin, or provider.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        VStack(spacing: 10) {
                            Button("Cancel", role: .cancel) {
                                coordinator.respond(to: request, approved: false)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("knownHostsPrompt.cancel")

                            Button("Trust Host Key") {
                                coordinator.respond(to: request, approved: true)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("knownHostsPrompt.trust")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .padding(22)
                    .frame(maxWidth: 460, alignment: .leading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.12), radius: 24, x: 0, y: 12)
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

    private var promptIconForeground: Color {
        colorScheme == .dark ? .black : .white
    }

    private var promptIconBackground: Color {
        colorScheme == .dark ? .white : .black
    }

    private func promptPill(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.secondarySystemBackground), in: Capsule())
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
