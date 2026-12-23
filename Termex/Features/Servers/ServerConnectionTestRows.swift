import Foundation
import Observation
import SwiftData
import SwiftUI

/// The connection test of one server form. The form keeps it, so scrolling the rows away does not
/// end a running test, and cancels it when the form closes.
@MainActor @Observable
final class ServerConnectionTestModel {
    private(set) var passphrasePrompt: PassphrasePrompt?
    private var tracker = OnboardingProbeTracker()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var passphraseRequestID: UUID?
    @ObservationIgnored private var passphraseContinuation: CheckedContinuation<String?, Never>?

    func status(for current: OnboardingProbeFingerprint?) -> OnboardingSSHProbeStatus {
        tracker.visibleStatus(for: current)
    }

    func start(
        _ draft: OnboardingServerDraft,
        serverID: UUID? = nil,
        savedPasswordID: String? = nil,
        container: ModelContainer
    ) {
        task?.cancel()
        let token = tracker.begin(for: OnboardingProbeFingerprint(draft))
        if OnboardingSSHProbe.usesFastUITestProbeFailure {
            tracker.complete(
                generation: token,
                status: .failure("Connection test failed. UI test simulated failure.")
            )
            return
        }
        task = Task { [weak self] in
            let status: OnboardingSSHProbeStatus
            do {
                let host = try await ServerConnectionTest.run(
                    draft: draft,
                    serverID: serverID,
                    savedPasswordID: savedPasswordID,
                    container: container,
                    requestPassphrase: { await self?.requestPassphrase(for: $0) }
                )
                status = .success("Connected to \(host.username)@\(host.hostname):\(host.port).")
            } catch is CancellationError {
                status = .idle
            } catch {
                status = .failure(error.localizedDescription)
            }
            // Ignored when the form changed or a newer test started while this one ran.
            self?.tracker.complete(generation: token, status: status)
        }
    }

    /// Call when the form changes: a result counts only for the details that were tested.
    func draftChanged(to current: OnboardingProbeFingerprint?) {
        let generation = tracker.generation
        tracker.draftChanged(to: current)
        if tracker.generation != generation {
            task?.cancel()
        }
    }

    func cancel() {
        task?.cancel()
        tracker.invalidate()
    }

    /// Nil when the user cancelled the prompt.
    func answerPassphrase(_ passphrase: String?) {
        if let passphrase, let prompt = passphrasePrompt {
            KeyUnlockCache.shared.storePassphrase(passphrase, for: prompt.keychainID)
        }
        passphrasePrompt = nil
        passphraseRequestID = nil
        let continuation = passphraseContinuation
        passphraseContinuation = nil
        continuation?.resume(returning: passphrase)
    }

    private func requestPassphrase(for key: KeyPrompt) async -> String? {
        if let cached = KeyUnlockCache.shared.passphrase(for: key.keychainID) {
            return cached
        }
        let requestID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                // One prompt at a time: that of an earlier test gives way.
                answerPassphrase(nil)
                passphraseRequestID = requestID
                passphraseContinuation = continuation
                passphrasePrompt = PassphrasePrompt(
                    keychainID: key.keychainID,
                    message: "Enter passphrase for \(key.displayName)"
                )
            }
        } onCancel: {
            Task { @MainActor in
                guard self.passphraseRequestID == requestID else { return }
                self.answerPassphrase(nil)
            }
        }
    }
}

/// The result of a connection test and the button that starts it, as rows of a form.
struct ServerConnectionTestRows: View {
    let status: OnboardingSSHProbeStatus
    let accessibilityIdentifier: String
    let onTest: () -> Void

    var body: some View {
        switch status {
        case .idle, .testing:
            EmptyView()
        case let .success(message):
            result(message, systemImage: "checkmark.circle.fill", tint: .green)
        case let .failure(message):
            result(message, systemImage: "exclamationmark.triangle.fill", tint: .red)
        }

        Button(action: onTest) {
            HStack(spacing: 8) {
                if status.isTesting {
                    ProgressView()
                }
                Text(status.isTesting ? "Testing" : "Test Connection")
            }
        }
        .disabled(status.isTesting)
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private func result(_ message: String, systemImage: String, tint: Color) -> some View {
        Label {
            Text(message)
                .font(TermexDesign.Typography.caption)
                .foregroundStyle(.secondary)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
        }
    }
}

extension View {
    /// Asks for the passphrase of a protected key while `model` runs a test.
    func connectionTestPassphrasePrompt(_ model: ServerConnectionTestModel) -> some View {
        modifier(ConnectionTestPassphrasePrompt(model: model))
    }
}

private struct ConnectionTestPassphrasePrompt: ViewModifier {
    let model: ServerConnectionTestModel
    @State private var entry = ""

    func body(content: Content) -> some View {
        content.alert(
            "Passphrase Required",
            // Only the buttons answer: a late dismissal must not close the prompt for a second key.
            isPresented: Binding(get: { model.passphrasePrompt != nil }, set: { _ in }),
            presenting: model.passphrasePrompt
        ) { _ in
            SecureField("Passphrase", text: $entry)
                .textContentType(.password)
            Button("Unlock") {
                model.answerPassphrase(entry)
                entry = ""
            }
            Button("Cancel", role: .cancel) {
                model.answerPassphrase(nil)
                entry = ""
            }
        } message: { prompt in
            Text(prompt.message)
        }
    }
}
