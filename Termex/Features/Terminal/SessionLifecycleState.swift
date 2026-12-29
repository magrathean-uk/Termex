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
        /// The loader on the server waits for the attach script.
        var scriptReady: Bool
        /// The tmux client stopped after it was attached.
        var clientEnd: TmuxClientEnd?
    }

    /// All tmux markers share this prefix. `resolve` searches a chunk once for
    /// each marker, so callers prefilter the output of a busy session with this
    /// single scan. `TmuxRuntimeMarkerFilter` joins a marker that arrives in pieces first.
    private static let markerSentinel = Array("__TERMEX_TMUX_".utf8)
    private static let attachResults: [TmuxAttachResult] = [
        .attached, .created, .sessionGone, .tmuxMissing, .tmuxTooOld, .workingDirectoryMissing, .attachFailed
    ]
    private static let markers = (
        [TmuxAttachResult.startupCommandFailed.marker, TmuxSessionPlan.scriptReadyMarker]
            + TmuxClientEnd.allCases.map(\.marker) + attachResults.map(\.marker)
    ).map { Array($0.utf8) }
    private static let longestMarkerCount = markers.map(\.count).max() ?? 0

    static func mayContainMarker(_ buffer: [UInt8]) -> Bool {
        buffer.count >= markerSentinel.count && buffer.firstRange(of: markerSentinel) != nil
    }

    static func firstMarkerStart(in buffer: [UInt8]) -> Int? {
        markers.compactMap { buffer.firstRange(of: $0)?.lowerBound }.min()
    }

    /// How many bytes at the end of `buffer` can be the start of a marker whose rest has not arrived.
    static func partialMarkerCount(atEndOf buffer: [UInt8]) -> Int {
        let tail = buffer.suffix(longestMarkerCount - 1)
        for start in tail.indices where tail[start] == UInt8(ascii: "_") {
            let candidate = tail[start...]
            if markers.contains(where: { $0.starts(with: candidate) }) { return candidate.count }
        }
        return 0
    }

    /// Works on bytes: a chunk can end inside a character, and turning it into
    /// text would destroy that character.
    static func resolve(buffer: [UInt8]) -> Resolution {
        var cleaned = buffer
        let startupCommandFailed = removeMarker(TmuxAttachResult.startupCommandFailed.marker, from: &cleaned)
        let scriptReady = removeMarker(TmuxSessionPlan.scriptReadyMarker, from: &cleaned)
        let clientEnd = TmuxClientEnd.allCases.first { removeMarker($0.marker, from: &cleaned) }
        let attachResult = attachResults.first { removeMarker($0.marker, from: &cleaned) }

        return Resolution(
            attachResult: attachResult,
            cleanedBuffer: cleaned,
            startupCommandFailed: startupCommandFailed,
            scriptReady: scriptReady,
            clientEnd: clientEnd
        )
    }

    private static func removeMarker(_ text: String, from buffer: inout [UInt8]) -> Bool {
        let marker = Array(text.utf8)
        var found = false
        while let range = buffer.firstRange(of: marker) {
            buffer.removeSubrange(range)
            found = true
        }
        return found
    }
}
