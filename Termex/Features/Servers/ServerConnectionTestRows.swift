import Foundation
import Observation
import SSHCore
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
    @ObservationIgnored private var hasClosedPrompt = false

    private static var usesFastUITestFailure: Bool {
        UITestBootstrap.usesFastSSHProbeFailure
    }

    func status(for current: OnboardingProbeFingerprint?) -> OnboardingSSHProbeStatus {
        tracker.visibleStatus(for: current)
    }

    /// Returns the running test, or nil when it ended at once.
    @discardableResult
    func start(
        _ draft: OnboardingServerDraft,
        serverID: UUID? = nil,
        savedPasswordID: String? = nil,
        container: ModelContainer,
        configStorage: ConfigStorage = .standard,
        login: @escaping ServerConnectionTest.Login = ServerConnectionTest.liveLogin
    ) -> Task<Void, Never>? {
        task?.cancel()
        let token = tracker.begin(for: OnboardingProbeFingerprint(draft))
        if Self.usesFastUITestFailure {
            tracker.complete(
                generation: token,
                status: .failure("Connection test failed. UI test simulated failure.")
            )
            return nil
        }
        let task = Task { [weak self] in
            let status: OnboardingSSHProbeStatus
            do {
                let host = try await ServerConnectionTest.run(
                    draft: draft,
                    serverID: serverID,
                    savedPasswordID: savedPasswordID,
                    container: container,
                    configStorage: configStorage,
                    login: login,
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
        self.task = task
        return task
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

    /// Ends a test that still runs and keeps the result of a finished one.
    func cancelIfRunning() {
        guard tracker.isTesting else { return }
        cancel()
    }

    /// Nil when the user cancelled the prompt. Nothing is stored here: the passphrase is kept once it
    /// has opened the key, so that a mistyped one reaches no terminal that waits for the same key.
    func answerPassphrase(_ passphrase: String?) {
        if passphrasePrompt != nil {
            hasClosedPrompt = true
        }
        passphrasePrompt = nil
        passphraseRequestID = nil
        let continuation = passphraseContinuation
        passphraseContinuation = nil
        continuation?.resume(returning: passphrase)
    }

    func requestPassphrase(for key: KeyPrompt) async -> String? {
        if let cached = KeyUnlockCache.shared.passphrase(for: key.keychainID) {
            return cached
        }
        if hasClosedPrompt {
            // The next alert only appears when the one for the previous key has left the screen.
            hasClosedPrompt = false
            try? await Task.sleep(for: .milliseconds(600))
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
        // A cancelled test closes its prompt without a button: what was typed must not wait there
        // for the next key.
        .onChange(of: model.passphrasePrompt?.keychainID) { _, _ in entry = "" }
    }
}
