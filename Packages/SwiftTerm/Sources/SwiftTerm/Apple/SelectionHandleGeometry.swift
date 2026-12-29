//
// SelectionHandleGeometry.swift
//
// Termex: backend-independent geometry for the two selection handles, shared by
// the Metal and Core Graphics renderers. All rectangles are in the terminal
// view's content coordinates (y grows downwards, row N starts at N * cellHeight),
// the same space `calculateTapHit` reads gestures in.
//
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

struct SelectionHandleGeometry: Equatable {
    struct Handle: Equatable {
        /// Vertical caret line at the selection edge.
        var line: CGRect
        /// Round knob; above the line for the start handle, below for the end handle.
        var knob: CGRect
        /// Drag target: line plus knob, grown to a touchable size.
        var hitRect: CGRect
    }

    static let knobSize: CGFloat = 12
    static let minimumHitSize: CGFloat = 44

    var start: Handle
    var end: Handle

    /// Normalised (start before end) positions for an emulator selection.
    static func normalised(_ a: Position, _ b: Position) -> (start: Position, end: Position) {
        Position.compare(a, b) == .before ? (a, b) : (b, a)
    }

    init(selectionStart: Position, selectionEnd: Position, cellWidth: CGFloat, cellHeight: CGFloat) {
        let (s, e) = Self.normalised(selectionStart, selectionEnd)
        start = Self.handle(position: s, isStart: true, cellWidth: cellWidth, cellHeight: cellHeight)
        end = Self.handle(position: e, isStart: false, cellWidth: cellWidth, cellHeight: cellHeight)
    }

    private static func handle(position: Position, isStart: Bool, cellWidth: CGFloat, cellHeight: CGFloat) -> Handle {
        let x = CGFloat(position.col) * cellWidth
        let top = CGFloat(position.row) * cellHeight
        let line = CGRect(x: x - 1, y: top, width: 2, height: cellHeight)
        let knob = CGRect(x: x - knobSize / 2,
                          y: isStart ? top - knobSize : top + cellHeight,
                          width: knobSize, height: knobSize)
        var hit = line.union(knob)
        let dx = max(0, (minimumHitSize - hit.width) / 2)
        let dy = max(0, (minimumHitSize - hit.height) / 2)
        hit = hit.insetBy(dx: -dx, dy: -dy)
        return Handle(line: line, knob: knob, hitRect: hit)
    }

    enum Target { case start, end }

    /// Which handle (if any) a point in content coordinates grabs. When both
    /// targets overlap the nearer knob centre wins.
    func target(at point: CGPoint) -> Target? {
        let inStart = start.hitRect.contains(point)
        let inEnd = end.hitRect.contains(point)
        switch (inStart, inEnd) {
        case (false, false): return nil
        case (true, false): return .start
        case (false, true): return .end
        case (true, true):
            func d(_ h: Handle) -> CGFloat {
                hypot(point.x - h.knob.midX, point.y - h.knob.midY)
            }
            return d(start) <= d(end) ? .start : .end
        }
    }
}
