import XCTest
@testable import Termex

@MainActor
final class SnippetCommandDraftTests: XCTestCase {
    func testAnswerReplacesAnUnchangedCommand() async {
        let model = DelayedModel()
        let draft = SnippetCommandDraft(command: "old", generator: model.generate)

        draft.generate(from: "  list files\n")
        await model.waitForRequests(1)
        XCTAssertTrue(draft.isGenerating)
        XCTAssertEqual(model.requests, ["list files"])

        await model.finish(0, with: .success("ls"))
        XCTAssertEqual(draft.command, "ls")
        XCTAssertFalse(draft.isGenerating)
        XCTAssertNil(draft.generationError)
    }

    func testAnEditWhileWaitingIsKept() async {
        let model = DelayedModel()
        let draft = SnippetCommandDraft(command: "old", generator: model.generate)

        draft.generate(from: "list files")
        await model.waitForRequests(1)
        draft.command = "typed"
        XCTAssertFalse(draft.isGenerating)

        await model.finish(0, with: .success("ls"))
        XCTAssertEqual(draft.command, "typed")
        XCTAssertTrue(model.wasCancelled(0))
    }

    func testAnEditThatRestoresTheOldTextStillCounts() async {
        let model = DelayedModel()
        let draft = SnippetCommandDraft(command: "old", generator: model.generate)

        draft.generate(from: "list files")
        await model.waitForRequests(1)
        draft.command = "typed"
        draft.command = "old"

        await model.finish(0, with: .success("ls"))
        XCTAssertEqual(draft.command, "old")
    }

    func testWritingTheSameTextDoesNotEndTheRequest() async {
        let model = DelayedModel()
        let draft = SnippetCommandDraft(command: "old", generator: model.generate)

        draft.generate(from: "list files")
        await model.waitForRequests(1)
        draft.command = "old"
        XCTAssertTrue(draft.isGenerating)

        await model.finish(0, with: .success("ls"))
        XCTAssertEqual(draft.command, "ls")
    }

    /// The editor calls `cancelGeneration` when it saves and when it closes.
    func testSavingOrClosingEndsTheRequest() async {
        for answer: Result<String, any Error> in [.success("ls"), .failure(ModelError())] {
            let model = DelayedModel()
            let draft = SnippetCommandDraft(command: "old", generator: model.generate)

            draft.generate(from: "list files")
            await model.waitForRequests(1)
            draft.cancelGeneration()
            XCTAssertFalse(draft.isGenerating)

            await model.finish(0, with: answer)
            XCTAssertTrue(model.wasCancelled(0))
            XCTAssertEqual(draft.command, "old")
            XCTAssertNil(draft.generationError)
        }
    }

    func testAFailureKeepsTheCommandAndARetryClearsIt() async {
        let model = DelayedModel()
        let draft = SnippetCommandDraft(command: "old", generator: model.generate)

        draft.generate(from: "list files")
        await model.waitForRequests(1)
        await model.finish(0, with: .failure(ModelError()))
        XCTAssertEqual(draft.command, "old")
        XCTAssertNotNil(draft.generationError)
        XCTAssertFalse(draft.isGenerating)

        draft.generate(from: "list files")
        await model.waitForRequests(2)
        XCTAssertNil(draft.generationError)
        XCTAssertTrue(draft.isGenerating)
        await model.finish(1, with: .success("ls"))
        XCTAssertEqual(draft.command, "ls")
        XCTAssertFalse(draft.isGenerating)
    }

    func testALateAnswerDoesNotTouchTheRequestThatReplacedIt() async {
        for late: Result<String, any Error> in [.success("late"), .failure(ModelError())] {
            let model = DelayedModel()
            let draft = SnippetCommandDraft(command: "old", generator: model.generate)

            draft.generate(from: "first")
            await model.waitForRequests(1)
            draft.command = "typed"
            draft.generate(from: "second")
            await model.waitForRequests(2)

            await model.finish(0, with: late)
            XCTAssertEqual(draft.command, "typed")
            XCTAssertTrue(draft.isGenerating)
            XCTAssertNil(draft.generationError)

            await model.finish(1, with: .success("new"))
            XCTAssertEqual(draft.command, "new")
            XCTAssertFalse(draft.isGenerating)
        }
    }

    func testABlankDescriptionStartsNothing() {
        let model = DelayedModel()
        let draft = SnippetCommandDraft(command: "old", generator: model.generate)

        draft.generate(from: " \n")
        XCTAssertFalse(draft.isGenerating)
        XCTAssertTrue(model.requests.isEmpty)
    }
}

private struct ModelError: Error {}

/// Answers only when the test says so, and goes on after a cancellation like a slow model.
@MainActor
private final class DelayedModel {
    private(set) var requests: [String] = []
    private var waiting: [Int: CheckedContinuation<Result<String, any Error>, Never>] = [:]
    private var cancelled: [Int: Bool] = [:]

    func generate(_ request: String) async throws -> String {
        let index = requests.count
        requests.append(request)
        let result = await withCheckedContinuation { waiting[index] = $0 }
        cancelled[index] = Task.isCancelled
        return try result.get()
    }

    func waitForRequests(_ count: Int) async {
        while requests.count < count { await Task.yield() }
    }

    /// Returns once the request has handed its answer on.
    func finish(_ index: Int, with result: Result<String, any Error>) async {
        waiting.removeValue(forKey: index)?.resume(returning: result)
        while cancelled[index] == nil { await Task.yield() }
        for _ in 0..<10 { await Task.yield() }
    }

    func wasCancelled(_ index: Int) -> Bool { cancelled[index] == true }
}
