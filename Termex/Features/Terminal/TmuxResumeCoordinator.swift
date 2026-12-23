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
