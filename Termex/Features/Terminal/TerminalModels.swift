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
}

struct ForwardSession: Identifiable {
    enum Status: String {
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

    var requiresRemoteStop: Bool {
        status == .active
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
