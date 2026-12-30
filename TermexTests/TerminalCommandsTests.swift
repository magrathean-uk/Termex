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

    func testAdvertisedListMatchesTheDocumentedShortcuts() {
        for command in TerminalCommand.advertised {
            XCTAssertEqual(TerminalCommand.menuItems.contains(command), command.appearsInMenu, "\(command)")
            if command.appearsInMenu {
                XCTAssertNotNil(command.shortcut, "\(command) is listed but not bound")
            } else {
                XCTAssertEqual(command, .sendEscape)
            }
        }
        XCTAssertNil(TerminalCommand.resetTerminal.shortcut)
        XCTAssertTrue(TerminalCommand.menuItems.contains(.resetTerminal))
        XCTAssertFalse(TerminalCommand.advertised.contains(.resetTerminal))
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: TerminalCommand.advertised.map { ($0, $0.shortcutLabel ?? "") }),
            [
                .sendEscape: "Esc", .reconnect: "Cmd-R", .closeTerminal: "Cmd-W", .search: "Cmd-F",
                .forwards: "Cmd-Shift-F", .exportDiagnostics: "Cmd-Shift-E",
                .clearScreen: "Cmd-K", .clearScrollback: "Cmd-Option-K",
                .previousSession: "Cmd-Shift-[", .nextSession: "Cmd-Shift-]"
            ]
        )
    }

    func testCloseTitleNamesTheScopeAndMissingHandlersDisable() {
        let detail = TerminalCommand.closeTerminal.settingsDetail
        XCTAssertTrue(detail.contains("Disconnect and Close Pane"), detail)
        XCTAssertTrue(detail.contains("Leave Terminal in full screen (the session keeps running)"), detail)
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

    func testNothingIsOfferedBehindAPromptOrAppLock() {
        func offered(isBlocked: Bool, isLocked: Bool) -> TerminalCommandActions {
            .offered(closeTitle: "Close Pane", isBlocked: isBlocked, isLocked: isLocked) { [.clearScrollback: {}] }
        }
        XCTAssertTrue(offered(isBlocked: false, isLocked: false).isEnabled(.clearScrollback))
        XCTAssertFalse(offered(isBlocked: true, isLocked: false).isEnabled(.clearScrollback))
        XCTAssertFalse(offered(isBlocked: false, isLocked: true).isEnabled(.clearScrollback))
    }

    func testEverySessionPromptCountsAndCloses() {
        let viewModel = TerminalSessionViewModel(
            server: ServerProfile(name: "Test", hostname: "example.com", username: "root")
        )
        XCTAssertFalse(viewModel.hasOpenPrompt)
        XCTAssertFalse(viewModel.dismissOpenPrompt())

        let prompts: [(TerminalSessionViewModel) -> Void] = [
            { $0.connectionError = CocoaError(.fileNoSuchFile) },
            { $0.errorMessage = "No connection" },
            { $0.passphrasePrompt = PassphrasePrompt(keychainID: "key", message: "Enter the passphrase") }
        ]
        for (index, present) in prompts.enumerated() {
            present(viewModel)
            XCTAssertTrue(viewModel.hasOpenPrompt, "prompt \(index)")
            XCTAssertTrue(viewModel.dismissOpenPrompt())
            XCTAssertFalse(viewModel.hasOpenPrompt, "prompt \(index)")
        }
    }

    func testPreviousAndNextSessionGoRound() {
        let (a, b, c) = (UUID(), UUID(), UUID())
        XCTAssertEqual(TerminalSessionOrder.neighbour(of: a, in: [a, b, c], step: 1), b)
        XCTAssertEqual(TerminalSessionOrder.neighbour(of: c, in: [a, b, c], step: 1), a)
        XCTAssertEqual(TerminalSessionOrder.neighbour(of: a, in: [a, b, c], step: -1), c)
        XCTAssertNil(TerminalSessionOrder.neighbour(of: a, in: [a], step: 1))
        XCTAssertNil(TerminalSessionOrder.neighbour(of: a, in: [b, c], step: 1))
    }

    // MARK: Text of a marked link

    func testVisibleTextOfAMarkedLinkIsWhatTheScreenShows() {
        let (controller, _) = makeAttachedController()
        let address = "https://example.net/a;b"
        controller.ingest(Data("see \u{1B}]8;;\(address)\u{1B}\\example.com\u{1B}]8;;\u{1B}\\ now".utf8))

        XCTAssertEqual(controller.visibleText(ofLink: address), "example.com")
        // SwiftTerm hands over such an address only up to its semicolon.
        XCTAssertEqual(controller.visibleText(ofLink: "https://example.net/a"), "example.com")
        XCTAssertNil(controller.visibleText(ofLink: "https://example.org"))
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
            let view = TerminalView(frame: .zero)
            defer { view.updateUiClosed() }
            coordinator.sizeChanged(source: view, newCols: 80, newRows: 24)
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
    /// A display link keeps each view alive until its controller is disposed of. A second time does nothing.
    private var controllers: [TerminalController] = []

    override func tearDown() async throws {
        controllers.forEach { $0.dispose() }
        controllers = []
    }

    private func makeAttachedController(
        _ controller: TerminalController = TerminalController()
    ) -> (TerminalController, TerminalEmulatorView.UIViewType) {
        controllers.append(controller)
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

    func testIngestPassesBytesThroughExistingFeedPath() {
        let controller = TerminalController()
        controller.ingest(Data("hello\n".utf8))
        XCTAssertNil(controller.remoteCWD)
        XCTAssertEqual(controller.transcriptText(), "hello\n")
    }

    /// A view that is made later gets the transcript, so that must hold what still counts, in order: a clear
    /// that is missing or comes late shows old text again, or hides new output.
    func testNewViewReplaysClearAndResetInTheOrderTheyHappened() {
        let actions: [(name: String, run: (TerminalController) -> Void, transcript: String)] = [
            ("clear screen", { $0.clearScreen() }, "old-1\r\nold-2\r\n\u{1B}[2J\u{1B}[Hnew-1\r\nnew-2"),
            ("clear scrollback", { $0.clearScrollback() }, "new-1\r\nnew-2"),
            ("reset", { $0.resetTerminal() }, "\u{1B}cnew-1\r\nnew-2")
        ]
        for action in actions {
            let controller = TerminalController()
            defer { controller.dispose() }
            for chunk in ["old-1\r\n", "old-2\r\n"] { controller.ingest(Data(chunk.utf8)) }
            XCTAssertEqual(controller.transcriptText(), "old-1\r\nold-2\r\n", action.name)
            XCTAssertNil(controller.remoteCWD, action.name)
            action.run(controller)
            for chunk in ["new-1\r\n", "new-2"] { controller.ingest(Data(chunk.utf8)) }
            XCTAssertEqual(controller.transcriptText(), action.transcript, action.name)

            let (_, view) = makeAttachedController(controller)
            let lines = bufferText(view).split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces.union(.controlCharacters)) }
                .filter { !$0.isEmpty }
            XCTAssertEqual(lines, ["new-1", "new-2"], action.name)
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
