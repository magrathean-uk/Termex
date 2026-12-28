import Foundation
import SSHCore

struct TmuxResumeConsumeResult: Equatable {
    var attachResult: TmuxAttachResult?
    var cleanedOutput: [UInt8]
    var startupCommandFailed: Bool
    var scriptReady: Bool
    var clientEnd: TmuxClientEnd?
}

/// Collects what the server sends until a marker says how the attach went. A marker can arrive in
/// pieces.
struct TmuxResumeCoordinator {
    /// More than any login message and attach marker need. A server that sends more without a marker
    /// is not attaching.
    static let maximumBufferedBytes = 256 * 1024

    private var buffer: [UInt8] = []

    mutating func consume(_ output: [UInt8]) -> TmuxResumeConsumeResult {
        buffer.append(contentsOf: output)
        let resolution = TmuxAttachMonitor.resolve(buffer: buffer)
        buffer = resolution.attachResult == nil ? resolution.cleanedBuffer : []
        if buffer.count > Self.maximumBufferedBytes {
            // Gives up on this side only. The session on the server is left alone.
            buffer = []
            return TmuxResumeConsumeResult(
                attachResult: .attachFailed,
                cleanedOutput: resolution.cleanedBuffer,
                startupCommandFailed: resolution.startupCommandFailed,
                scriptReady: false,
                clientEnd: resolution.clientEnd
            )
        }
        return TmuxResumeConsumeResult(
            attachResult: resolution.attachResult,
            cleanedOutput: resolution.cleanedBuffer,
            startupCommandFailed: resolution.startupCommandFailed,
            scriptReady: resolution.scriptReady,
            clientEnd: resolution.clientEnd
        )
    }
}

/// Finds the markers that arrive after tmux is attached, also when the network cuts one in two. The start of a
/// possible marker is held back; everything else passes at once.
struct TmuxRuntimeMarkerFilter {
    /// The end of the output so far, if it can be the start of a marker.
    private var candidate: [UInt8] = []
    /// How many bytes of it are on the screen already, because the rest took too long.
    private var shownCount = 0

    var isHoldingOutput: Bool { shownCount < candidate.count }

    /// The held bytes contain the part that all markers share. Before that they can well be ordinary text, such
    /// as an underscore that the user has just typed.
    var isProbablyMarker: Bool {
        TmuxAttachMonitor.mayContainMarker(candidate)
    }

    /// `holdsPartialMarkers` is false for a session without tmux, which has no markers to wait for.
    mutating func consume(
        _ chunk: [UInt8], holdsPartialMarkers: Bool
    ) -> (output: [UInt8], markers: TmuxAttachMonitor.Resolution?) {
        guard !chunk.isEmpty else { return ([], nil) }
        var text = candidate.isEmpty ? chunk : candidate + chunk
        /// Bytes at the start of `text` that are on the screen.
        var shown = shownCount
        candidate = []
        shownCount = 0

        var markers: TmuxAttachMonitor.Resolution?
        if TmuxAttachMonitor.mayContainMarker(text) {
            if shown > 0, let start = TmuxAttachMonitor.firstMarkerStart(in: text) { shown = min(shown, start) }
            let resolution = TmuxAttachMonitor.resolve(buffer: text)
            text = resolution.cleanedBuffer
            markers = resolution
        }
        if holdsPartialMarkers {
            let end = text.count - TmuxAttachMonitor.partialMarkerCount(atEndOf: text)
            candidate = Array(text[end...])
            shownCount = max(0, shown - end)
            text.removeSubrange(end...)
        }
        return (Array(text.dropFirst(shown)), markers)
    }

    /// The held bytes, to be shown now. A marker that they start is still recognised when its rest comes.
    mutating func showHeldOutput() -> [UInt8] {
        defer { shownCount = candidate.count }
        return Array(candidate.dropFirst(shownCount))
    }
}
