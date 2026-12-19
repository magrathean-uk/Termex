import SSHCore
import TerminalKit
import XCTest
@testable import Termex

final class FeaturePlanningTests: XCTestCase {
    func testForwardWebPreviewPlannerOnlyUsesActiveLocalForwards() throws {
        let local = ForwardSession(
            handle: SSHForwardHandle(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!),
            forward: SSHForward(kind: .local, bindAddress: "127.0.0.1", bindPort: 8888, targetHost: "127.0.0.1", targetPort: 8888),
            source: .manual
        )
        let url = try XCTUnwrap(ForwardWebPreviewPlanner.previewURL(for: local))
        XCTAssertEqual(url.absoluteString, "http://127.0.0.1:8888/")

        let dynamic = ForwardSession(
            handle: SSHForwardHandle(id: UUID()),
            forward: SSHForward(kind: .dynamic, bindAddress: "127.0.0.1", bindPort: 1080),
            source: .manual
        )
        XCTAssertNil(ForwardWebPreviewPlanner.previewURL(for: dynamic))
    }

    func testQuickConnectParserAcceptsUserHostPortForms() throws {
        let first = try XCTUnwrap(QuickConnectParser.parse("deploy@example.com:2200"))
        XCTAssertEqual(first.username, "deploy")
        XCTAssertEqual(first.hostname, "example.com")
        XCTAssertEqual(first.port, 2200)

        let second = try XCTUnwrap(QuickConnectParser.parse("ssh://root@prod.internal:22"))
        XCTAssertEqual(second.username, "root")
        XCTAssertEqual(second.hostname, "prod.internal")
        XCTAssertEqual(second.port, 22)

        XCTAssertNil(QuickConnectParser.parse("   "))
        XCTAssertNil(QuickConnectParser.parse("deploy@:22"))
    }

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
