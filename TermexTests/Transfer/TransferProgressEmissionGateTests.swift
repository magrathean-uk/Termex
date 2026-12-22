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

        XCTAssertLessThanOrEqual(emitted, seconds * 4 + 2)
        XCTAssertLessThanOrEqual(checkpointed, seconds / 2 + 2, "one save every two seconds, plus first and last")
        XCTAssertEqual(lastTransferred, total)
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
