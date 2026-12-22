import Foundation
import NIOCore
@preconcurrency import NIOSSH

public final class SSHShellSession: @unchecked Sendable {
    private let channel: Channel
    private let outputContinuation: AsyncStream<[UInt8]>.Continuation
    private let closeLock = NSLock()
    private var isClosed = false

    public let output: AsyncStream<[UInt8]>
    /// SSH server banner message received during authentication (if any)
    public var bannerMessage: String?
    /// The pool lease this shell holds; set by SSHClient before the shell is returned.
    var leaseHolder: UUID?
    /// Releases that lease on an explicit close(). The pool also releases it
    /// when `closeFuture` completes; the holder is one-shot, so only one counts.
    var onClose: (@Sendable () async -> Void)?
    /// Awaited keepalive probe on the transport this shell runs over; set by SSHClient.
    var livenessCheck: (@Sendable () async -> Bool)?
    /// Completes when the shell's channel closes for any reason: explicit
    /// close, remote exit/EOF, a channel error or the parent connection closing.
    var closeFuture: EventLoopFuture<Void> { channel.closeFuture }

    init(channel: Channel, output: AsyncStream<[UInt8]>, continuation: AsyncStream<[UInt8]>.Continuation) {
        self.channel = channel
        self.output = output
        self.outputContinuation = continuation
    }
    
    deinit {
        closeLock.withLock {
            if !isClosed {
                outputContinuation.finish()
            }
        }
    }

    public func send(_ data: Data) async throws {
        let buffer = channel.allocator.buffer(bytes: data)
        let payload = SSHChannelData(type: .channel, data: .byteBuffer(buffer))
        try await channel.writeAndFlush(payload).get()
    }

    public func send(_ text: String) async throws {
        guard let data = text.data(using: .utf8) else { return }
        try await send(data)
    }

    public func resize(columns: Int, rows: Int, pixelWidth: Int = 0, pixelHeight: Int = 0) {
        let request = SSHChannelRequestEvent.WindowChangeRequest(
            terminalCharacterWidth: columns,
            terminalRowHeight: rows,
            terminalPixelWidth: pixelWidth,
            terminalPixelHeight: pixelHeight
        )
        channel.eventLoop.execute {
            self.channel.triggerUserOutboundEvent(request, promise: nil)
        }
    }

    /// Checks that the transport still answers, without needing any terminal
    /// output. True when an SSH keepalive request is answered within its
    /// deadline. False when it is unanswered (the transport is then closed so
    /// the normal disconnect path runs), when the shell is closed or when the
    /// caller is cancelled.
    public func checkConnectionLiveness() async -> Bool {
        let closed = closeLock.withLock { isClosed }
        guard !closed, channel.isActive, let check = livenessCheck else { return false }
        return await check()
    }

    public func close() async {
        let shouldClose = closeLock.withLock {
            guard !isClosed else { return false }
            isClosed = true
            return true
        }
        guard shouldClose else { return }
        outputContinuation.finish()
        // Not awaited: the server's answer never comes over a dead link, and the
        // lease would keep that connection in the pool until then.
        channel.close(mode: .all, promise: nil)
        await onClose?()
    }
}
