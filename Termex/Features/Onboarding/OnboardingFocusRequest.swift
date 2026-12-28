import Foundation

/// The one delayed request to put the cursor into a field of the next onboarding step. The field cannot take it
/// while the step is still moving in. Whatever the user does meanwhile replaces or cancels the request.
@MainActor
final class OnboardingFocusRequest {
    private var task: Task<Void, Never>?
    private let sleep: @Sendable (Duration) async throws -> Void

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    /// Replaces a waiting request. `perform` runs when the delay is over and `isWanted` still holds then.
    func schedule(
        after delay: Duration,
        isWanted: @escaping @MainActor () -> Bool,
        perform: @escaping @MainActor () -> Void
    ) {
        cancel()
        task = Task { [sleep] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled, isWanted() else { return }
            perform()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
