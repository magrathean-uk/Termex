import Foundation
import NIOCore
@preconcurrency import NIOSSH

/// How a shell ended.
public enum SSHShellEnd: Sendable, Equatable {
    /// The shell or command ended by itself. The status is that of the last
    /// command, so any value is a normal end; -1 when the server closed the
    /// shell without giving one.
    case exited(status: Int32)
    /// A signal ended it; the name comes without "SIG", for example "TERM".
    case signalled(String)
    /// The connection under the shell is gone, or the shell's channel failed.
    case connectionLost
    /// This side closed the shell.
    case closedLocally
}

/// What the server has sent and the terminal has not taken yet. When the
/// terminal falls behind, the channel stops reading at `limit`, and SSH flow
/// control then makes the server wait instead of filling the memory.
final class ShellOutputQueue: @unchecked Sendable {
    /// Reading stops at this many bytes and goes on below half of them.
    static let limit = 256 * 1024

    private let lock = NSLock()
    private var chunks = CircularBuffer<[UInt8]>()
    private var queuedBytes = 0
    private var waiter: CheckedContinuation<[UInt8]?, Never>?
    private var pausedReader: (@Sendable () -> Void)?
    private var recordedEnd: SSHShellEnd?
    /// The terminal stopped listening, so output is dropped as it arrives.
    private var isAbandoned = false

    var end: SSHShellEnd? { lock.withLock { recordedEnd } }

    func append(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        let waiter = lock.withLock { () -> CheckedContinuation<[UInt8]?, Never>? in
            guard recordedEnd == nil, !isAbandoned else { return nil }
            if let waiter = self.waiter {
                self.waiter = nil
                return waiter
            }
            chunks.append(bytes)
            queuedBytes += bytes.count
            return nil
        }
        waiter?.resume(returning: bytes)
    }

    /// Whether the channel may read on now. If not, `resume` runs once when the
    /// terminal has caught up.
    func mayRead(orResumeWith resume: @escaping @Sendable () -> Void) -> Bool {
        lock.withLock {
            guard queuedBytes >= Self.limit, recordedEnd == nil, !isAbandoned else { return true }
            pausedReader = resume
            return false
        }
    }

    /// The next block, or nil when the shell has ended and all output is taken.
    func next() async -> [UInt8]? {
        await withCheckedContinuation { (continuation: CheckedContinuation<[UInt8]?, Never>) in
            lock.lock()
            if !isAbandoned, let bytes = chunks.popFirst() {
                queuedBytes -= bytes.count
                var resume: (@Sendable () -> Void)?
                if queuedBytes < Self.limit / 2 {
                    resume = pausedReader
                    pausedReader = nil
                }
                lock.unlock()
                continuation.resume(returning: bytes)
                resume?()
            } else if isAbandoned || recordedEnd != nil {
                lock.unlock()
                continuation.resume(returning: nil)
            } else {
                // One reader at a time: a second one ends the wait of the first.
                let replaced = waiter
                waiter = continuation
                lock.unlock()
                replaced?.resume(returning: nil)
            }
        }
    }

    /// Records how the shell ended. Only the first end counts. Output that is
    /// still queued can be taken afterwards.
    func finish(_ end: SSHShellEnd) {
        let waiter = lock.withLock { () -> CheckedContinuation<[UInt8]?, Never>? in
            guard recordedEnd == nil else { return nil }
            recordedEnd = end
            pausedReader = nil
            defer { self.waiter = nil }
            return self.waiter
        }
        waiter?.resume(returning: nil)
    }

    /// The task that takes the output was cancelled.
    func abandon() {
        let (waiter, resume) = lock.withLock { () -> (CheckedContinuation<[UInt8]?, Never>?, (@Sendable () -> Void)?) in
            isAbandoned = true
            chunks.removeAll()
            queuedBytes = 0
            defer {
                self.waiter = nil
                pausedReader = nil
            }
            return (self.waiter, pausedReader)
        }
        waiter?.resume(returning: nil)
        resume?()
    }
}

public final class SSHShellSession: @unchecked Sendable {
    private let channel: Channel
    private let outputQueue: ShellOutputQueue
    private let closeLock = NSLock()
    private var isClosed = false

    /// Blocks in the order the server sent them. Take them without delay: while
    /// too many wait, the server is held back.
    public let output: AsyncStream<[UInt8]>
    /// How the shell ended, or nil while it runs. Set before `output` finishes.
    public var end: SSHShellEnd? { outputQueue.end }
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

    init(channel: Channel, output queue: ShellOutputQueue) {
        self.channel = channel
        self.outputQueue = queue
        self.output = AsyncStream(unfolding: { await queue.next() }, onCancel: { queue.abandon() })
    }

    deinit {
        outputQueue.finish(.closedLocally)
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
        outputQueue.finish(.closedLocally)
        // Not awaited: the server's answer never comes over a dead link, and the
        // lease would keep that connection in the pool until then.
        channel.close(mode: .all, promise: nil)
        await onClose?()
    }
}
