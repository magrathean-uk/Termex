import Foundation
@preconcurrency import SwiftTerm
@testable import TerminalKit
import UIKit
import XCTest

/// A remote program's clipboard request (OSC 52), from the terminal output to the pasteboard and back out as
/// an event for the app. Each test uses its own private pasteboard.
@MainActor
final class TerminalClipboardWriteTests: XCTestCase {
    private var pasteboardNames: [UIPasteboard.Name] = []
    /// A display link keeps each view alive until its controller is disposed of.
    private var controllers: [TerminalController] = []

    override func tearDown() async throws {
        for name in pasteboardNames { UIPasteboard.remove(withName: name) }
        pasteboardNames = []
        controllers.forEach { $0.dispose() }
        controllers = []
    }

    private final class Events {
        var received: [TerminalClipboardEvent] = []
    }

    @MainActor
    private struct Harness {
        let controller = TerminalController()
        let events = Events()
        let board: UIPasteboard
    }

    private func makeHarness() throws -> Harness {
        let name = UIPasteboard.Name("termex-tests-\(UUID().uuidString)")
        pasteboardNames.append(name)
        let harness = Harness(board: try XCTUnwrap(UIPasteboard(name: name, create: true)))
        harness.board.string = "kept"
        harness.controller.clipboard = harness.board
        return harness
    }

    /// The returned coordinator must be kept: the view holds its delegate weakly.
    private func attachView(
        to harness: Harness, reportsEvents: Bool = true, allowed: Bool = true
    ) -> (view: TerminalEmulatorView.UIViewType, coordinator: TerminalEmulatorView.Coordinator) {
        let events = harness.events
        let report: (TerminalClipboardEvent) -> Void = { events.received.append($0) }
        let emulator = TerminalEmulatorView(
            controller: harness.controller,
            allowClipboardWriting: allowed,
            onClipboardEvent: reportsEvents ? report : nil,
            onInput: { _ in },
            onResize: { _, _ in }
        )
        let coordinator = emulator.makeCoordinator()
        controllers.append(harness.controller)
        let view = harness.controller.makeOrReuseView(
            delegate: coordinator,
            fontName: "Menlo",
            fontSize: 14,
            foregroundColor: .green,
            backgroundColor: .black,
            rendererBackend: .swiftTerm,
            allowMouseReporting: true,
            optionAsMetaKey: true,
            allowClipboardWriting: allowed
        )
        return (view, coordinator)
    }

    private func request(_ text: String) -> Data {
        Data("\u{1B}]52;c;\(Data(text.utf8).base64EncodedString())\u{07}".utf8)
    }

    func testWriteIsReportedAndCanBeRemoved() throws {
        let harness = try makeHarness()
        let attachment = attachView(to: harness)
        harness.controller.feed(request("from the server"))
        withExtendedLifetime(attachment) {}

        XCTAssertEqual(harness.board.string, "from the server")
        guard case .wrote(let write) = harness.events.received.first else { return XCTFail("the write was silent") }
        XCTAssertEqual(write.text, "from the server")

        harness.controller.removeFromClipboard(write)
        XCTAssertFalse(harness.board.hasStrings)

        // Something copied since is the user's own and stays.
        harness.board.string = "mine"
        harness.controller.removeFromClipboard(write)
        XCTAssertEqual(harness.board.string, "mine")
    }

    func testNothingIsWrittenWithoutSomeoneToTellTheUser() throws {
        let harness = try makeHarness()
        let attachment = attachView(to: harness, reportsEvents: false)
        harness.controller.feed(request("silent"))
        withExtendedLifetime(attachment) {}
        XCTAssertEqual(harness.board.string, "kept")
    }

    func testNothingIsWrittenWhenSwitchedOff() throws {
        let harness = try makeHarness()
        let attachment = attachView(to: harness, allowed: false)
        harness.controller.feed(request("not allowed"))
        withExtendedLifetime(attachment) {}
        XCTAssertEqual(harness.board.string, "kept")
        XCTAssertTrue(harness.events.received.isEmpty)
    }

    func testHiddenTerminalCannotWrite() throws {
        let harness = try makeHarness()
        let attachment = attachView(to: harness)
        harness.controller.setSurfacePresented(false)
        harness.controller.feed(request("hidden"))
        withExtendedLifetime(attachment) {}
        XCTAssertEqual(harness.board.string, "kept")
        XCTAssertTrue(harness.events.received.isEmpty)
    }

    func testReplayedOutputIsNotANewRequest() throws {
        let harness = try makeHarness()
        harness.controller.feed(Data("before".utf8))
        harness.controller.feed(request("old"))
        harness.controller.feed(Data("after".utf8))
        let attachment = attachView(to: harness)
        defer { withExtendedLifetime(attachment) {} }

        let buffer = attachment.view.getTerminal().getBufferAsData()
        XCTAssertTrue(String(decoding: buffer, as: UTF8.self).contains("beforeafter"))
        XCTAssertEqual(harness.board.string, "kept")
        XCTAssertTrue(harness.events.received.isEmpty)

        harness.controller.feed(request("fresh"))
        XCTAssertEqual(harness.board.string, "fresh")
        XCTAssertEqual(harness.events.received.count, 1)
        guard case .wrote(let write) = harness.events.received.first else {
            return XCTFail("The attached terminal did not report the new write")
        }
        XCTAssertEqual(write.text, "fresh")
    }
}
