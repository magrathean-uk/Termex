import XCTest
@testable import Termex

final class TransferRateEstimatorTests: XCTestCase {
    func testFirstSampleHasNoRate() {
        var est = TransferRateEstimator()
        XCTAssertEqual(est.update(bytes: 0, at: 0), 0)
    }

    func testSteadyRate() {
        var est = TransferRateEstimator(alpha: 0.5)
        est.update(bytes: 0, at: 0)
        est.update(bytes: 1_000_000, at: 1)   // 1 MB/s
        let rate = est.update(bytes: 2_000_000, at: 2)
        XCTAssertEqual(rate, 1_000_000, accuracy: 1)
    }

    func testEtaComputed() {
        var est = TransferRateEstimator(alpha: 1)
        for second in 0...3 {
            est.update(bytes: UInt64(second) * 1_000_000, at: TimeInterval(second))   // 1 MB/s
        }
        let eta = est.eta(bytesTransferred: 3_000_000, bytesTotal: 8_000_000)
        XCTAssertEqual(eta ?? -1, 5, accuracy: 0.01)   // 5 MB left at 1 MB/s
    }

    func testEtaWaitsForEnoughSamples() {
        var est = TransferRateEstimator(alpha: 1)
        est.update(bytes: 0, at: 0)
        est.update(bytes: 1_000_000, at: 1)
        XCTAssertNil(est.eta(bytesTransferred: 1_000_000, bytesTotal: 6_000_000))
    }

    func testEtaNeedsBothFourSamplesAndTwoSeconds() {
        /// 1 MB/s throughout, with 10 MB in all.
        func eta(sampledAt times: [TimeInterval]) -> TimeInterval? {
            var est = TransferRateEstimator(alpha: 1)
            var bytes: UInt64 = 0
            for time in times {
                bytes = UInt64(time * 1_000_000)
                est.update(bytes: bytes, at: time)
            }
            XCTAssertEqual(est.bytesPerSecond, 1_000_000, accuracy: 1)
            return est.eta(bytesTransferred: bytes, bytesTotal: 10_000_000)
        }

        XCTAssertNil(eta(sampledAt: [0, 1, 2]), "three samples in 2 s")
        XCTAssertNil(eta(sampledAt: [0, 0.5, 1, 1.5]), "four samples in 1.5 s")
        XCTAssertEqual(eta(sampledAt: [0, 0.5, 1, 2]) ?? -1, 8, accuracy: 0.01)
    }

    func testEtaNilWhenComplete() {
        var est = TransferRateEstimator(alpha: 1)
        for second in 0...3 {
            est.update(bytes: UInt64(second) * 2_000_000, at: TimeInterval(second))
        }
        XCTAssertNotNil(est.eta(bytesTransferred: 5_000_000, bytesTotal: 6_000_000))
        XCTAssertNil(est.eta(bytesTransferred: 6_000_000, bytesTotal: 6_000_000))
    }

    func testNonMonotonicSampleIgnored() {
        var est = TransferRateEstimator(alpha: 0.5)
        est.update(bytes: 0, at: 0)
        let r1 = est.update(bytes: 1_000_000, at: 1)
        let r2 = est.update(bytes: 500_000, at: 2)   // went backwards — ignored
        XCTAssertEqual(r1, r2, accuracy: 1)
    }

    func testSummaryFormatsRateAndEta() {
        let s = TransferRateEstimator.summary(bytesPerSecond: 1_000_000, eta: 120)
        XCTAssertTrue(s.contains("/s"))
        XCTAssertTrue(s.contains("left"))
        XCTAssertEqual(TransferRateEstimator.summary(bytesPerSecond: 0, eta: nil), "")
    }
}
