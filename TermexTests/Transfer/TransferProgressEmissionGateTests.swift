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
            checkpointInterval: 2,
            checkpointBytes: 1 * 1024 * 1024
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
        XCTAssertGreaterThan(checkpointed, emitted, "checkpoints keep their byte rule")
    }

    func testFinalProgressAlwaysEmitsAndCheckpoints() {
        let gate = TransferProgressEmissionGate(
            now: 0,
            minimumInterval: 99,
            checkpointInterval: 99,
            checkpointBytes: 1024 * 1024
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

        XCTAssertLessThanOrEqual(emitted, seconds * 4 + 2)
        XCTAssertGreaterThan(checkpointed, emitted, "checkpoints keep their byte rule")
        XCTAssertEqual(lastTransferred, total)
    }

    func testByteVolumeAloneDoesNotEmit() {
        let gate = TransferProgressEmissionGate(now: 0, minimumInterval: 0.25)
        _ = gate.decision(transferred: 1, total: 1 << 40, now: 0)
        let d = gate.decision(transferred: 512 * 1024 * 1024, total: 1 << 40, now: 0.01)
        XCTAssertFalse(d.emit)
        XCTAssertTrue(d.checkpoint)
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
