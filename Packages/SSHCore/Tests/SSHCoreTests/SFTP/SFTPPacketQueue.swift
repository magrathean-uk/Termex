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

    private var packets: [SFTPPacket] = []
    /// In the order in which they began to wait.
    private var waiters: [(id: UUID, continuation: CheckedContinuation<SFTPPacket, any Error>)] = []
    private var sent = 0
    private var last: String?

    var count: Int { packets.count }
    var waiterCount: Int { waiters.count }

    func append(_ packet: SFTPPacket) {
        sent += 1
        // The case name alone: some packets carry a whole chunk of data.
        last = String(describing: packet).prefix { $0 != "(" }.uppercased()
        if waiters.isEmpty {
            packets.append(packet)
        } else {
            waiters.removeFirst().continuation.resume(returning: packet)
        }
    }

    /// The next packet, which has to come. A waiter that gave up or was cancelled takes none, so a late packet goes
    /// to the next one.
    func next(within seconds: Double = 5) async throws -> SFTPPacket {
        try Task.checkCancellation()
        if !packets.isEmpty { return packets.removeFirst() }
        let id = UUID()
        let timer = Task {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            end(id, with: MissingPacketError(seconds: seconds, sentBefore: sent, last: last))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append((id, continuation))
            }
        } onCancel: {
            // Reaches this actor only after the waiter was added.
            Task { await end(id, with: CancellationError()) }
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

    private func end(_ id: UUID, with error: any Error) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: error)
    }
}

final class SFTPPacketQueueTests: XCTestCase {
    private func close(_ id: UInt32) -> SFTPPacket { .close(requestID: id, handle: Data()) }

    private func requestID(_ packet: SFTPPacket?) -> UInt32? {
        guard case .close(let id, _) = packet else { return nil }
        return id
    }

    func testAWaiterGetsAPacketThatComesLater() async throws {
        let queue = SFTPPacketQueue()
        let waiter = Task { try await queue.next() }
        try await waitForWaiters(1, in: queue)
        await queue.append(close(1))
        let packet = try await waiter.value
        XCTAssertEqual(requestID(packet), 1)
    }

    func testAMissingPacketFailsWithAReasonAndTheNextWaiterGetsTheLateOne() async throws {
        let queue = SFTPPacketQueue()
        await queue.append(close(1))
        _ = try await queue.next()
        do {
            _ = try await queue.next(within: 0.05)
            XCTFail("No packet was sent")
        } catch {
            XCTAssertEqual(
                error.localizedDescription,
                "The client sent no further SFTP packet within 0.05 s. It had sent 1, the last one CLOSE."
            )
        }
        let left = await queue.waiterCount
        XCTAssertEqual(left, 0)

        await queue.append(close(2))
        let late = try await queue.next()
        XCTAssertEqual(requestID(late), 2)
    }

    func testACancelledWaiterTakesNoPacketFromTheOneBehindIt() async throws {
        let queue = SFTPPacketQueue()
        let cancelled = Task { try await queue.next() }
        try await waitForWaiters(1, in: queue)
        let waiting = Task { try await queue.next() }
        try await waitForWaiters(2, in: queue)

        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        await queue.append(close(1))
        let packet = try await waiting.value
        XCTAssertEqual(requestID(packet), 1)
        let (packets, waiters) = await (queue.count, queue.waiterCount)
        XCTAssertEqual(packets, 0)
        XCTAssertEqual(waiters, 0)
    }

    func testACheckForNoPacketDoesNotFail() async throws {
        let queue = SFTPPacketQueue()
        let nothing = try await queue.nextIfAny(within: 0.05)
        XCTAssertNil(nothing)
        await queue.append(close(1))
        let packet = try await queue.nextIfAny(within: 0.05)
        XCTAssertEqual(requestID(packet), 1)
    }

    private func waitForWaiters(_ count: Int, in queue: SFTPPacketQueue) async throws {
        for _ in 0..<500 {
            if await queue.waiterCount == count { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("The waiter did not begin to wait")
    }
}
