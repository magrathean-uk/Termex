import UIKit
import XCTest
@testable import TerminalKit
@testable import Termex

/// Runs the workspace's focus requests against real terminal views, and checks the pane in front, the pane of the
/// shared tray, the first responder and the focus flag that the terminal's accessibility value shows.
@MainActor
final class WorkspaceFocusResponderTests: XCTestCase {
    private struct Pane {
        let id = UUID()
        let controller: TerminalController
        let view: TerminalEmulatorView.UIViewType
        /// The view holds its delegate weakly.
        let coordinator: TerminalEmulatorView.Coordinator
    }

    private var window: UIWindow?
    private var originalKeyWindow: UIWindow?
    private var panes: [Pane] = []

    override func tearDown() async throws {
        panes.forEach { $0.controller.dispose() }
        panes = []
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        originalKeyWindow?.makeKey()
        originalKeyWindow = nil
    }

    func testFirstSecondFirstKeepsTheFirstPane() async throws {
        let (a, b) = try makePanes()
        let request = WorkspaceFocusRequest()
        a.controller.becomeFirstResponder()
        try await settle()

        ask(request, for: b, from: a)
        request.cancel()
        try await waitUntilDue()

        assertInUse(a, lastFocused: a)
    }

    func testChosenPaneTakesOver() async throws {
        let (a, b) = try makePanes()
        let request = WorkspaceFocusRequest()
        a.controller.becomeFirstResponder()
        try await settle()

        ask(request, for: b, from: a)
        try await waitUntilDue()

        assertInUse(b, lastFocused: b)
    }

    func testTapAfterRestoreKeepsTheTappedPane() async throws {
        let (a, b) = try makePanes()
        let request = WorkspaceFocusRequest()

        ask(request, for: a, from: nil)
        // SwiftTerm's own tap handling calls the view, not the controller.
        XCTAssertTrue(b.view.becomeFirstResponder())
        try await waitUntilDue()

        assertInUse(b, lastFocused: b)
    }

    private func ask(_ request: WorkspaceFocusRequest, for target: Pane, from holder: Pane?) {
        request.schedule(target.id, after: .milliseconds(100), from: holder?.id) {
            .init(canReachTarget: true, isBlocked: false, focused: self.focusedID)
        } perform: { outcome in
            if outcome == .focusTarget { target.controller.becomeFirstResponder() }
        }
    }

    private var focusedID: UUID? {
        let focused = panes.filter { $0.controller.isKeyboardFocused }
        return focused.count == 1 ? focused[0].id : nil
    }

    private func assertInUse(_ pane: Pane, lastFocused: Pane, file: StaticString = #filePath, line: UInt = #line) {
        let ids = panes.map(\.id)
        let front = WorkspaceFocusTarget.front(
            keyboardFocused: focusedID, lastFocused: lastFocused.id, members: ids, available: ids
        )
        let tray = WorkspaceFocusTarget.resolve(keyboardFocused: focusedID, lastFocused: lastFocused.id, members: ids)
        XCTAssertEqual(front, pane.id, "pane in front", file: file, line: line)
        XCTAssertEqual(tray, pane.id, "pane of the tray", file: file, line: line)
        for other in panes {
            let expected = other.id == pane.id
            XCTAssertEqual(other.view.isFirstResponder, expected, "first responder", file: file, line: line)
            XCTAssertEqual(other.controller.isKeyboardFocused, expected, "focus flag", file: file, line: line)
        }
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(50))
    }

    private func waitUntilDue() async throws {
        try await Task.sleep(for: .milliseconds(300))
    }

    private func makePanes() throws -> (Pane, Pane) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("The app-hosted test did not provide a window scene.")
        }
        originalKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        let first = makePane(), second = makePane()
        panes = [first, second]
        for (index, pane) in panes.enumerated() {
            pane.view.frame = CGRect(x: 0, y: CGFloat(index) * 200, width: 300, height: 200)
            host.view.addSubview(pane.view)
        }
        return (first, second)
    }

    private func makePane() -> Pane {
        let controller = TerminalController()
        let emulator = TerminalEmulatorView(
            controller: controller, onPaste: { _ in false }, onInput: { _ in }, onResize: { _, _ in }
        )
        let coordinator = emulator.makeCoordinator()
        let view = controller.makeOrReuseView(
            delegate: coordinator,
            fontName: "Menlo",
            fontSize: 14,
            foregroundColor: .green,
            backgroundColor: .black,
            rendererBackend: .swiftTerm,
            allowMouseReporting: true,
            optionAsMetaKey: true,
            allowClipboardWriting: true
        )
        return Pane(controller: controller, view: view, coordinator: coordinator)
    }
}
