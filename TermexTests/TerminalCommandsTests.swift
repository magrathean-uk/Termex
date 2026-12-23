import SwiftUI
import UIKit
import XCTest
@preconcurrency import SwiftTerm
@testable import TerminalKit
@testable import Termex

/// The registry that Settings, the menu bar and the focused terminal share, and the clear and reset
/// actions that must leave the terminal attached.
@MainActor
final class TerminalCommandsTests: XCTestCase {
    // MARK: Registry

    func testEveryAdvertisedShortcutIsBoundByTheMenuOrEscapeRouting() {
        for command in TerminalCommand.advertised {
            if command.appearsInMenu {
                XCTAssertNotNil(command.shortcut, "\(command) is listed but not bound")
            } else {
                XCTAssertEqual(command, .sendEscape)
            }
        }
    }

    func testNoTwoCommandsShareAShortcut() {
        let labels = TerminalCommand.advertised.compactMap(\.shortcutLabel)
        XCTAssertEqual(labels.count, Set(labels).count, "duplicate shortcut in \(labels)")
    }

    func testAdvertisedListMatchesTheDocumentedShortcuts() {
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: TerminalCommand.advertised.map { ($0, $0.shortcutLabel ?? "") }),
            [
                .sendEscape: "Esc", .reconnect: "Cmd-R", .closeTerminal: "Cmd-W", .search: "Cmd-F",
                .forwards: "Cmd-Shift-F", .exportDiagnostics: "Cmd-Shift-E",
                .clearScreen: "Cmd-K", .clearScrollback: "Cmd-Option-K"
            ]
        )
    }

    func testResetTerminalHasNoShortcutButIsInTheMenu() {
        XCTAssertNil(TerminalCommand.resetTerminal.shortcut)
        XCTAssertTrue(TerminalCommand.menuItems.contains(.resetTerminal))
        XCTAssertFalse(TerminalCommand.advertised.contains(.resetTerminal))
    }

    func testCloseTitleNamesTheScopeAndMissingHandlersDisable() {
        var runs = 0
        let actions = TerminalCommandActions(closeTitle: "Close Pane", handlers: [.clearScreen: { runs += 1 }])
        XCTAssertEqual(actions.title(for: .closeTerminal), "Close Pane")
        XCTAssertTrue(actions.isEnabled(.clearScreen))
        XCTAssertFalse(actions.isEnabled(.reconnect))
        actions.perform(.clearScreen)
        actions.perform(.reconnect)
        XCTAssertEqual(runs, 1)
    }

    func testEscapeGoesToAModalBeforeTheTerminal() {
        XCTAssertEqual(TerminalEscapeRoute.route(modalActive: true), .dismissModal)
        XCTAssertEqual(TerminalEscapeRoute.route(modalActive: false), .passToTerminal)
    }

    // MARK: Final close and keyboard focus

    func testFinalCloseReleasesTheResizeHandler() {
        final class Session {}
        let controller = TerminalController()
        weak var held: Session?
        autoreleasepool {
            let session = Session()
            held = session
            let coordinator = TerminalEmulatorView(
                controller: controller,
                onInput: { _ in },
                onResize: { _, _ in _ = session }
            ).makeCoordinator()
            coordinator.sizeChanged(source: TerminalView(frame: .zero), newCols: 80, newRows: 24)
        }
        XCTAssertNotNil(held, "the resize handler was not kept, so this test proves nothing")

        controller.dispose()

        XCTAssertNil(held)
    }

    func testTouchingAnotherTerminalMovesTheKeyboardFocusFlag() async throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("The app-hosted test did not provide a window scene.")
        }
        let (first, firstView) = makeAttachedController()
        let firstCoordinator = coordinator
        let (second, secondView) = makeAttachedController()
        let originalKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            first.dispose()
            second.dispose()
            window.isHidden = true
            window.rootViewController = nil
            originalKeyWindow?.makeKey()
        }
        for (index, view) in [firstView, secondView].enumerated() {
            view.frame = CGRect(x: 0, y: CGFloat(index) * 200, width: 300, height: 200)
            host.view.addSubview(view)
        }
        first.becomeFirstResponder()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(first.isKeyboardFocused)

        // SwiftTerm's own tap handling calls the view, not the controller.
        XCTAssertTrue(secondView.becomeFirstResponder())
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(second.isKeyboardFocused)
        XCTAssertFalse(first.isKeyboardFocused)
        withExtendedLifetime(firstCoordinator) {}
    }

    // MARK: Clear and reset keep the view

    /// The view's delegate is held weakly, so the test keeps it alive.
    private var coordinator: TerminalEmulatorView.Coordinator?

    private func makeAttachedController() -> (TerminalController, TerminalEmulatorView.UIViewType) {
        let controller = TerminalController()
        let emulator = TerminalEmulatorView(controller: controller, onPaste: { _ in false }, onInput: { _ in }, onResize: { _, _ in })
        let coordinator = emulator.makeCoordinator()
        self.coordinator = coordinator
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
        return (controller, view)
    }

    private func bufferText(_ view: TerminalEmulatorView.UIViewType) -> String {
        String(decoding: view.getTerminal().getBufferAsData(), as: UTF8.self)
    }

    private func fillHistory(_ controller: TerminalController) {
        for index in 0..<100 {
            controller.ingest(Data("row-\(String(format: "%03d", index))\r\n".utf8))
        }
    }

    func testClearScreenKeepsViewAndHistoryAndShowsNextOutput() {
        let (controller, view) = makeAttachedController()
        fillHistory(controller)
        XCTAssertTrue(bufferText(view).contains("row-099"))

        controller.clearScreen()

        XCTAssertTrue(controller.hasAttachedView)
        let text = bufferText(view)
        XCTAssertFalse(text.contains("row-099"), "visible content should be gone")
        XCTAssertTrue(text.contains("row-000"), "history should remain")
        controller.ingest(Data("after-clear".utf8))
        XCTAssertTrue(bufferText(view).contains("after-clear"))
        XCTAssertTrue(controller.transcriptText().contains("row-000"))
    }

    func testClearScrollbackKeepsViewAndScreenAndDropsHistory() {
        let (controller, view) = makeAttachedController()
        fillHistory(controller)

        controller.clearScrollback()

        XCTAssertTrue(controller.hasAttachedView)
        let text = bufferText(view)
        XCTAssertTrue(text.contains("row-099"), "visible content should remain")
        XCTAssertFalse(text.contains("row-000"), "history should be gone")
        XCTAssertEqual(controller.transcriptText(), "")
        controller.ingest(Data("after-clear".utf8))
        XCTAssertTrue(bufferText(view).contains("after-clear"))
        XCTAssertEqual(controller.transcriptText(), "after-clear")
    }

    func testResetTerminalKeepsViewAndShowsNextOutput() {
        let (controller, view) = makeAttachedController()
        fillHistory(controller)

        controller.resetTerminal()

        XCTAssertTrue(controller.hasAttachedView)
        controller.ingest(Data("after-reset".utf8))
        let text = bufferText(view)
        XCTAssertTrue(text.contains("after-reset"))
        XCTAssertFalse(text.contains("row-000"))
        XCTAssertFalse(controller.transcriptText().contains("row-000"))
    }
}
