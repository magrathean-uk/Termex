import XCTest
@testable import TerminalKit

final class TerminalRenderingBackendTests: XCTestCase {
    func testUnknownRendererFallsBackToSwiftTerm() {
        XCTAssertEqual(TerminalRenderingBackend.resolved(rawValue: nil), .swiftTerm)
        XCTAssertEqual(TerminalRenderingBackend.resolved(rawValue: ""), .swiftTerm)
        XCTAssertEqual(TerminalRenderingBackend.resolved(rawValue: "bogus"), .swiftTerm)
    }

    func testMetalExperimentalRendererCanBeResolved() {
        XCTAssertEqual(TerminalRenderingBackend.resolved(rawValue: "metalExperimental"), .metalExperimental)
        XCTAssertEqual(TerminalRenderingBackend.resolved(rawValue: "metal"), .metalExperimental)
        XCTAssertEqual(TerminalRenderingBackend.resolved(rawValue: "gpu"), .metalExperimental)
    }

    func testEnvironmentRendererChoiceIsHiddenAndDefaultsSafe() {
        XCTAssertEqual(TerminalRenderingBackend.resolvedDefault(environment: [:]), .metalExperimental)
        XCTAssertEqual(
            TerminalRenderingBackend.resolvedDefault(environment: [TerminalRenderingBackend.environmentKey: "metal"]),
            .metalExperimental
        )
        XCTAssertEqual(
            TerminalRenderingBackend.resolvedDefault(environment: [TerminalRenderingBackend.environmentKey: "bogus"]),
            .swiftTerm
        )
    }

    func testRenderMetricsRecordFeedPressure() {
        let metrics = TerminalRenderMetricsSnapshot()
            .recordingFeed(byteCount: 4096, duration: 0.020, frameBudget: 0.016)

        XCTAssertEqual(metrics.totalBytesReceived, 4096)
        XCTAssertEqual(metrics.feedEventCount, 1)
        XCTAssertEqual(metrics.lastFeedByteCount, 4096)
        XCTAssertEqual(metrics.droppedFeedBudgetCount, 1)
    }

    func testRenderMetricsExposeActiveMetalState() {
        let metrics = TerminalRenderMetricsSnapshot(
            requestedBackend: .metalExperimental,
            activeBackend: .metalExperimental
        )

        XCTAssertTrue(metrics.isMetalActive)
    }
}
