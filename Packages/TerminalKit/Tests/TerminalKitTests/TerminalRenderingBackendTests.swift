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

    func testRenderMetricsExposeMetalFrameCounters() {
        let metrics = TerminalRenderMetricsSnapshot()
            .updatingSurface(
                columns: 80,
                rows: 24,
                pixelWidth: 1200,
                pixelHeight: 800,
                visibleRange: 0...23,
                transcriptBytes: 1024,
                rowsRebuilt: 3,
                rowsCached: 21,
                backgroundQuadCount: 4,
                glyphQuadCount: 240,
                activeBufferingMode: "perRowPersistent"
            )

        XCTAssertEqual(metrics.rowsRebuilt, 3)
        XCTAssertEqual(metrics.rowsCached, 21)
        XCTAssertEqual(metrics.backgroundQuadCount, 4)
        XCTAssertEqual(metrics.glyphQuadCount, 240)
        XCTAssertEqual(metrics.activeBufferingMode, "perRowPersistent")
    }
}
