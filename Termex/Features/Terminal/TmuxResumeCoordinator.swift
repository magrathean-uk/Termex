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
    private(set) var held: [UInt8] = []

    /// The held bytes can be ordinary text, such as an underscore that the user has just typed. Once the part
    /// that all markers share is there, only a marker can follow.
    var mayHoldOrdinaryText: Bool {
        !held.isEmpty && !TmuxAttachMonitor.mayContainMarker(held)
    }

    /// `holdsPartialMarkers` is false for a session without tmux, which has no markers to wait for.
    mutating func consume(
        _ chunk: [UInt8], holdsPartialMarkers: Bool
    ) -> (output: [UInt8], markers: TmuxAttachMonitor.Resolution?) {
        guard !chunk.isEmpty else { return ([], nil) }
        var output = held.isEmpty ? chunk : held + chunk
        held = []
        var markers: TmuxAttachMonitor.Resolution?
        if TmuxAttachMonitor.mayContainMarker(output) {
            let resolution = TmuxAttachMonitor.resolve(buffer: output)
            output = resolution.cleanedBuffer
            markers = resolution
        }
        if holdsPartialMarkers {
            let count = TmuxAttachMonitor.partialMarkerCount(atEndOf: output)
            held = Array(output.suffix(count))
            output.removeLast(count)
        }
        return (output, markers)
    }

    /// The held bytes, when nothing more comes that could complete a marker.
    mutating func flush() -> [UInt8] {
        defer { held = [] }
        return held
    }
}
