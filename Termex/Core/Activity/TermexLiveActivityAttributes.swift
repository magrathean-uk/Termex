import ActivityKit
import Foundation

struct TermexLiveActivityAttributes: ActivityAttributes {
    /// Deliberately carries no server or file names (Lock Screen privacy) and
    /// no renderer health.
    struct ContentState: Codable, Hashable {
        var activeSessions: Int
        var runningTransfers: Int
        var retryingTransfers: Int = 0
        var operationID: String?
        var transferPhase: String?
        var transferBytesTransferred: Int64?
        var transferBytesTotal: Int64?
        var transferDirection: String?
        /// The app is suspended, so nothing moves until it is opened. Optional, because an activity that an
        /// earlier version started has no such value.
        var isPaused: Bool?
    }

    var title: String
}

extension TermexLiveActivityAttributes.ContentState {
    var totalTransfers: Int { runningTransfers + retryingTransfers }
    var isRetrying: Bool { transferPhase == "retrying" }
    private var paused: Bool { isPaused == true }

    /// 0...1 when a single transfer reports a usable total.
    var transferFraction: Double? {
        guard !paused, let total = transferBytesTotal, total > 0, let done = transferBytesTransferred else { return nil }
        return min(1, max(0, Double(done) / Double(total)))
    }

    private var directionWord: String { transferDirection == "up" ? "Upload" : "Download" }

    private func plural(_ n: Int, _ one: String, _ many: String) -> String {
        "\(n) \(n == 1 ? one : many)"
    }

    /// Zero counts are omitted. Never names a server or file.
    var detailLine: String {
        if paused { return "Open Termex to continue" }
        var parts: [String] = []
        if activeSessions > 0 { parts.append(plural(activeSessions, "SSH session", "SSH sessions")) }
        if runningTransfers > 0 { parts.append(plural(runningTransfers, "transfer", "transfers")) }
        if retryingTransfers > 0 { parts.append("\(retryingTransfers) retrying") }
        return parts.isEmpty ? "Termex" : parts.joined(separator: ", ")
    }

    var headline: String {
        if paused { return "Termex is paused" }
        if totalTransfers == 0 { return plural(activeSessions, "SSH session", "SSH sessions") }
        if totalTransfers == 1 {
            if isRetrying { return "\(directionWord) retrying" }
            return "\(directionWord) in progress"
        }
        return "\(totalTransfers) transfers"
    }

    /// One meaningful fact for the compact presentation.
    var compactText: String {
        if paused { return "Paused" }
        if totalTransfers == 1 {
            if isRetrying { return "Retrying" }
            if let f = transferFraction { return "\(directionWord) \(Int(f * 100)) %" }
            return directionWord
        }
        if totalTransfers > 1 { return "\(totalTransfers) transfers" }
        return plural(activeSessions, "session", "sessions")
    }

    var compactSymbol: String {
        if paused { return "pause.circle" }
        if totalTransfers > 0 { return transferDirection == "up" ? "arrow.up" : "arrow.down" }
        return "terminal"
    }
}
