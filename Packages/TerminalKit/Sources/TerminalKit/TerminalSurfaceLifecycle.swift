import Foundation

/// Where a terminal surface is in its life. Only `disposed` releases renderer resources;
/// the other three keep the emulator, transcript and remote session intact.
public enum TerminalSurfaceState: Sendable, Equatable {
    /// On screen in an active app: normal drawing, cursor blink and focus.
    case visible
    /// Navigated away or behind another tab. Recurring work is paused; the session carries on.
    case temporarilyHidden
    /// The app is inactive or in the background. Recurring work is paused.
    case backgrounded
    /// Final close (session removed or view model released). Terminal: never leaves this state.
    case disposed

    /// Backgrounding wins over hiding, because the app being inactive is the stronger fact.
    public static func resolve(isPresented: Bool, isAppActive: Bool) -> TerminalSurfaceState {
        if !isAppActive { return .backgrounded }
        return isPresented ? .visible : .temporarilyHidden
    }

    /// Whether recurring presentation work (display link, blink timers) must be stopped.
    public var pausesRecurringWork: Bool { self != .visible }

    /// Keep-awake needs a visible, foreground surface and a connected session (not just a present one).
    public func allowsKeepAwake(sessionConnected: Bool) -> Bool {
        self == .visible && sessionConnected
    }
}

/// The renderer-side seam. SwiftTerm's `TerminalView` conforms; tests use a fake.
@MainActor
public protocol TerminalRenderLoop: AnyObject {
    /// Pauses or resumes recurring work (display link, blink timers) without touching the emulator.
    /// Resuming restarts one cursor cycle.
    func setRenderingSuspended(_ suspended: Bool)
    /// Final, idempotent release of the display link, timers and renderer resources.
    func finalizeRendering()
}

public struct TerminalSurfaceCounters: Sendable, Equatable {
    public var suspendCalls = 0
    public var resumeCalls = 0
    public var finalizeCalls = 0
    public init() {}
}

/// Pure state machine that maps presence and app activity to `TerminalSurfaceState` and drives a
/// `TerminalRenderLoop` once per real transition (repeated identical updates are no-ops).
@MainActor
public final class TerminalSurfaceLifecycle {
    public private(set) var state: TerminalSurfaceState = .visible
    public private(set) var counters = TerminalSurfaceCounters()
    private var isPresented = true
    private var isAppActive = true
    private weak var loop: (any TerminalRenderLoop)?

    public init() {}

    /// Attaches a renderer (replacing any previous one) and brings it in line with the current state.
    public func attach(_ newLoop: (any TerminalRenderLoop)?) {
        loop = newLoop
        guard let newLoop else { return }
        switch state {
        case .visible:
            break
        case .temporarilyHidden, .backgrounded:
            counters.suspendCalls += 1
            newLoop.setRenderingSuspended(true)
        case .disposed:
            counters.finalizeCalls += 1
            newLoop.finalizeRendering()
            loop = nil
        }
    }

    public func setPresented(_ presented: Bool) {
        isPresented = presented
        recompute()
    }

    public func setAppActive(_ active: Bool) {
        isAppActive = active
        recompute()
    }

    /// Returns true only for the call that actually disposed the surface.
    @discardableResult
    public func dispose() -> Bool {
        guard state != .disposed else { return false }
        state = .disposed
        detach()
        return true
    }

    /// Releases the attached renderer while leaving the surface state intact.
    func detach() {
        guard let attached = loop else { return }
        loop = nil
        counters.finalizeCalls += 1
        attached.finalizeRendering()
    }

    private func recompute() {
        guard state != .disposed else { return }
        let next = TerminalSurfaceState.resolve(isPresented: isPresented, isAppActive: isAppActive)
        guard next != state else { return }
        let wasPaused = state.pausesRecurringWork
        state = next
        let isPaused = next.pausesRecurringWork
        guard wasPaused != isPaused else { return } // hidden <-> backgrounded: already paused
        if isPaused { counters.suspendCalls += 1 } else { counters.resumeCalls += 1 }
        loop?.setRenderingSuspended(isPaused)
    }
}
