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
    case checkingConnection
    case reconnecting
    case suspended
    case failed

    var statusText: String? {
        switch self {
        case .idle, .connected, .failed:
            return nil
        case .resolvingConfig:
            return "Resolving connection"
        case .connectingTransport:
            return "Connecting"
        case .awaitingTrust:
            return "Waiting for host trust"
        case .authenticating:
            return "Authenticating"
        case .openingShell:
            return "Opening shell"
        case .checkingTmux:
            return "Checking tmux"
        case .attachingTmux:
            return "Attaching tmux session"
        case .checkingConnection:
            return "Checking connection"
        case .reconnecting:
            return "Reconnecting"
        case .suspended:
            return "Session paused in background. Reconnecting when the app becomes active"
        }
    }
}

struct TmuxAttachMonitor {
    struct Resolution: Equatable {
        var attachResult: TmuxAttachResult?
        var cleanedBuffer: [UInt8]
        var startupCommandFailed: Bool
    }

    /// All tmux markers share this prefix. `resolve` round-trips the whole
    /// chunk through String — far too expensive to run on every output chunk
    /// of a busy session, so callers prefilter with this cheap byte scan.
    /// (Markers split across chunk boundaries were never detectable by the
    /// per-chunk scan, so the prefilter loses nothing.)
    private static let markerSentinel = Array("__TERMEX_TMUX_".utf8)

    static func mayContainMarker(_ buffer: [UInt8]) -> Bool {
        buffer.count >= markerSentinel.count && buffer.firstRange(of: markerSentinel) != nil
    }

    static func resolve(buffer: [UInt8]) -> Resolution {
        var cleaned = String(decoding: buffer, as: UTF8.self)
        var startupCommandFailed = false

        if cleaned.contains(TmuxAttachResult.startupCommandFailed.marker) {
            startupCommandFailed = true
            cleaned = cleaned.replacingOccurrences(of: TmuxAttachResult.startupCommandFailed.marker, with: "")
        }

        for result in [TmuxAttachResult.attached, .created] where cleaned.contains(result.marker) {
            cleaned = cleaned.replacingOccurrences(of: result.marker, with: "")
            return Resolution(
                attachResult: result,
                cleanedBuffer: Array(cleaned.utf8),
                startupCommandFailed: startupCommandFailed
            )
        }

        for result in [TmuxAttachResult.sessionGone, .tmuxMissing, .workingDirectoryMissing, .attachFailed] {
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
