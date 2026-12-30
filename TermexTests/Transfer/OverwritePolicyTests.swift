import XCTest
@testable import Termex

@MainActor
final class OverwritePolicyTests: XCTestCase {
    func testOverwriteWithoutApplyToAllReprompts() async {
        let policy = OverwritePolicy()
        let batchID = UUID()
        var asked: [String] = []
        policy.uiPresenter = { path, _, _ in
            asked.append(path)
            return path == "/a" ? .overwrite(applyToAll: false) : .cancel
        }

        let first = await policy.resolve(path: "/a", batchID: batchID, batchSize: 3)
        let second = await policy.resolve(path: "/b", batchID: batchID, batchSize: 3)

        XCTAssertEqual(first, .overwrite)
        XCTAssertEqual(second, .cancel)
        XCTAssertEqual(asked, ["/a", "/b"])
    }

    func testApplyToAllPersistsForBatchOnly() async {
        let policy = OverwritePolicy()
        let batchID = UUID()
        var calls = 0
        policy.uiPresenter = { _, _, _ in
            calls += 1
            return .rename(applyToAll: true)
        }

        let first = await policy.resolve(path: "/a", batchID: batchID, batchSize: 3)
        policy.uiPresenter = { _, _, _ in
            calls += 1
            return .overwrite(applyToAll: true)
        }
        let second = await policy.resolve(path: "/b", batchID: batchID, batchSize: 3)
        let third = await policy.resolve(path: "/c", batchID: UUID(), batchSize: 3)
        policy.uiPresenter = { _, _, _ in
            calls += 1
            return .cancel
        }
        let fourth = await policy.resolve(path: "/d", batchID: batchID, batchSize: 3)
        let fifth = await policy.resolve(path: "/e", batchID: UUID(), batchSize: 3)

        XCTAssertEqual(first, .rename)
        XCTAssertEqual(second, .rename)
        XCTAssertEqual(third, .overwrite)
        XCTAssertEqual(fourth, .rename)
        XCTAssertEqual(fifth, .cancel)
        XCTAssertEqual(calls, 3)
    }

    func testApplyToAllSurvivesAChoiceInAnotherBatch() async {
        let policy = OverwritePolicy()
        let batchID = UUID()
        policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: true) }
        _ = await policy.resolve(path: "/a", batchID: batchID, batchSize: 2)
        policy.uiPresenter = { _, _, _ in .rename(applyToAll: true) }
        _ = await policy.resolve(path: "/other", batchID: UUID(), batchSize: 2)
        policy.uiPresenter = { _, _, _ in .cancel }

        let decision = await policy.resolve(path: "/b", batchID: batchID, batchSize: 2)

        XCTAssertEqual(decision, .overwrite)
    }

    func testRenameForAllIsNotReusedWhenTheTargetCanBeOwnWork() async {
        let policy = OverwritePolicy()
        let batchID = UUID()
        policy.uiPresenter = { _, _, _ in .rename(applyToAll: true) }
        _ = await policy.resolve(path: "/a", batchID: batchID, batchSize: 2)
        var asked: [String] = []
        policy.uiPresenter = { path, _, _ in
            asked.append(path)
            return .overwrite(applyToAll: false)
        }

        let decision = await policy.resolve(path: "/a", batchID: batchID, batchSize: 2, reusesStickyRename: false)

        XCTAssertEqual(decision, .overwrite)
        XCTAssertEqual(asked, ["/a"])
    }

    func testSkipAllIsRememberedForTheBatchButNotForARetry() async {
        let policy = OverwritePolicy()
        let batchID = UUID()
        var calls = 0
        policy.uiPresenter = { _, _, _ in
            calls += 1
            return .skipAll
        }
        let first = await policy.resolve(path: "/a", batchID: batchID, batchSize: 3)
        let second = await policy.resolve(path: "/b", batchID: batchID, batchSize: 3)
        XCTAssertEqual([first, second], [.cancel, .cancel])
        XCTAssertEqual(calls, 1)

        policy.uiPresenter = { _, _, _ in .overwrite(applyToAll: false) }
        let retried = await policy.resolve(
            path: "/a", batchID: batchID, batchSize: 3, questionsBeforeRetry: policy.questionCount
        )
        XCTAssertEqual(retried, .overwrite)
    }

    func testReplaceAllIsRememberedForTheBatchButNotForARetry() async {
        let policy = OverwritePolicy()
        let batchID = UUID()
        var asked: [String] = []
        policy.uiPresenter = { path, _, _ in
            asked.append(path)
            return .overwrite(applyToAll: true)
        }
        _ = await policy.resolve(path: "/a", batchID: batchID, batchSize: 3)
        let beforeRetry = policy.questionCount

        policy.uiPresenter = { path, _, _ in
            asked.append(path)
            return .cancel
        }
        let retried = await policy.resolve(
            path: "/a", batchID: batchID, batchSize: 3, reusesStickyRename: false, questionsBeforeRetry: beforeRetry
        )
        let pending = await policy.resolve(path: "/b", batchID: batchID, batchSize: 3)

        XCTAssertEqual(retried, .cancel)
        XCTAssertEqual(pending, .overwrite, "the choice still holds for the rest of the batch")
        XCTAssertEqual(asked, ["/a", "/a"])
    }

    func testAChoiceForAllMadeAfterTheRetryAppliesToEveryRetriedTransfer() async {
        let policy = OverwritePolicy()
        let batchID = UUID()
        var asked: [String] = []
        policy.uiPresenter = { path, _, _ in
            asked.append(path)
            return .overwrite(applyToAll: true)
        }
        _ = await policy.resolve(path: "/a", batchID: batchID, batchSize: 2)
        let beforeRetry = policy.questionCount

        for path in ["/a", "/b"] {
            let decision = await policy.resolve(
                path: path, batchID: batchID, batchSize: 2, questionsBeforeRetry: beforeRetry
            )
            XCTAssertEqual(decision, .overwrite)
        }

        XCTAssertEqual(asked, ["/a", "/a"])
    }

    /// Where the download cannot be checked, the question says that Replace keeps the existing file.
    func testReplaceAllThatKeepsTheFilesDoesNotReplaceOneLater() async {
        let policy = OverwritePolicy()
        let batchID = UUID()
        var asked: [String] = []
        policy.uiPresenter = { path, _, _ in
            asked.append(path)
            return .overwrite(applyToAll: true)
        }
        _ = await policy.resolve(path: "/a", batchID: batchID, batchSize: 3, canReplace: false)
        let kept = await policy.resolve(path: "/b", batchID: batchID, batchSize: 3, canReplace: false)
        XCTAssertEqual(kept, .overwrite)

        policy.uiPresenter = { path, _, _ in
            asked.append(path)
            return .cancel
        }
        let replaceable = await policy.resolve(path: "/c", batchID: batchID, batchSize: 3)

        XCTAssertEqual(replaceable, .cancel)
        XCTAssertEqual(asked, ["/a", "/c"])
    }
}
