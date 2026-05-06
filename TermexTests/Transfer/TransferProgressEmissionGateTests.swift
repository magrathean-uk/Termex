import XCTest
@testable import Termex

final class TransferProgressEmissionGateTests: XCTestCase {
    func testCoalescesChunkProgressByBytes() {
        let chunkSize: UInt64 = 32 * 1024
        let chunkCount = 4_096
        let total = chunkSize * UInt64(chunkCount)
        let gate = TransferProgressEmissionGate(
            now: 0,
            minimumInterval: 0.12,
            minimumBytes: 512 * 1024,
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

        XCTAssertLessThan(emitted, 300)
        XCTAssertLessThan(checkpointed, emitted)
    }

    func testFinalProgressAlwaysEmitsAndCheckpoints() {
        let gate = TransferProgressEmissionGate(
            now: 0,
            minimumInterval: 99,
            minimumBytes: 1024 * 1024,
            checkpointInterval: 99,
            checkpointBytes: 1024 * 1024
        )

        XCTAssertEqual(
            gate.decision(transferred: 10 * 1024, total: 10 * 1024, now: 0),
            .init(emit: true, checkpoint: true)
        )
    }
}
