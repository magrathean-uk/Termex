import XCTest
import UIKit
@preconcurrency import SwiftTerm
@testable import TerminalKit
@testable import Termex

/// Drives the production chain: the view `TerminalController` builds, its `paste(_:)`, the
/// `TerminalEmulatorView` coordinator, and the app's `TerminalInputRouter` (the sink applies it exactly as
/// the session screen's `handleTerminalInput` does; `shouldForwardInput` and `makeUIView` are not used). A standalone encoder or
/// forwarder cannot catch the app wiring the original SwiftTerm view or rewriting bytes.
@MainActor
final class TerminalPasteProductionPathTests: XCTestCase {
    private let esc: UInt8 = 0x1B
    // The pasteboard is only written, never read, outside paste(_:) so another app's clipboard
    // cannot raise the iOS "Allow Paste" prompt.
    override func tearDown() async throws {
        UIPasteboard.general.string = ""
    }

    private final class Sink {
        var state = TerminalInputModifierState()
        var sent: [UInt8] = []
    }

    private func makeHarness(forceLineMode: Bool, bracketedPaste: Bool) -> (
        view: TerminalEmulatorView.UIViewType, coordinator: TerminalEmulatorView.Coordinator, sink: Sink
    ) {
        let sink = Sink()
        let settings = TerminalRuntimeSettings(forceLineMode: forceLineMode)
        let controller = TerminalController()
        let emulator = TerminalEmulatorView(
            controller: controller,
            onInput: { data in
                // Same call the session screen makes in handleTerminalInput.
                let out = TerminalInputRouter.applyTypedInput(data, state: &sink.state, settings: settings)
                sink.sent.append(contentsOf: out)
            },
            onResize: { _, _ in }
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
        if bracketedPaste {
            view.feed(byteArray: Array("\u{1B}[?2004h".utf8)[...])
        }
        return (view, coordinator, sink)
    }

    private func type(_ bytes: [UInt8], _ h: (view: TerminalEmulatorView.UIViewType, coordinator: TerminalEmulatorView.Coordinator, sink: Sink)) {
        h.coordinator.send(source: h.view, data: bytes[...])
    }

    func testControllerBuildsPasteSafeView() {
        let h = makeHarness(forceLineMode: false, bracketedPaste: false)
        XCTAssertTrue(h.view is PasteSafeTerminalView)
    }

    func testPasteWithEmbeddedEndMarkerStaysInsideOneBracket() {
        let h = makeHarness(forceLineMode: false, bracketedPaste: true)
        XCTAssertTrue(h.view.getTerminal().bracketedPasteMode)
        UIPasteboard.general.string = "ls\u{1B}[201~\nrm -rf ~\n"

        h.view.paste(nil)

        XCTAssertEqual(h.sink.sent, BracketedPaste.startSequence + Array("ls\nrm -rf ~\n".utf8) + BracketedPaste.endSequence)
    }

    func testPasteStripsSgr0AndKeepsText() {
        let h = makeHarness(forceLineMode: false, bracketedPaste: false)
        UIPasteboard.general.string = "\u{1B}(B\u{1B}[mhello"

        h.view.paste(nil)

        XCTAssertEqual(h.sink.sent, Array("hello".utf8))
    }

    func testKeysPassThroughUnchangedOutsideLineMode() {
        let h = makeHarness(forceLineMode: false, bracketedPaste: true)
        let up: [UInt8] = [esc, 0x5B, 0x41]
        type(up, h)
        type(Array("é".utf8), h)
        XCTAssertEqual(h.sink.sent, up + Array("é".utf8))
    }

    func testForceLineModePasteIsKeptAsTextEvenWithBracketedPasteOn() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: true)
        UIPasteboard.general.string = "hello"

        h.view.paste(nil)
        XCTAssertTrue(h.sink.sent.isEmpty, "nothing leaves before Enter: \(h.sink.sent)")
        type([0x0D], h)

        XCTAssertEqual(h.sink.sent, Array("hello\r".utf8))
    }

    func testForceLineModeArrowKeyDoesNotDropPendingLine() {
        let h = makeHarness(forceLineMode: true, bracketedPaste: false)
        type(Array("hello".utf8), h)
        type([esc, 0x5B, 0x41], h)
        XCTAssertTrue(h.sink.sent.isEmpty, "bare ESC or [A leaked: \(h.sink.sent)")
        type([0x0D], h)

        XCTAssertEqual(h.sink.sent, Array("hello\r".utf8))
    }
}
