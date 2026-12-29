import XCTest
@testable import Termex

final class TransferProgressEmissionGateTests: XCTestCase {
    func testCoalescesChunkProgressByTime() {
        let chunkSize: UInt64 = 32 * 1024
        let chunkCount = 4_096
        let total = chunkSize * UInt64(chunkCount)
        let gate = TransferProgressEmissionGate(
            now: 0,
            minimumInterval: 0.12,
            checkpointInterval: 2
        )

        var emitted = 0
        var checkpointed = 0
        for index in 1 ... chunkCount {
            let transferred = UInt64(index) * chunkSize
            let decision = gate.decision(transferred: transferred, total: total, now: 0)
            if decision.emit { emitted += 1 }
            if decision.checkpoint { checkpointed += 1 }
        }

        XCTAssertEqual(emitted, 2, "first and last only when no time passes")
        XCTAssertEqual(checkpointed, 2, "first and last only when no time passes")
    }

    func testFinalProgressAlwaysEmitsAndCheckpoints() {
        let gate = TransferProgressEmissionGate(
            now: 0,
            minimumInterval: 99,
            checkpointInterval: 99
        )

        XCTAssertEqual(
            gate.decision(transferred: 10 * 1024, total: 10 * 1024, now: 0),
            .init(emit: true, checkpoint: true)
        )
    }

    func testHighThroughputBurstPublishesAtMostFourVisualUpdatesPerSecond() {
        // 10 seconds at 100 MiB/s in 32 KiB callbacks (~32k callbacks).
        let chunk: UInt64 = 32 * 1024
        let perSecond = 100 * 1024 * 1024 / Int(chunk)
        let seconds = 10
        let total = chunk * UInt64(perSecond * seconds)
        let gate = TransferProgressEmissionGate(now: 0)

        var emitted = 0
        var checkpointed = 0
        var lastTransferred: UInt64 = 0
        for index in 1 ... perSecond * seconds {
            lastTransferred = UInt64(index) * chunk
            let now = Double(index) / Double(perSecond)
            let decision = gate.decision(transferred: lastTransferred, total: total, now: now)
            if decision.emit { emitted += 1 }
            if decision.checkpoint { checkpointed += 1 }
        }

        XCTAssertGreaterThanOrEqual(emitted, seconds * 4, "an update for every quarter of a second")
        XCTAssertLessThanOrEqual(emitted, seconds * 4 + 2)
        XCTAssertGreaterThanOrEqual(checkpointed, seconds / 2, "a save for every two seconds")
        XCTAssertLessThanOrEqual(checkpointed, seconds / 2 + 2, "one save every two seconds, plus first and last")
        XCTAssertEqual(lastTransferred, total)
    }

    func testUpdatesAndCheckpointsComeAtTheirOwnIntervals() {
        let gate = TransferProgressEmissionGate(now: 0)
        // At 4 s only a checkpoint is due, because the update at 3.875 s was the last one.
        let steps: [(now: TimeInterval, bytes: UInt64, emit: Bool, checkpoint: Bool)] = [
            (0, 100, true, true),
            (0.249, 200, false, false),
            (0.25, 300, true, false),
            (0.499, 400, false, false),
            (0.5, 500, true, false),
            (1.75, 600, true, false),
            (1.999, 700, false, false),
            (2, 800, true, true),
            (3.875, 900, true, false),
            (3.999, 1_000, false, false),
            (4, 1_100, false, true),
            (4.125, 1_200, true, false),
        ]
        for step in steps {
            XCTAssertEqual(
                gate.decision(transferred: step.bytes, total: 10_000, now: step.now),
                .init(emit: step.emit, checkpoint: step.checkpoint),
                "at \(step.now) s"
            )
            XCTAssertEqual(gate.latest, .init(transferred: step.bytes, total: 10_000), "at \(step.now) s")
        }
    }

    func testByteVolumeAloneDoesNotEmit() {
        let gate = TransferProgressEmissionGate(now: 0, minimumInterval: 0.25)
        _ = gate.decision(transferred: 1, total: 1 << 40, now: 0)
        let d = gate.decision(transferred: 512 * 1024 * 1024, total: 1 << 40, now: 0.01)
        XCTAssertFalse(d.emit)
        XCTAssertFalse(d.checkpoint)
    }

    /// A folder download reports a new total, already reached, after each file.
    func testEndOfOneFileInAFolderIsNotTheEndOfTheTransfer() {
        let gate = TransferProgressEmissionGate(now: 0, isFolderDownload: true)
        let decisions = (1...100).map { gate.decision(transferred: $0, total: $0, now: 0) }

        XCTAssertEqual(decisions.filter(\.emit).count, 1)
        XCTAssertEqual(decisions.filter(\.checkpoint).count, 1)
        XCTAssertEqual(gate.latest, .init(transferred: 100, total: 100))
    }

    func testEtaHiddenUntilEnoughSamplesAndDuration() {
        var est = TransferRateEstimator()
        est.update(bytes: 0, at: 0)
        est.update(bytes: 1000, at: 0.5)
        XCTAssertNil(est.eta(bytesTransferred: 1000, bytesTotal: 100_000))
        est.update(bytes: 2000, at: 1)
        est.update(bytes: 3000, at: 2.5)
        XCTAssertNotNil(est.eta(bytesTransferred: 3000, bytesTotal: 100_000))
    }
}
