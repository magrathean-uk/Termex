import SSHCore
import SwiftUI

struct PassphrasePrompt: Sendable {
    let keychainID: String
    let message: String
}

enum SessionBadge: Equatable {
    case connected
    case paused
    case reconnected
    case error

    var label: String {
        switch self {
        case .connected: return "Live"
        case .paused: return "Paused"
        case .reconnected: return "Reconnected"
        case .error: return "Issue"
        }
    }

    var color: Color {
        switch self {
        case .connected: return .green
        case .paused: return .orange
        case .reconnected: return .cyan
        case .error: return .red
        }
    }
}

/// The kind of session a connection actually established. Set when the
/// connection is confirmed and cleared when it ends.
enum EstablishedSessionKind: Equatable {
    case persistentTmux
    case plainShell
    case local
    case demo

    var label: String {
        switch self {
        case .persistentTmux: return "Shell · tmux"
        case .plainShell: return "Shell · No tmux"
        case .local: return "Local terminal"
        case .demo: return "Demo"
        }
    }
}

/// What a pane's status dot shows. Green is reserved for a confirmed connection.
enum TerminalConnectionIndicator: Equatable {
    case idle
    case pending
    case connected
    case paused
    case disconnected
    case failed
    case demo
    case local

    static func resolve(
        isConnected: Bool,
        lifecycle: SessionLifecycleState,
        sessionBadge: SessionBadge?,
        hasError: Bool,
        kind: EstablishedSessionKind?
    ) -> TerminalConnectionIndicator {
        if isConnected {
            if sessionBadge == .error { return .failed }
            if lifecycle == .suspended || sessionBadge == .paused { return .paused }
            switch kind {
            case .demo: return .demo
            case .local: return .local
            case .persistentTmux, .plainShell: return .connected
            case nil: return .pending
            }
        }
        if hasError || lifecycle == .failed || sessionBadge == .error { return .failed }
        switch lifecycle {
        case .idle: return .idle
        case .connecting, .authenticating, .checkingTmux, .attachingTmux, .reconnecting: return .pending
        case .suspended: return .paused
        case .failed: return .failed
        // Not connected although the session once was: the connection ended.
        case .connected: return .disconnected
        }
    }

    var color: Color {
        switch self {
        case .idle: return .gray
        case .pending, .paused, .disconnected: return .orange
        case .connected: return .green
        case .failed: return .red
        case .demo: return .purple
        case .local: return .blue
        }
    }

    var isPending: Bool { self == .pending }

    var accessibilityLabel: String {
        switch self {
        case .idle: return "Not connected"
        case .pending: return "Connecting"
        case .connected: return "Connected"
        case .paused: return "Paused"
        case .disconnected: return "Disconnected"
        case .failed: return "Connection failed"
        case .demo: return "Demo session"
        case .local: return "Local terminal"
        }
    }
}

struct ConnectionReport: Codable, Hashable {
    var serverName: String
    var effectiveHost: String = "Not connected yet"
    var authSummary: String = "Unknown"
    var proxySummary: String = "Direct"
    var configSummary: String = "No SSH config override"
    var identitySummary: String = "No explicit identity files"
    var keepAliveSummary: String = "Disabled"
    var lastStatus: String = "Idle"
    var lastError: String?
    /// Configured keys that could not be used for this connection, each with its reason. Optional, so that a
    /// report saved before this field existed still reads back.
    var skippedKeys: [String]?
}

struct ForwardSession: Identifiable {
    enum Status: String {
        /// Demo Mode only: the listener for the web preview is not ready yet.
        case starting
        case active
        case inactive
        case error
    }

    let id: UUID
    let handle: SSHForwardHandle
    let forward: SSHForward
    let source: ForwardSource
    var status: Status = .active
    var lastError: String?
    var shouldAttemptRecovery: Bool = true
    /// The user stopped this configured forward. That is no fault, and it stays off until Retry or
    /// the next new connection.
    var isStoppedByUser = false

    var requiresRemoteStop: Bool {
        status == .active || status == .starting
    }

    /// Stopped or failed without the user asking for it.
    var hasIssue: Bool {
        switch status {
        case .starting, .active: false
        case .inactive, .error: !isStoppedByUser
        }
    }

    /// True only while the listener is confirmed; stopped and failed entries stay listed but do not count.
    var hasConfirmedListener: Bool {
        status == .active
    }

    static func confirmedListenerCount(in sessions: [ForwardSession]) -> Int {
        sessions.count(where: \.hasConfirmedListener)
    }

    var directionTitle: String {
        switch forward.kind {
        case .local: "Local"
        case .remote: "Remote"
        case .dynamic: "Dynamic"
        }
    }

    /// Where the listener lives: this device for local and dynamic, the server for remote.
    var listeningDescription: String {
        let side = forward.kind == .remote ? "Server" : "This device"
        return "\(side) \(forward.bindAddress):\(forward.bindPort)"
    }

    var destinationDescription: String {
        switch forward.kind {
        case .dynamic:
            return "SOCKS5 proxy"
        case .local, .remote:
            let side = forward.kind == .remote ? "this device" : "server side"
            return "\(forward.targetHost ?? "?"):\(forward.targetPort ?? 0) (\(side))"
        }
    }

    var actionTitle: String {
        requiresRemoteStop ? "Stop" : "Dismiss"
    }

    init(
        handle: SSHForwardHandle,
        forward: SSHForward,
        source: ForwardSource,
        status: Status = .active,
        lastError: String? = nil,
        shouldAttemptRecovery: Bool = true
    ) {
        self.id = handle.id
        self.handle = handle
        // A free port chosen at the start becomes the forward's own, so that a reconnect can ask for it again.
        var forward = forward
        if forward.bindPort == 0, let boundPort = handle.boundPort {
            forward.bindPort = boundPort
        }
        self.forward = forward
        self.source = source
        self.status = status
        self.lastError = lastError
        self.shouldAttemptRecovery = shouldAttemptRecovery
    }
}

enum ForwardSource: String {
    case config
    case manual
    case preview
}
