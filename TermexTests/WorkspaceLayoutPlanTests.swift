import CoreGraphics
import XCTest
@testable import Termex

final class WorkspaceLayoutPlanTests: XCTestCase {
    private typealias Plan = WorkspaceLayoutPlan

    private func plan(_ w: CGFloat, _ h: CGFloat, panes: Int, keyboard: CGFloat = 0, minWidth: CGFloat = 120) -> Plan {
        Plan.make(
            size: CGSize(width: w, height: h - keyboard),
            decisionSize: CGSize(width: w, height: h),
            paneCount: panes,
            minimumWidth: minWidth
        )
    }

    private func assertFits(_ plan: Plan, in size: CGSize, file: StaticString = #filePath, line: UInt = #line) {
        let bounds = CGRect(origin: .zero, size: size)
        for frame in plan.frames {
            XCTAssertTrue(bounds.contains(frame), "\(frame) outside \(bounds)", file: file, line: line)
        }
    }

    func testOnePaneFillsUsableAreaEvenOnWideWindow() {
        let p = plan(700, 900, panes: 1)
        XCTAssertEqual(p.arrangement, .single)
        XCTAssertEqual(p.frames, [CGRect(x: 8, y: 8, width: 684, height: 884)])
    }

    func testTwoPanesInSevenHundredPointsShareWidth() {
        let p = plan(700, 900, panes: 2)
        XCTAssertEqual(p.arrangement, .sideBySide)
        XCTAssertEqual(p.frames[0].width, 338)
        XCTAssertEqual(p.frames[1].maxX, 692)
        XCTAssertEqual(p.frames[0].height, 884)
    }

    func testThreePanesSpanTheBottomRowWithNoEmptyTrack() {
        let p = plan(1000, 800, panes: 3)
        XCTAssertEqual(p.arrangement, .twoOverOne)
        XCTAssertEqual(p.frames[2].width, 984)
        XCTAssertEqual(p.frames[2].maxY, 792)
        XCTAssertEqual(p.frames[0].maxX + Plan.spacing, p.frames[1].minX)
        assertFits(p, in: CGSize(width: 1000, height: 800))
    }

    func testFourPanesFormTwoByTwo() {
        let p = plan(1000, 800, panes: 4)
        XCTAssertEqual(p.arrangement, .grid)
        XCTAssertEqual(p.frames[3].maxX, 992)
        XCTAssertEqual(p.frames[3].maxY, 792)
        assertFits(p, in: CGSize(width: 1000, height: 800))
    }

    func testNarrowPhoneStacksTwoPanes() {
        let p = plan(390, 700, panes: 2, minWidth: 200)
        XCTAssertEqual(p.arrangement, .stacked)
        XCTAssertEqual(p.frames[0].width, 374)
        XCTAssertEqual(p.frames[1].maxY, 692)
    }

    func testMinimumWidthOverflowSwitchesToFocusedPresentation() {
        // Two 40-column panes need 2 x 240 + gap; 400 points cannot hold that side by side.
        let p = plan(400, 250, panes: 2, minWidth: 240)
        XCTAssertEqual(p.arrangement, .focused)
        XCTAssertEqual(p.frames.count, 2)
        XCTAssertEqual(p.frames[0], p.frames[1])
        XCTAssertEqual(plan(600, 900, panes: 4).arrangement, .grid)
        XCTAssertEqual(plan(400, 900, panes: 3, minWidth: 240).arrangement, .focused)
    }

    func testMinimumWidthFollowsFontForFortyColumns() {
        XCTAssertEqual(Plan.minimumWidth(fontSize: 14), 336)
        XCTAssertEqual(Plan.minimumWidth(fontSize: 4), 120)
    }

    func testKeyboardHeightNeverChangesArrangement() {
        for panes in 1...4 {
            let closed = plan(390, 700, panes: panes)
            let open = plan(390, 700, panes: panes, keyboard: 340)
            XCTAssertEqual(open.arrangement, closed.arrangement, "\(panes) panes")
            XCTAssertEqual(open.frames.count, closed.frames.count)
        }
        // The keyboard shrinks the frames, not the decision.
        let open = plan(1000, 800, panes: 4, keyboard: 400)
        XCTAssertEqual(open.arrangement, .grid)
        XCTAssertLessThan(open.frames[3].maxY, 800 - 400 + 1)
    }

    func testKeyboardThatLeavesTooLittleHeightForAGridKeepsTheGrid() {
        // The 240 points left hold two rows of 108, below the minimum pane height, so choosing from them
        // would give the focused presentation.
        let reduced = CGSize(width: 1000, height: 640 - 400)
        XCTAssertEqual(Plan.arrangement(for: reduced, paneCount: 4, minimumWidth: 120), .focused)

        let open = plan(1000, 640, panes: 4, keyboard: 400)
        XCTAssertEqual(open.arrangement, .grid)
        // Left to right, then top to bottom.
        XCTAssertEqual(open.frames, [
            CGRect(x: 8, y: 8, width: 488, height: 108),
            CGRect(x: 504, y: 8, width: 488, height: 108),
            CGRect(x: 8, y: 124, width: 488, height: 108),
            CGRect(x: 504, y: 124, width: 488, height: 108)
        ])
        assertFits(open, in: reduced)
    }

    func testRotationKeepsPaneOrder() {
        let portrait = plan(800, 1100, panes: 3)
        let landscape = plan(1100, 800, panes: 3)
        XCTAssertEqual(portrait.frames.count, 3)
        XCTAssertEqual(landscape.frames.count, 3)
        XCTAssertLessThan(landscape.frames[0].minX, landscape.frames[1].minX)
    }

    func testFocusTargetFollowsKeyboardNotPointer() {
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertEqual(WorkspaceFocusTarget.resolve(keyboardFocused: b, lastFocused: a, members: [a, b]), b)
        XCTAssertEqual(WorkspaceFocusTarget.resolve(keyboardFocused: nil, lastFocused: b, members: [a, b]), b)
        // A stale id falls back to the first pane rather than a closed one.
        XCTAssertEqual(WorkspaceFocusTarget.resolve(keyboardFocused: nil, lastFocused: c, members: [a, b]), a)
        XCTAssertNil(WorkspaceFocusTarget.resolve(keyboardFocused: nil, lastFocused: nil, members: []))
    }

    func testUnavailableMemberComesToTheFrontOnlyWhenChosen() {
        let missing = UUID(), a = UUID(), b = UUID()
        func front(keyboard: UUID? = nil, last: UUID?, available: [UUID]) -> UUID? {
            WorkspaceFocusTarget.front(
                keyboardFocused: keyboard, lastFocused: last, members: [missing, a, b], available: available
            )
        }
        XCTAssertEqual(front(last: nil, available: [a, b]), a)
        XCTAssertEqual(front(last: missing, available: [a, b]), missing)
        XCTAssertEqual(front(keyboard: b, last: missing, available: [a, b]), b)
        XCTAssertEqual(front(last: UUID(), available: [a, b]), a)
        XCTAssertEqual(front(last: nil, available: []), missing)
    }

    func testPaneOwnedByAnotherWindowIsNoFocusTarget() {
        let elsewhere = UUID(), here = UUID(), unclaimed = UUID()
        let owners = [elsewhere: "window-1", here: "window-2"]
        let reachable = WorkspaceFocusTarget.reachable([elsewhere, here, unclaimed], scene: "window-2") { owners[$0] }

        XCTAssertEqual(reachable, [here, unclaimed])
        XCTAssertEqual(
            WorkspaceFocusTarget.resolve(keyboardFocused: nil, lastFocused: elsewhere, members: reachable),
            here
        )
        XCTAssertEqual(WorkspaceFocusTarget.reachable([elsewhere], scene: "window-2") { owners[$0] }, [])
    }

    func testSnippetNeverMovesToTheOnlyOtherConnectedPane() {
        let dropped = UUID(), other = UUID(), third = UUID()
        XCTAssertTrue(WorkspaceFocusTarget.snippetWouldChangeTarget(focused: dropped, recipients: [other]))
        XCTAssertFalse(WorkspaceFocusTarget.snippetWouldChangeTarget(focused: other, recipients: [other]))
        XCTAssertFalse(WorkspaceFocusTarget.snippetWouldChangeTarget(focused: nil, recipients: [other]))
        // With several recipients the sheet leaves the choice open.
        XCTAssertFalse(WorkspaceFocusTarget.snippetWouldChangeTarget(focused: dropped, recipients: [other, third]))
    }

    func testPreferredMemberIsShownWhenThereAreMoreMembersThanPanes() {
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertEqual(WorkspacePaneLimit.shown(members: [a, b, c], preferred: c, limit: 2), [a, c])
        XCTAssertEqual(WorkspacePaneLimit.shown(members: [a, b, c], preferred: b, limit: 2), [a, b])
        XCTAssertEqual(WorkspacePaneLimit.shown(members: [a, b, c], preferred: nil, limit: 2), [a, b])
        XCTAssertEqual(WorkspacePaneLimit.shown(members: [a, b], preferred: UUID(), limit: 2), [a, b])
        XCTAssertEqual(WorkspacePaneLimit.shown(members: [a], preferred: a, limit: 2), [a])
    }

    func testSessionCountNamesHiddenAndUnavailableSessions() {
        XCTAssertEqual(WorkspacePaneLimit.summary(members: 1, unavailable: 0, limit: 2), "1 of 2 sessions")
        XCTAssertEqual(WorkspacePaneLimit.summary(members: 3, unavailable: 0, limit: 2), "2 of 3 sessions shown")
        XCTAssertEqual(
            WorkspacePaneLimit.summary(members: 3, unavailable: 1, limit: 2),
            "2 of 3 sessions shown, 1 unavailable"
        )
    }
}
