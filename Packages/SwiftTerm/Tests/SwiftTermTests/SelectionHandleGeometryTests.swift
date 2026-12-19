import XCTest
@testable import SwiftTerm

final class SelectionHandleGeometryTests: XCTestCase {
    func testHandlesSitAtSelectionEdgesInContentCoordinates() {
        let g = SelectionHandleGeometry(selectionStart: Position(col: 3, row: 2),
                                        selectionEnd: Position(col: 10, row: 5),
                                        cellWidth: 8, cellHeight: 16)
        XCTAssertEqual(g.start.line.midX, 24)
        XCTAssertEqual(g.start.line.minY, 32)
        XCTAssertEqual(g.start.knob.maxY, 32)      // knob above the first row
        XCTAssertEqual(g.end.line.midX, 80)
        XCTAssertEqual(g.end.line.maxY, 96)
        XCTAssertEqual(g.end.knob.minY, 96)        // knob below the last row
    }

    func testReversedSelectionNormalises() {
        let a = SelectionHandleGeometry(selectionStart: Position(col: 10, row: 5),
                                        selectionEnd: Position(col: 3, row: 2),
                                        cellWidth: 8, cellHeight: 16)
        let b = SelectionHandleGeometry(selectionStart: Position(col: 3, row: 2),
                                        selectionEnd: Position(col: 10, row: 5),
                                        cellWidth: 8, cellHeight: 16)
        XCTAssertEqual(a, b)
    }

    func testDragTargetsFollowCellSizeChanges() {
        let small = SelectionHandleGeometry(selectionStart: Position(col: 3, row: 2),
                                            selectionEnd: Position(col: 10, row: 5),
                                            cellWidth: 8, cellHeight: 16)
        let zoomed = SelectionHandleGeometry(selectionStart: Position(col: 3, row: 2),
                                             selectionEnd: Position(col: 10, row: 5),
                                             cellWidth: 16, cellHeight: 32)
        XCTAssertEqual(small.target(at: CGPoint(x: 24, y: 26)), .start)
        XCTAssertNil(zoomed.target(at: CGPoint(x: 24, y: 26)))
        XCTAssertEqual(zoomed.target(at: CGPoint(x: 48, y: 56)), .start)
        XCTAssertEqual(zoomed.target(at: CGPoint(x: 160, y: 200)), .end)
    }

    func testHitRectsAreTouchSized() {
        let g = SelectionHandleGeometry(selectionStart: Position(col: 3, row: 2),
                                        selectionEnd: Position(col: 10, row: 5),
                                        cellWidth: 8, cellHeight: 16)
        XCTAssertGreaterThanOrEqual(g.start.hitRect.width, 44)
        XCTAssertGreaterThanOrEqual(g.end.hitRect.height, 44)
    }

    func testOverlappingTargetsPickNearerKnob() {
        let g = SelectionHandleGeometry(selectionStart: Position(col: 3, row: 2),
                                        selectionEnd: Position(col: 3, row: 3),
                                        cellWidth: 8, cellHeight: 16)
        XCTAssertEqual(g.target(at: CGPoint(x: 24, y: 26)), .start)
        XCTAssertEqual(g.target(at: CGPoint(x: 24, y: 70)), .end)
    }
}
