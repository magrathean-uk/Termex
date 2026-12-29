import XCTest
@testable import Termex

/// The terminal's upload route up to the question that `PreTransferWarningSheet` shows, without a picker or a server.
@MainActor
final class TerminalUploadSelectionTests: XCTestCase {
    private final class FakeEngine: UploadEnqueuing {
        let serverID = "server-1"
        let serverName = "Build box"
        private(set) var folders: [String] = []

        func enqueueConfirmedUpload(localFiles: [URL], to remoteDir: String) {
            folders.append(remoteDir)
        }
    }

    /// A question to tmux that the test answers when it wants to.
    private final class Question {
        let task: Task<String?, Never>
        private let answers: AsyncStream<String?>.Continuation

        init() {
            let (stream, answers) = AsyncStream<String?>.makeStream()
            self.answers = answers
            // Detached from cancellation, as an answer that is already on its way.
            let answer = Task.detached { () -> String? in
                for await folder in stream { return folder }
                return nil
            }
            task = Task { await answer.value }
        }

        func answer(_ folder: String?) {
            answers.yield(folder)
        }
    }

    private struct ProviderFailure: LocalizedError {
        var errorDescription: String? { "The provider is offline." }
    }

    private let selection = TerminalUploadSelection()
    private let coordinator = UploadPickerCoordinator(sizeOf: { _ in 1 })
    private let engine = FakeEngine()
    private var errors: [String] = []

    @discardableResult
    private func finish(_ result: Result<[URL], any Error>) -> Task<Void, Never>? {
        selection.finish(
            result,
            engine: { engine },
            destination: { .homeFallback },
            submit: { urls, engine, destination in
                self.coordinator.submit(urls: urls, engine: engine, destination: destination, alwaysConfirm: true)
            },
            fail: { errors.append($0) }
        )
    }

    private func files(_ name: String) -> Result<[URL], any Error> {
        .success([URL(fileURLWithPath: "/tmp/\(name)")])
    }

    private var askedFiles: [String]? {
        coordinator.prompt?.items.map(\.url.lastPathComponent)
    }

    private func assertNothingAsked(line: UInt = #line) {
        XCTAssertNil(coordinator.prompt, line: line)
        XCTAssertEqual(engine.folders, [], line: line)
    }

    func testProviderFailureIsReportedAndRetryWorks() async {
        let first = Question()
        selection.begin(folder: first.task)
        finish(.failure(ProviderFailure()))
        XCTAssertEqual(errors, ["Upload selection failed: The provider is offline."])
        XCTAssertTrue(first.task.isCancelled)
        assertNothingAsked()

        let second = Question()
        selection.begin(folder: second.task)
        let wait = finish(files("retry"))
        second.answer("/srv/retry")
        await wait?.value
        XCTAssertEqual(askedFiles, ["retry"])
        XCTAssertEqual(coordinator.prompt?.destination, .folder("/srv/retry"))
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(engine.folders, [], "nothing is sent before the user confirms")
        coordinator.confirm(dontShowAgain: false)
        XCTAssertEqual(engine.folders, ["/srv/retry"])
    }

    func testCancellationAndAnEmptyResultAreQuietAndEndTheQuestion() {
        let quiet: [Result<[URL], any Error>] = [
            .failure(CocoaError(.userCancelled)), .failure(CancellationError()), .success([]),
        ]
        for result in quiet {
            let question = Question()
            selection.begin(folder: question.task)
            finish(result)
            XCTAssertTrue(question.task.isCancelled)
        }
        XCTAssertEqual(errors, [])
        assertNothingAsked()
    }

    /// Cancel in the picker, and Escape.
    func testAResultAfterThePickerWasDismissedIsIgnored() {
        let question = Question()
        selection.begin(folder: question.task)
        selection.retire()
        XCTAssertTrue(question.task.isCancelled)
        XCTAssertNil(finish(files("late")))
        XCTAssertNil(finish(.failure(ProviderFailure())))
        XCTAssertEqual(errors, [])
        assertNothingAsked()
    }

    func testAnOlderAnswerAfterTheNewerOneChangesNothing() async {
        let (old, new) = (Question(), Question())
        selection.begin(folder: old.task)
        let oldWait = finish(files("old"))
        selection.begin(folder: new.task)
        let newWait = finish(files("new"))

        new.answer("/srv/new")
        await newWait?.value
        let prompt = coordinator.prompt
        XCTAssertEqual(askedFiles, ["new"])
        old.answer("/srv/old")
        await oldWait?.value
        XCTAssertEqual(coordinator.prompt, prompt)
        XCTAssertEqual(engine.folders, [])
    }

    func testAnOlderAnswerBeforeTheNewerOneDoesNotTakeItsPlace() async {
        let (old, new) = (Question(), Question())
        selection.begin(folder: old.task)
        let oldWait = finish(files("old"))
        selection.begin(folder: new.task)

        old.answer("/srv/old")
        await oldWait?.value
        assertNothingAsked()
        let newWait = finish(files("new"))
        new.answer("/srv/new")
        await newWait?.value
        XCTAssertEqual(askedFiles, ["new"])
        XCTAssertEqual(coordinator.prompt?.destination, .folder("/srv/new"))
    }

    /// Back, another session and a disconnect, while the folder is still being looked up.
    func testAnAnswerAfterLeavingTheTerminalAsksNothing() async {
        let question = Question()
        selection.begin(folder: question.task)
        let wait = finish(files("left"))
        selection.retire()
        question.answer("/srv/left")
        await wait?.value
        XCTAssertEqual(errors, [])
        assertNothingAsked()
    }

    func testWithoutTmuxTheUserIsAskedAtOnce() {
        selection.begin(folder: nil)
        XCTAssertNil(finish(files("plain")))
        XCTAssertEqual(askedFiles, ["plain"])
        XCTAssertEqual(coordinator.prompt?.destination, .homeFallback)
        XCTAssertEqual(engine.folders, [])
    }
}
