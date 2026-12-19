import XCTest
@testable import TerminalKit

final class TerminalResizeGateTests: XCTestCase {
    private func grid(_ c: Int, _ r: Int) -> TerminalResizeGate.Grid { .init(columns: c, rows: r) }

    func testUnchangedGridIsNotSentAgain() {
        var gate = TerminalResizeGate()
        XCTAssertEqual(gate.submit(grid(80, 24), now: 0, throttled: false), grid(80, 24))
        XCTAssertNil(gate.submit(grid(80, 24), now: 1, throttled: false))
        XCTAssertNil(gate.submit(grid(80, 24), now: 2, throttled: true))
        XCTAssertEqual(gate.submit(grid(81, 24), now: 3, throttled: false), grid(81, 24))
    }

    func testPinchSendsAtMostOncePerIntervalAndFlushDeliversFinalGrid() {
        var gate = TerminalResizeGate(interval: 0.15)
        XCTAssertEqual(gate.submit(grid(80, 24), now: 0, throttled: true), grid(80, 24))
        XCTAssertNil(gate.submit(grid(70, 20), now: 0.05, throttled: true))
        XCTAssertNil(gate.submit(grid(60, 18), now: 0.10, throttled: true))
        XCTAssertEqual(gate.flush(now: 0.12), grid(60, 18))
        XCTAssertNil(gate.flush(now: 0.2))
        XCTAssertEqual(gate.lastSent, grid(60, 18))
    }

    func testReturningToSentGridDropsHeldResize() {
        var gate = TerminalResizeGate()
        _ = gate.submit(grid(80, 24), now: 0, throttled: true)
        XCTAssertNil(gate.submit(grid(70, 20), now: 0.01, throttled: true))
        XCTAssertNil(gate.submit(grid(80, 24), now: 0.02, throttled: true))
        XCTAssertNil(gate.flush(now: 1))
    }

    func testIntervalElapsedSendsImmediately() {
        var gate = TerminalResizeGate(interval: 0.15)
        _ = gate.submit(grid(80, 24), now: 0, throttled: true)
        XCTAssertEqual(gate.submit(grid(70, 20), now: 0.2, throttled: true), grid(70, 20))
    }

    func testResetSendsSameGridAgain() {
        var gate = TerminalResizeGate()
        _ = gate.submit(grid(80, 24), now: 0, throttled: false)
        gate.reset()
        XCTAssertEqual(gate.submit(grid(80, 24), now: 1, throttled: false), grid(80, 24))
    }

    func testZoomClampsAndIgnoresSubStepChanges() {
        XCTAssertNil(TerminalZoom.proposedSize(base: 14, scale: 1.01, current: 14))
        XCTAssertEqual(TerminalZoom.proposedSize(base: 14, scale: 10, current: 14), 32)
        XCTAssertEqual(TerminalZoom.proposedSize(base: 14, scale: 0.1, current: 14), 6)
        XCTAssertNil(TerminalZoom.proposedSize(base: 14, scale: 10, current: 32))
        XCTAssertNil(TerminalZoom.proposedSize(base: 14, scale: .nan, current: 14))
    }

#if canImport(UIKit)
    @MainActor
    func testControllerZoomIsLocalAndFallsBackToDefault() {
        let a = TerminalController()
        let b = TerminalController()
        XCTAssertEqual(a.effectiveFontSize(default: 14), 14)
        a.fontSizeOverride = 20
        XCTAssertEqual(a.effectiveFontSize(default: 14), 20)
        XCTAssertEqual(b.effectiveFontSize(default: 14), 14)
        a.fontSizeOverride = nil
        XCTAssertEqual(a.effectiveFontSize(default: 15), 15)
    }
#endif
}
