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
            "ls\n"
        )
        XCTAssertEqual(
            snippetPayload(command: "printf hi", insertMode: .send, sendMode: .controlM),
            "printf hi\r"
        )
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
