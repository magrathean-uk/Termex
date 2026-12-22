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

    /// All tmux markers share this prefix. `resolve` searches a chunk once for
    /// each marker, so callers prefilter the output of a busy session with this
    /// single scan. (Markers split across chunk boundaries were never detectable
    /// by the per-chunk scan, so the prefilter loses nothing.)
    private static let markerSentinel = Array("__TERMEX_TMUX_".utf8)

    static func mayContainMarker(_ buffer: [UInt8]) -> Bool {
        buffer.count >= markerSentinel.count && buffer.firstRange(of: markerSentinel) != nil
    }

    /// Works on bytes: a chunk can end inside a character, and turning it into
    /// text would destroy that character.
    static func resolve(buffer: [UInt8]) -> Resolution {
        var cleaned = buffer
        let startupCommandFailed = removeMarker(of: .startupCommandFailed, from: &cleaned)
        let attachResults: [TmuxAttachResult] = [
            .attached, .created, .sessionGone, .tmuxMissing, .workingDirectoryMissing, .attachFailed
        ]
        let attachResult = attachResults.first { removeMarker(of: $0, from: &cleaned) }

        return Resolution(
            attachResult: attachResult,
            cleanedBuffer: cleaned,
            startupCommandFailed: startupCommandFailed
        )
    }

    private static func removeMarker(of result: TmuxAttachResult, from buffer: inout [UInt8]) -> Bool {
        let marker = Array(result.marker.utf8)
        var found = false
        while let range = buffer.firstRange(of: marker) {
            buffer.removeSubrange(range)
            found = true
        }
        return found
    }
}
