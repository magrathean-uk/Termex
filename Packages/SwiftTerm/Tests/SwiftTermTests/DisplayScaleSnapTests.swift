#if os(macOS)
import Testing
import CoreGraphics
@testable import SwiftTerm

final class DisplayScaleSnapTests {
    @Test func snappingFollowsSuppliedScale() {
        let at2 = TerminalView.snapCellDimension(cellWidth: 7.3, cellHeight: 15.1, scale: 2)
        let at3 = TerminalView.snapCellDimension(cellWidth: 7.3, cellHeight: 15.1, scale: 3)
        #expect(at2.width == 7.5)
        #expect(at3.width == (7.3 * 3).rounded() / 3)
        #expect(at2.height == 15.5)
        #expect(at3.height == (46.0 / 3))
        #expect(at2.width != at3.width)
    }

    @Test func cellsLandOnDevicePixels() {
        for scale in [1.0, 2.0, 3.0] as [CGFloat] {
            for w in stride(from: 5.0, through: 14.0, by: 0.37) {
                let d = TerminalView.snapCellDimension(cellWidth: CGFloat(w), cellHeight: CGFloat(w) * 2.1, scale: scale)
                #expect(abs(d.width * scale - (d.width * scale).rounded()) < 1e-9)
                #expect(abs(d.height * scale - (d.height * scale).rounded()) < 1e-9)
            }
        }
    }

    @Test func scaleChangeIsDetected() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        #expect(!view.displayScaleChanged())
        view.appliedDisplayScale = view.backingScaleFactor() + 1
        #expect(view.displayScaleChanged())
        view.resetFont()
        #expect(!view.displayScaleChanged())
    }
}
#endif
