import Foundation
import Observation

/// The one delayed request to give a workspace pane the keyboard. A pane that just came to the front, or was just
/// restored, cannot take it at once. Whatever the user does meanwhile replaces or cancels the request.
@MainActor @Observable
final class WorkspaceFocusRequest {
    /// What holds in the window at the moment the request is due.
    struct Conditions {
        /// The pane is among the ones shown and this window owns its terminal.
        var canReachTarget: Bool
        /// A sheet, an alert or the app lock is in front of the terminals.
        var isBlocked: Bool
        /// The pane that has the keyboard now.
        var focused: UUID?
    }

    enum Outcome: Equatable {
        case focusTarget
        /// The keyboard leaves the pane that had it, so that the chosen pane still comes to the front.
        case lowerKeyboard
        case nothing
    }

    /// The pane that is about to get the keyboard. Nil when no request is waiting.
    private(set) var target: UUID?
    /// The pane that had the keyboard when the request was made.
    private(set) var holder: UUID?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    /// Replaces a waiting request. `perform` runs once, when this request is due, and never after `cancel()`.
    func schedule(
        _ target: UUID,
        after delay: Duration,
        from holder: UUID?,
        conditions: @escaping @MainActor () -> Conditions,
        perform: @escaping @MainActor (Outcome) -> Void
    ) {
        cancel()
        self.target = target
        self.holder = holder
        task = Task { @MainActor [weak self, sleep] in
            do { try await sleep(delay) } catch { return }
            // A replaced request is always cancelled, so one that is not is still the current one.
            guard !Task.isCancelled, let self else { return }
            let outcome = Self.outcome(holder: holder, conditions: conditions())
            self.clear()
            perform(outcome)
        }
    }

    func cancel() {
        task?.cancel()
        clear()
    }

    private func clear() {
        task = nil
        target = nil
        holder = nil
    }

    static func outcome(holder: UUID?, conditions: Conditions) -> Outcome {
        guard conditions.canReachTarget else { return .nothing }
        // Another pane took the keyboard meanwhile, or the target has it already.
        if let focused = conditions.focused, focused != holder { return .nothing }
        guard conditions.isBlocked else { return .focusTarget }
        return conditions.focused == nil ? .nothing : .lowerKeyboard
    }
}
