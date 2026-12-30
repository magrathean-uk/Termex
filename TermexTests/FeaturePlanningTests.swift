import SSHCore
import TerminalKit
import XCTest
@testable import Termex

final class FeaturePlanningTests: XCTestCase {
    func testRenderMetricsLabelFeedTimeAsProcessingNotFrameDelivery() {
        let fast = TerminalRenderMetricsSnapshot()
            .recordingFeed(byteCount: 2048, duration: 0.004)
        XCTAssertTrue(fast.processingSummary.hasPrefix("Last 4.0 ms"))
        XCTAssertEqual(fast.frameDeliverySummary, "Unavailable")

        var stressed = TerminalRenderMetricsSnapshot()
        for _ in 0..<3 {
            stressed = stressed.recordingFeed(byteCount: 4096, duration: 0.022)
        }
        XCTAssertEqual(stressed.slowProcessingCount, 3)
        XCTAssertFalse(stressed.processingSummary.contains("Frame"))
    }
}
