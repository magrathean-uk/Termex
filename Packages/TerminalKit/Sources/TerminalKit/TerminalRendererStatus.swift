import Foundation

/// What a terminal surface is actually doing, as opposed to what the user asked for.
public enum TerminalRendererPhase: Equatable, Sendable {
    /// Metal was requested and is not yet confirmed (waiting for a window or the first frame).
    case pending
    /// The requested renderer is drawing.
    case active
    /// Metal failed at run time and is being replaced.
    case recovering
    /// Metal was requested but the surface is on Compatibility until a deliberate retry.
    case fallback
}

/// The actual renderer state of one surface, separate from the requested preference.
public struct TerminalRendererStatus: Equatable, Sendable {
    public var requested: TerminalRenderingBackend
    public var phase: TerminalRendererPhase
    /// The renderer currently drawing; nil while Metal is pending and nothing is confirmed.
    public var active: TerminalRenderingBackend?
    /// Concise reason for `recovering` and `fallback`.
    public var reason: String?

    public init(
        requested: TerminalRenderingBackend,
        phase: TerminalRendererPhase,
        active: TerminalRenderingBackend?,
        reason: String? = nil
    ) {
        self.requested = requested
        self.phase = phase
        self.active = active
        self.reason = reason
    }

    public var summary: String {
        switch phase {
        case .pending:
            return "Pending (\(requested.displayName))"
        case .active:
            return "Active: \(active?.displayName ?? requested.displayName)"
        case .recovering:
            return "Recovering: \(reason ?? "Metal is being restarted")"
        case .fallback:
            return "Fallback to \(TerminalRenderingBackend.swiftTerm.displayName): \(reason ?? "Metal unavailable")"
        }
    }

    /// Whether the connection report should offer "Retry Metal".
    public var canRetryMetal: Bool {
        requested == .metalExperimental && phase == .fallback
    }
}

/// Pure state machine behind `TerminalController`'s renderer reporting. It decides when Metal may be
/// activated so that repeated SwiftUI updates cannot start a new activation cycle, and latches an
/// automatic fallback until a deliberate retry, a changed preference or a new surface.
struct TerminalRendererTracker: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case none
        case activateMetal
        case deactivateMetal
    }

    /// Mirrors the states SwiftTerm publishes for its Metal renderer.
    enum RuntimeState: Equatable, Sendable {
        case disabled
        case waitingForFirstFrame
        case healthy
        case recovering
        case fellBack
    }

    private(set) var status: TerminalRendererStatus
    /// Metal setup has been tried for the current preference/surface (successfully or not).
    private var setUpAttempted = false
    /// A deliberate retry is in flight; the old fallback stays reported until it succeeds.
    private var retrying = false
    /// Set after an automatic fallback; blocks activation until a deliberate retry.
    private(set) var fallbackLatched = false

    init(requested: TerminalRenderingBackend = .swiftTerm) {
        status = TerminalRendererStatus(
            requested: requested,
            phase: requested == .metalExperimental ? .pending : .active,
            active: requested == .metalExperimental ? nil : .swiftTerm
        )
    }

    /// Called on every configure. Returns `.activateMetal`/`.deactivateMetal` only when something must change.
    mutating func request(_ backend: TerminalRenderingBackend) -> Action {
        if backend != status.requested {
            self = TerminalRendererTracker(requested: backend)
            return backend == .swiftTerm ? .deactivateMetal : .activateMetal
        }
        switch backend {
        case .swiftTerm:
            return .none
        case .metalExperimental:
            return awaitsActivation ? .activateMetal : .none
        }
    }

    /// Whether the controller should keep waiting for a window before activating.
    var awaitsActivation: Bool {
        status.requested == .metalExperimental && !setUpAttempted && (!fallbackLatched || retrying)
    }

    /// Deliberate retry. The reported state does not change until `metalSetUpSucceeded` / a healthy frame.
    mutating func retry() -> Action {
        guard status.canRetryMetal, !retrying else { return .none }
        retrying = true
        setUpAttempted = false
        return .activateMetal
    }

    mutating func metalSetUpStarted() {
        setUpAttempted = true
    }

    mutating func metalSetUpFailed(reason: String) {
        setUpAttempted = true
        retrying = false
        latchFallback(reason: reason)
    }

    /// Applies a status change published by SwiftTerm. Returns true when the reported status changed.
    @discardableResult
    mutating func observe(_ runtime: RuntimeState) -> Bool {
        let before = status
        guard status.requested == .metalExperimental else { return false }
        switch runtime {
        case .disabled, .waitingForFirstFrame:
            break
        case .healthy:
            // A stale frame report must not undo a latched fallback; only a deliberate retry may.
            guard !fallbackLatched || retrying else { break }
            retrying = false
            fallbackLatched = false
            status = TerminalRendererStatus(requested: .metalExperimental, phase: .active, active: .metalExperimental)
        case .recovering:
            guard !fallbackLatched else { break }
            status = TerminalRendererStatus(
                requested: .metalExperimental,
                phase: .recovering,
                active: .metalExperimental,
                reason: "Metal stopped drawing and is being restarted"
            )
        case .fellBack:
            let reason = status.phase == .recovering
                ? "Metal failed again soon after a restart"
                : "Metal stopped working"
            retrying = false
            latchFallback(reason: reason)
        }
        return status != before
    }

    private mutating func latchFallback(reason: String) {
        fallbackLatched = true
        status = TerminalRendererStatus(
            requested: .metalExperimental,
            phase: .fallback,
            active: .swiftTerm,
            reason: reason
        )
    }
}
