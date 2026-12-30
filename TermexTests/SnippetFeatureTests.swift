import TerminalKit
import XCTest
@testable import Termex

final class SnippetFeatureTests: XCTestCase {
    func testDuplicateSnippetPreservesCommandAndAppendsCopyName() {
        let original = Snippet(name: "Deploy", command: "git push && ./deploy.sh")
        original.insertMode = .send
        original.sendMode = .enter
        original.sortOrder = 7

        let duplicate = makeSnippetDuplicate(from: original)

        XCTAssertEqual(duplicate.name, "Deploy Copy")
        XCTAssertEqual(duplicate.command, original.command)
        XCTAssertEqual(duplicate.insertMode, .send)
        XCTAssertEqual(duplicate.sendMode, .enter)
        XCTAssertEqual(duplicate.sortOrder, 8)
        XCTAssertNotEqual(duplicate.id, original.id)
    }

    func testDuplicateUntitledSnippetKeepsEmptyName() {
        let original = Snippet(name: "", command: "uptime")

        let duplicate = makeSnippetDuplicate(from: original)

        XCTAssertEqual(duplicate.name, "")
        XCTAssertEqual(duplicate.command, "uptime")
    }

    func testSnippetPayloadHonorsInsertAndSendModes() {
        XCTAssertEqual(
            snippetPayload(command: "ls", insertMode: .insert, sendMode: .none),
            "ls"
        )
        XCTAssertEqual(
            snippetPayload(command: "ls", insertMode: .send, sendMode: .enter),
            "ls\r",
            "Enter is the carriage return the Return key sends"
        )
        XCTAssertEqual(
            snippetPayload(command: "printf hi", insertMode: .send, sendMode: .controlM),
            "printf hi\r"
        )
    }

    func testTypedSnippetWithALineBreakGoesInsideAPasteBracket() {
        let typedModes: [(SnippetInsertMode, SnippetSendMode)] = [(.insert, .enter), (.send, .none)]
        for (insertMode, sendMode) in typedModes {
            let payload = snippetPayload(command: "one\r\ntwo", insertMode: insertMode, sendMode: sendMode)
            XCTAssertEqual(
                snippetBytes(for: payload, bracketedPaste: true),
                BracketedPaste.startSequence + Array("one\rtwo".utf8) + BracketedPaste.endSequence
            )
            XCTAssertEqual(snippetBytes(for: payload, bracketedPaste: false), Array("one\rtwo".utf8))
        }
    }

    func testSnippetWithoutALineBreakOrWithEnterIsSentAsItIs() {
        XCTAssertEqual(snippetBytes(for: "ls", bracketedPaste: true), Array("ls".utf8))
        let run = snippetPayload(command: "one\ntwo", insertMode: .send, sendMode: .enter)
        XCTAssertEqual(snippetBytes(for: run, bracketedPaste: true), Array("one\ntwo\r".utf8))
    }

    func testTypedLinesAskFirstOnlyWhereTheyWouldRun() {
        func runs(
            _ command: String, _ insert: SnippetInsertMode = .insert, _ send: SnippetSendMode = .enter,
            bracketedPaste: Bool = false, forceLineMode: Bool = false
        ) -> Bool {
            typedSnippetRunsLines(
                command: command, insertMode: insert, sendMode: send,
                bracketedPaste: bracketedPaste, forceLineMode: forceLineMode
            )
        }
        XCTAssertTrue(runs("one\ntwo"))
        XCTAssertTrue(runs("one\r\n"))
        XCTAssertTrue(runs("one\ntwo", .send, .none))
        XCTAssertFalse(runs("one"))
        XCTAssertFalse(runs("one\ntwo", .send, .enter), "the user chose to run it")
        XCTAssertFalse(runs("one\ntwo", bracketedPaste: true))
        XCTAssertFalse(runs("one\ntwo", forceLineMode: true))
    }

    func testPreviewShowsControlCharacters() {
        XCTAssertEqual(snippetVisibleText("a\u{03}b\u{202E}c\td\n"), "a\u{FFFD}b\u{FFFD}c\td\n")
    }

    func testTypedSnippetCarriesNoControlCharacters() {
        XCTAssertEqual(
            snippetPayload(command: "a\u{03}b\u{1B}[Ac\td\r", insertMode: .insert, sendMode: .enter),
            "abc\td\n"
        )
    }

    func testPasteOrTypedSnippetClearsTheNotSentHintOfAKeptLine() {
        let settings = TerminalRuntimeSettings(forceLineMode: true)
        var kept = TerminalInputModifierState()
        _ = TerminalInputRouter.applyTypedInput(Array("ls".utf8)[...], state: &kept, settings: settings)
        _ = TerminalInputRouter.applyTypedInput([0x0D], state: &kept, settings: settings, canSubmit: false)
        XCTAssertTrue(kept.keptLineWhileDisconnected)

        var pasted = kept
        let pasteOutput = TerminalInputRouter.applyPaste(
            TerminalPaste(text: " -la", bracketed: false), state: &pasted, settings: settings
        )
        var typed = kept
        let snippetOutput = TerminalInputRouter.applySnippet(
            " -la", bracketedPaste: false, state: &typed, settings: settings
        )
        XCTAssertTrue(pasteOutput.isEmpty)
        XCTAssertTrue(snippetOutput.isEmpty)

        var typedBracketed = typed
        let sentBracketed = TerminalInputRouter.applyTypedInput(
            [0x0D], state: &typedBracketed, settings: settings, bracketedPaste: true
        )
        XCTAssertEqual(Array(sentBracketed), Array("ls -la\r".utf8))

        for var state in [pasted, typed] {
            XCTAssertFalse(state.keptLineWhileDisconnected)
            XCTAssertTrue(state.isHoldingLine)
            let sent = TerminalInputRouter.applyTypedInput([0x0D], state: &state, settings: settings)
            XCTAssertEqual(Array(sent), Array("ls -la\r".utf8))
        }
    }

    func testReorderSnippetsRenumbersSortOrder() {
        let first = Snippet(name: "First", command: "1", sortOrder: 0)
        let second = Snippet(name: "Second", command: "2", sortOrder: 1)
        let third = Snippet(name: "Third", command: "3", sortOrder: 2)

        let ordered = reorderedSnippets([first, second, third], from: IndexSet(integer: 2), to: 0)

        XCTAssertEqual(ordered.map(\.name), ["Third", "First", "Second"])
        XCTAssertEqual(ordered.map(\.sortOrder), [0, 1, 2])
    }

    private func delivery(_ label: String, _ target: RecordingSnippetTarget, id: UUID = UUID()) -> SnippetDeliveryTarget {
        SnippetDeliveryTarget(id: id, label: label, target: target)
    }

    func testDeliverySkipsDisconnectedTargetsAndReportsCounts() {
        let first = RecordingSnippetTarget(isConnected: true)
        let second = RecordingSnippetTarget(isConnected: false)
        let third = RecordingSnippetTarget(isConnected: true)

        let report = deliverSnippetPayload(
            "date\n",
            to: [delivery("A", first), delivery("B", second), delivery("C", third)]
        )

        XCTAssertEqual(report.sentCount, 2)
        XCTAssertEqual(report.skippedCount, 1)
        XCTAssertEqual(report.skippedLabels, ["B"])
        XCTAssertFalse(report.isComplete)
        XCTAssertEqual(first.sent, ["date\n"])
        XCTAssertEqual(second.sent, [])
        XCTAssertEqual(third.sent, ["date\n"])
        XCTAssertTrue(report.summary.contains("Sent to 2"))
        XCTAssertTrue(report.summary.contains("Skipped 1"))
    }

    func testDeliveryWithNoConnectedTargetExplainsWhy() {
        let target = RecordingSnippetTarget(isConnected: false)
        let report = deliverSnippetPayload("ls", to: [delivery("A", target)])

        XCTAssertEqual(report.sentCount, 0)
        XCTAssertTrue(report.summary.contains("Nothing was sent"))
        XCTAssertTrue(report.summary.contains("A"))
        XCTAssertEqual(target.sent, [])
        XCTAssertTrue(deliverSnippetPayload("ls", to: []).summary.contains("no session"))
    }

    func testDeliveryDoesNotSendTwiceToDuplicateIDs() {
        let id = UUID()
        let target = RecordingSnippetTarget(isConnected: true)
        let report = deliverSnippetPayload("ls", to: [delivery("A", target, id: id), delivery("A", target, id: id)])

        XCTAssertEqual(report.sentCount, 1)
        XCTAssertEqual(target.sent, ["ls"])
    }

    func testFocusedPaneScopeTargetsOnlyThatPane() {
        let a = SnippetRecipient(id: UUID(), label: "A")
        let b = SnippetRecipient(id: UUID(), label: "B")

        XCTAssertEqual(snippetRecipientIDs(for: .pane(b.id), in: [a, b]), [b.id])
        XCTAssertEqual(snippetRecipientIDs(for: .allConnected, in: [a, b]), [a.id, b.id])
    }

    func testActionLabelFollowsEnter() {
        XCTAssertEqual(snippetActionLabel(insertMode: .insert, sendMode: .enter), "Insert")
        XCTAssertEqual(snippetActionLabel(insertMode: .send, sendMode: .none), "Insert")
        XCTAssertEqual(snippetActionLabel(insertMode: .send, sendMode: .enter), "Run")
        XCTAssertEqual(snippetActionLabel(insertMode: .send, sendMode: .controlM), "Run")
        XCTAssertFalse(snippetSendsEnter(insertMode: .insert, sendMode: .controlM))
    }

    func testPlaceholderValuesWithLineBreaksAreFlagged() {
        let flagged = SnippetPlaceholders.namesWithLineBreaks(
            in: ["a": "ok", "b": "x\ny", "c": "p\rq"]
        )
        XCTAssertEqual(flagged, ["b", "c"])
        XCTAssertTrue(SnippetPlaceholders.namesWithLineBreaks(in: ["a": "fine"]).isEmpty)
    }
}

private final class RecordingSnippetTarget: SnippetDispatchTarget {
    var isConnected: Bool
    var sent: [String] = []

    init(isConnected: Bool) {
        self.isConnected = isConnected
    }

    func sendSnippetPayload(_ payload: String) {
        sent.append(payload)
    }
}
