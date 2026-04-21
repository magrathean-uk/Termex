import Foundation
import SSHCore

enum SessionLifecycleState: String, Codable, Hashable, Sendable {
    case idle
    case connecting
    case authenticating
    case checkingTmux
    case attachingTmux
    case connected
    case reconnecting
    case suspended
    case failed
}

enum ConnectionPhase: String, Codable, Hashable, Sendable {
    case idle
    case resolvingConfig
    case connectingTransport
    case awaitingTrust
    case authenticating
    case openingShell
    case checkingTmux
    case attachingTmux
    case connected
    case reconnecting
    case suspended
    case failed

    var statusText: String? {
        switch self {
        case .idle, .connected, .failed:
            return nil
        case .resolvingConfig:
            return "Resolving connection..."
        case .connectingTransport:
            return "Connecting..."
        case .awaitingTrust:
            return "Waiting for host trust..."
        case .authenticating:
            return "Authenticating..."
        case .openingShell:
            return "Opening shell..."
        case .checkingTmux:
            return "Checking tmux..."
        case .attachingTmux:
            return "Attaching tmux session..."
        case .reconnecting:
            return "Reconnecting..."
        case .suspended:
            return "Session paused in background. Reconnecting when the app becomes active..."
        }
    }
}

struct TmuxAttachMonitor {
    struct Resolution: Equatable {
        var attachResult: TmuxAttachResult?
        var cleanedBuffer: [UInt8]
        var startupCommandFailed: Bool
    }

    static func resolve(buffer: [UInt8]) -> Resolution {
        var cleaned = String(decoding: buffer, as: UTF8.self)
        var startupCommandFailed = false

        if cleaned.contains(TmuxAttachResult.startupCommandFailed.marker) {
            startupCommandFailed = true
            cleaned = cleaned.replacingOccurrences(of: TmuxAttachResult.startupCommandFailed.marker, with: "")
        }

        if cleaned.contains(TmuxAttachResult.attached.marker) {
            cleaned = cleaned.replacingOccurrences(of: TmuxAttachResult.attached.marker, with: "")
            return Resolution(
                attachResult: .attached,
                cleanedBuffer: Array(cleaned.utf8),
                startupCommandFailed: startupCommandFailed
            )
        }

        for result in [TmuxAttachResult.tmuxMissing, .workingDirectoryMissing, .attachFailed] {
            if cleaned.contains(result.marker) {
                cleaned = cleaned.replacingOccurrences(of: result.marker, with: "")
                return Resolution(
                    attachResult: result,
                    cleanedBuffer: Array(cleaned.utf8),
                    startupCommandFailed: startupCommandFailed
                )
            }
        }

        return Resolution(
            attachResult: nil,
            cleanedBuffer: Array(cleaned.utf8),
            startupCommandFailed: startupCommandFailed
        )
    }
}
