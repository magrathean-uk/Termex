#if os(macOS)
import Testing
import CoreGraphics
@testable import SwiftTerm

// Termex: issue #92 geometry, snapped origin, occupancy and wide-wrap checks.
@MainActor
final class CellGeometryAndOccupancyTests {
    private let scales: [CGFloat] = [1, 2, 3]
    private let cellSizes: [CGFloat] = [7, 7.3, 8.5, 9.37, 13.1]

    @Test func horizontalEdgesAreSharedBetweenNeighbours() {
        for scale in scales {
            for size in cellSizes {
                let cellPx = size * scale
                for origin in [0, 0.4, 3.0] as [CGFloat] {
                    for n in 0..<40 {
                        let a = TerminalView.snappedSpanPx(origin: origin, index: n, cellPx: cellPx)
                        let b = TerminalView.snappedSpanPx(origin: origin, index: n + 1, cellPx: cellPx)
                        #expect(a.max == b.min, "scale \(scale) size \(size) n \(n)")
                        // A wide cell ends where the next single cell starts.
                        let wide = TerminalView.snappedSpanPx(origin: origin, index: n, count: 2, cellPx: cellPx)
                        let next = TerminalView.snappedSpanPx(origin: origin, index: n + 2, cellPx: cellPx)
                        #expect(wide.max == next.min)
                        #expect(wide.min == a.min)
                    }
                }
            }
        }
    }

    @Test func verticalEdgesAreSharedBetweenRows() {
        for scale in scales {
            for size in cellSizes {
                // Rows are laid out upwards from the view height, as in the renderers.
                let cellPx = size * 2.1 * scale
                let height = CGFloat(333.3)
                for row in 0..<30 {
                    let upper = TerminalView.snappedRowOrigin(y: height - cellPx / scale * CGFloat(row + 2), scale: scale) * scale
                    let lower = TerminalView.snappedRowOrigin(y: height - cellPx / scale * CGFloat(row + 1), scale: scale) * scale
                    let up = TerminalView.snappedSpanPx(origin: upper, index: 0, cellPx: cellPx)
                    let lo = TerminalView.snappedSpanPx(origin: lower, index: 0, cellPx: cellPx)
                    // Each row is drawn from its own snapped origin; the shared edge may differ
                    // only by rounding of the fractional cell height, never by a gap larger than 1px
                    // and never as a gap for pixel-snapped cells.
                    #expect(abs(up.max - lo.min) <= 1)
                    let snapped = TerminalView.snapCellDimension(cellWidth: size, cellHeight: size * 2.1, scale: scale)
                    let sPx = snapped.height * scale
                    let u2 = TerminalView.snappedRowOrigin(y: height - snapped.height * CGFloat(row + 2), scale: scale) * scale
                    let l2 = TerminalView.snappedRowOrigin(y: height - snapped.height * CGFloat(row + 1), scale: scale) * scale
                    #expect(TerminalView.snappedSpanPx(origin: u2, index: 0, cellPx: sPx).max == l2.rounded())
                }
            }
        }
    }

    @Test func rowOriginIsSnappedAndShared() {
        for scale in scales {
            for y in stride(from: 0.0, through: 50.0, by: 0.173) {
                let o = TerminalView.snappedRowOrigin(y: CGFloat(y), scale: scale)
                #expect(abs(o * scale - (o * scale).rounded()) < 1e-9)
                #expect(abs(o - CGFloat(y)) <= 0.5 / scale + 1e-9)
                #expect(TerminalView.snappedRowOrigin(y: o, scale: scale) == o)
            }
        }
    }

    @Test func occupancyIsRendererIndependent() {
        let samples: [(String, [Int])] = [
            ("日本語", [2, 0, 2, 0, 2, 0]),
            ("e\u{301}x", [1, 1]),
            ("👨‍👩‍👧", []),
            ("☺\u{FE0F}", []),
            ("abc שלום def", [])
        ]
        for (text, _) in samples {
            let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 30, rows: 3)
            terminal.feed(text: text)
            let line = terminal.buffer.lines[0]
            var widths: [Int] = []
            var col = 0
            while col < 30 {
                let w = Int(line[col].width)
                widths.append(w)
                col += max(1, w)
            }
            // Layout helper used by both renderers: segments must cover cells by their widths.
            let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 100))
            view.terminal.resize(cols: 30, rows: 3)
            view.feed(text: text)
            let info = view.buildAttributedString(row: 0, line: view.terminal.buffer.lines[0], cols: 30)
            let viewLine = view.terminal.buffer.lines[0]
            var occupied = 0
            for c in 0..<30 { let w = Int(viewLine[c].width); if w > 0 && viewLine[c].code != 0 { occupied += w } }
            var termOccupied = 0
            for c in 0..<30 { let w = Int(line[c].width); if w > 0 && line[c].code != 0 { termOccupied += w } }
            #expect(occupied == termOccupied, "\(text)")
            for c in 0..<30 { #expect(viewLine[c].width == line[c].width, "\(text) col \(c)") }
            // Every segment starts at a column and advances by a Terminal width.
            for seg in info.segments {
                #expect(seg.column >= 0 && seg.column + seg.characterCount * seg.columnWidth <= 30, "\(text)")
                if seg.characterCount > 0 && seg.columnWidth > 0 {
                    #expect(Int(line[seg.column].width) == seg.columnWidth || line[seg.column].code == 0
                            || Int(line[seg.column].width) == 0, "\(text) seg col \(seg.column)")
                }
            }
        }
        // Spot checks on Terminal itself.
        let (t, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 3)
        t.feed(text: "日e\u{301}\u{FE0F}")
        #expect(t.buffer.lines[0][0].width == 2)
        #expect(t.buffer.lines[0][2].width == 1)
        #expect(t.buffer.x == 3)
    }

    @Test func wideCharacterAtLastColumnWrapsAndSurvivesScrollAndResize() {
        let (t, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 4, scrollback: 50)
        t.feed(text: "abcdefghi世")
        #expect(t.buffer.y == 1)
        #expect(t.buffer.x == 2)
        #expect(t.buffer.lines[0][9].code == 0 || t.buffer.lines[0][9].width <= 1)
        #expect(t.buffer.lines[1][0].width == 2)
        #expect(t.buffer.lines[1].isWrapped)
        let before = t.getText(start: Position(col: 0, row: 0), end: Position(col: 9, row: 1))
        #expect(before.contains("世"))
        #expect(before.contains("abcdefghi"))

        for _ in 0..<6 { t.feed(text: "\r\nx") }
        // Wide line is now in scrollback; text must be intact.
        let scrolled = t.getText(start: Position(col: 0, row: 0), end: Position(col: 9, row: 1))
        #expect(scrolled.contains("abcdefghi") && scrolled.contains("世"))

        t.resize(cols: 12, rows: 4)
        let all = t.getText(start: Position(col: 0, row: 0), end: Position(col: 11, row: 3))
        #expect(!all.isEmpty)
        let joined = (0..<t.buffer.lines.count).map { t.buffer.lines[$0].translateToString(trimRight: true, skipNullCellsFollowingWide: true) }.joined()
        #expect(joined.contains("abcdefghi世"), "reflow must rejoin wrapped wide char: \(joined)")

        // Cursor stays sane after resize.
        #expect(t.buffer.x >= 0 && t.buffer.x < 12)
        #expect(t.buffer.y >= 0 && t.buffer.y < 4)

        // Narrow then wide again: wide char still not split.
        t.resize(cols: 10, rows: 4)
        let joined2 = (0..<t.buffer.lines.count).map { t.buffer.lines[$0].translateToString(trimRight: true, skipNullCellsFollowingWide: true) }.joined()
        #expect(joined2.contains("abcdefghi世"))
    }
}
#endif
