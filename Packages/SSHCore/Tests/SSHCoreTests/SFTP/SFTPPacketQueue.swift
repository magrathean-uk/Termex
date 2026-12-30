import Foundation
@testable import SSHCore
import XCTest

/// The packets that a manual test writer has taken and that the test answers by hand. A packet that never comes
/// fails the test with a reason instead of holding the whole run.
actor SFTPPacketQueue {
    struct MissingPacketError: LocalizedError {
        let seconds: Double
        let sentBefore: Int
        let last: String?

        var errorDescription: String? {
            "The client sent no further SFTP packet within \(seconds) s. It had sent \(sentBefore), the last one \(last ?? "none")."
        }
    }

    /// Set at the moment of the cancellation, which reaches the actor only later.
    private final class Waiter: @unchecked Sendable {
        let id = UUID()
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    private var packets: [SFTPPacket] = []
    /// In the order in which they began to wait.
    private var waiters: [(waiter: Waiter, continuation: CheckedContinuation<SFTPPacket, any Error>)] = []
    private var sent = 0
    private var last: String?

    var count: Int { packets.count }

    func append(_ packet: SFTPPacket) {
        sent += 1
        // The case name alone: some packets carry a whole chunk of data.
        last = String(describing: packet).prefix { $0 != "(" }.uppercased()
        while !waiters.isEmpty {
            let (waiter, continuation) = waiters.removeFirst()
            guard waiter.isCancelled else { return continuation.resume(returning: packet) }
            continuation.resume(throwing: CancellationError())
        }
        packets.append(packet)
    }

    /// The next packet, which has to come. A waiter that gave up or was cancelled takes none, so a late packet goes
    /// to the next one.
    func next(within seconds: Double = 5) async throws -> SFTPPacket {
        try Task.checkCancellation()
        if !packets.isEmpty { return packets.removeFirst() }
        let waiter = Waiter()
        let timer = Task {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            end(waiter, with: MissingPacketError(seconds: seconds, sentBefore: sent, last: last))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append((waiter, continuation))
            }
        } onCancel: {
            waiter.cancel()
            // Reaches this actor only after the waiter was added.
            Task { await end(waiter, with: CancellationError()) }
        }
    }

    /// For checks that nothing comes: the next packet, or nil after `seconds`.
    func nextIfAny(within seconds: Double) async throws -> SFTPPacket? {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if !packets.isEmpty { return packets.removeFirst() }
            try await Task.sleep(nanoseconds: 10_000_000)
        } while Date() < end
        return nil
    }

    private func end(_ waiter: Waiter, with error: any Error) {
        guard let index = waiters.firstIndex(where: { $0.waiter.id == waiter.id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: error)
    }
}

extension XCTestCase {
    /// Closes the session after the test. A test that gave up half-way leaves a request waiting for its answer, and
    /// the task behind it would stay for ever.
    func endWithTest(_ session: SFTPSession) {
        addTeardownBlock { await session.close() }
    }
}
