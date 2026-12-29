import Foundation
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

    /// Preferences of its own, so that a renderer chosen on this machine changes no result.
    func testRendererComesFromTheEnvironmentThenThePreferencesThenTheDefault() throws {
        let suite = "TerminalRenderingBackendTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func resolved(environment: String?) -> TerminalRenderingBackend {
            TerminalRenderingBackend.resolvedDefault(
                environment: environment.map { [TerminalRenderingBackend.environmentKey: $0] } ?? [:],
                defaults: defaults
            )
        }

        // Saved, then what the environment says: nothing, Metal, Compatibility, and a name that nobody knows.
        let expected: [(saved: String?, results: [TerminalRenderingBackend])] = [
            (nil, [.metalExperimental, .metalExperimental, .swiftTerm, .swiftTerm]),
            ("metalExperimental", [.metalExperimental, .metalExperimental, .swiftTerm, .swiftTerm]),
            ("swiftTerm", [.swiftTerm, .metalExperimental, .swiftTerm, .swiftTerm]),
            ("bogus", [.swiftTerm, .metalExperimental, .swiftTerm, .swiftTerm])
        ]
        for (saved, results) in expected {
            if let saved {
                defaults.set(saved, forKey: TerminalRenderingBackend.userDefaultsKey)
            } else {
                defaults.removeObject(forKey: TerminalRenderingBackend.userDefaultsKey)
            }
            XCTAssertEqual(
                [nil, "metal", "swiftTerm", "bogus"].map(resolved(environment:)), results, saved ?? "nothing saved"
            )
        }
    }

    func testRenderMetricsRecordFeedPressure() {
        let metrics = TerminalRenderMetricsSnapshot()
            .recordingFeed(byteCount: 4096, duration: 0.020, slowThreshold: 0.016)

        XCTAssertEqual(metrics.totalBytesReceived, 4096)
        XCTAssertEqual(metrics.feedEventCount, 1)
        XCTAssertEqual(metrics.lastFeedByteCount, 4096)
        XCTAssertEqual(metrics.slowProcessingCount, 1)
    }

    func testRenderMetricsExposeActiveMetalState() {
        let metrics = TerminalRenderMetricsSnapshot(
            requestedBackend: .metalExperimental,
            activeBackend: .metalExperimental
        )

        XCTAssertTrue(metrics.isMetalActive)
    }

    func testRenderMetricsExposeMetalFrameCounters() {
        let metrics = TerminalRenderMetricsSnapshot(requestedBackend: .metalExperimental, activeBackend: .metalExperimental)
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

    func testFastFeedWithoutPresentationEvidenceIsNotFrameDelivery() {
        let metrics = TerminalRenderMetricsSnapshot(requestedBackend: .metalExperimental, activeBackend: .metalExperimental)
            .recordingFeed(byteCount: 10, duration: 0.001)
        XCTAssertEqual(metrics.frameDelivery, .unavailable)
        XCTAssertEqual(metrics.frameDeliverySummary, "Unavailable")
    }

    func testSimulatorSchedulingIsNotLabelledPresentation() {
        let metrics = TerminalRenderMetricsSnapshot(requestedBackend: .metalExperimental, activeBackend: .metalExperimental)
            .recordingFrameDelivery(.simulatorScheduled(count: 5))
        XCTAssertTrue(metrics.frameDeliverySummary.contains("simulator"))
        XCTAssertFalse(metrics.frameDeliverySummary.contains("presented"))
        let real = metrics.recordingFrameDelivery(.presented(count: 5))
        XCTAssertEqual(real.frameDeliverySummary, "5 frames presented")
    }

    func testCompatibilityDoesNotInheritMetalCounters() {
        var metrics = TerminalRenderMetricsSnapshot(requestedBackend: .metalExperimental, activeBackend: .metalExperimental)
            .recordingFrameDelivery(.presented(count: 9))
            .updatingSurface(columns: 80, rows: 24, pixelWidth: 900, pixelHeight: 600, visibleRange: 0...23,
                             transcriptBytes: 0, rowsRebuilt: 3, rowsCached: 1, backgroundQuadCount: 2,
                             glyphQuadCount: 4, activeBufferingMode: "perRowPersistent")
        metrics = metrics.updatingBackend(requested: .swiftTerm, active: .swiftTerm)
        XCTAssertEqual(metrics.frameDelivery, .unavailable)
        XCTAssertNil(metrics.rowsRebuilt)
        XCTAssertNil(metrics.glyphQuadCount)
        XCTAssertNil(metrics.activeBufferingMode)
        // Stale evidence offered while Compatibility is active is refused.
        XCTAssertEqual(metrics.recordingFrameDelivery(.presented(count: 9)).frameDelivery, .unavailable)
        let surface = metrics.updatingSurface(columns: 80, rows: 24, pixelWidth: 900, pixelHeight: 600,
                                              visibleRange: 0...23, transcriptBytes: 0, rowsRebuilt: 7)
        XCTAssertNil(surface.rowsRebuilt)
    }

    func testPhysicalPixelsUseDisplayScale() {
        XCTAssertEqual(TerminalSurfaceGeometry.physicalPixels(points: 300, scale: 3), 900)
        XCTAssertEqual(TerminalSurfaceGeometry.physicalPixels(points: 100.5, scale: 2), 201)
        XCTAssertNil(TerminalSurfaceGeometry.physicalPixels(points: 0, scale: 3))
        XCTAssertNil(TerminalSurfaceGeometry.physicalPixels(points: 300, scale: 0))
        XCTAssertNil(TerminalSurfaceGeometry.physicalPixels(points: .nan, scale: 3))
    }

    func testSurfaceDistinguishesUnavailableCurrentAndHistorical() {
        let empty = TerminalRenderMetricsSnapshot()
        XCTAssertEqual(empty.surfaceSummary, "Unavailable")
        XCTAssertEqual(empty.pixelSummary, "Unavailable")
        XCTAssertEqual(empty.markingSurfaceGone().surfaceObservation, .unavailable)

        let current = empty.updatingSurface(columns: 80, rows: 24, pixelWidth: 900, pixelHeight: 600,
                                            visibleRange: nil, transcriptBytes: 0)
        XCTAssertEqual(current.surfaceSummary, "80 × 24")
        XCTAssertEqual(current.pixelSummary, "900 × 600 px")
        let historical = current.markingSurfaceGone()
        XCTAssertEqual(historical.surfaceSummary, "80 × 24 (last known)")
        XCTAssertEqual(historical.surfaceObservation, .historical)
    }
}
