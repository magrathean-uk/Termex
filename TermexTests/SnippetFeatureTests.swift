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

    func testRunSnippetInAllActivePanesSkipsInactiveSessions() {
        let first = RecordingSnippetTarget(isConnected: true)
        let second = RecordingSnippetTarget(isConnected: false)
        let third = RecordingSnippetTarget(isConnected: true)

        let count = runSnippetInAllActivePanes(
            command: "date",
            targets: [first, second, third],
            insertMode: .send,
            sendMode: .enter
        )

        XCTAssertEqual(count, 2)
        XCTAssertEqual(first.sent, ["date\n"])
        XCTAssertEqual(second.sent, [])
        XCTAssertEqual(third.sent, ["date\n"])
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
