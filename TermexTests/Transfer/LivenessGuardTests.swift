import UIKit
import XCTest
@testable import Termex

@MainActor
final class LivenessGuardTests: XCTestCase {
    func testBackgroundRequestsPauseInsteadOfCancel() {
        let guarder = LivenessGuard()
        var cancelled = false
        var paused = false
        guarder.cancelAllActive = { cancelled = true }
        guarder.pauseAllActive = { paused = true }
        guarder.activeTransferCount = 1

        guarder.handleAppDidEnterBackground()

        XCTAssertFalse(cancelled)
        XCTAssertFalse(paused)

        guarder.expireBackgroundTask()

        XCTAssertFalse(cancelled)
        XCTAssertTrue(paused)
    }

    func testLastOfTwoEnginesEndsTheBackgroundTaskInEitherOrder() {
        for order in [["A", "B"], ["B", "A"]] {
            let engines = TwoEngines()
            engines.guarder.handleAppDidEnterBackground()

            engines.finish(order[0])
            XCTAssertEqual(engines.ended, [], "\(order[1]) is still busy")

            // No engine reports a positive count in between.
            engines.finish(order[1])
            XCTAssertEqual(engines.started, 1)
            XCTAssertEqual(engines.ended, [1], "\(order[1]) was the last one")
            XCTAssertEqual(engines.pauses, 0)
        }
    }

    func testRepeatedZeroesKeepTheTaskWhileOneQueueIsBusyAndEndItOnce() {
        let engines = TwoEngines()
        engines.guarder.handleAppDidEnterBackground()

        for _ in 0..<3 { engines.finish("A") }
        XCTAssertEqual(engines.ended, [])

        for _ in 0..<3 { engines.finish("B") }
        engines.finish("A")
        XCTAssertEqual(engines.ended, [1])
        XCTAssertEqual(engines.pauses, 0)
    }

    func testForegroundAndExpiryAfterTheLastCompletionDoNotEndTheTaskAgain() async {
        let engines = TwoEngines()
        engines.guarder.handleAppDidEnterBackground()
        engines.finish("A")
        engines.finish("B")
        XCTAssertEqual(engines.ended, [1])

        engines.guarder.handleAppWillEnterForeground()
        XCTAssertEqual(engines.ended, [1])

        await engines.expire()
        XCTAssertEqual(engines.pauses, 1)
        XCTAssertEqual(engines.ended, [1])
    }

    func testCompletionAfterTheForegroundDoesNotEndTheTaskAgain() {
        let engines = TwoEngines()
        engines.guarder.handleAppDidEnterBackground()
        engines.guarder.handleAppWillEnterForeground()
        XCTAssertEqual(engines.ended, [1])

        engines.finish("A")
        engines.finish("B")
        XCTAssertEqual(engines.ended, [1])
    }

    func testExpiryPausesBothEnginesAndEndsTheTaskOnce() async {
        let engines = TwoEngines()
        engines.guarder.handleAppDidEnterBackground()
        XCTAssertEqual(engines.pauses, 0)

        await engines.expire()

        XCTAssertEqual(engines.pauses, 1)
        XCTAssertEqual(engines.endedWhilePausing, [0, 1], "The task must last until both engines have paused")
        XCTAssertEqual(engines.ended, [1])
    }

    func testEveryVisitToTheBackgroundEndsItsOwnTask() {
        let engines = TwoEngines()
        for visit in 1...2 {
            engines.busy = ["A", "B"]
            engines.guarder.handleAppDidEnterBackground()
            engines.finish("A")
            engines.finish("B")
            XCTAssertEqual(engines.started, visit)
            XCTAssertEqual(engines.ended, Array(1...visit))
        }

        engines.guarder.handleAppDidEnterBackground()
        XCTAssertEqual(engines.started, 2, "Nothing is left to protect")
    }
}

/// Two busy engines that share one guard, as in `TransferEngineRegistry`, with
/// a stand-in for the background tasks of iOS.
@MainActor
private final class TwoEngines {
    let guarder = LivenessGuard()
    var busy: Set<String> = ["A", "B"]
    private(set) var started = 0
    private(set) var ended: [Int] = []
    private(set) var pauses = 0
    /// How many tasks had ended after each engine paused.
    private(set) var endedWhilePausing: [Int] = []
    private var onExpiry: (@Sendable () -> Void)?

    init() {
        guarder.hasActiveTransfers = { [unowned self] in !busy.isEmpty }
        guarder.pauseAllActive = { [unowned self] in
            pauses += 1
            for engine in busy.sorted() {
                finish(engine)
                endedWhilePausing.append(ended.count)
            }
        }
        guarder.beginBackgroundTask = { [unowned self] onExpiry in
            started += 1
            self.onExpiry = onExpiry
            return UIBackgroundTaskIdentifier(rawValue: started)
        }
        guarder.endBackgroundTask = { [unowned self] task in ended.append(task.rawValue) }
        guarder.activeTransferCount = 1
    }

    /// The engine has nothing left and reports its own count, as every engine does.
    func finish(_ engine: String) {
        busy.remove(engine)
        guarder.activeTransferCount = 0
    }

    /// iOS calls the handler, which pauses in a task of its own.
    func expire() async {
        let expected = pauses + 1
        onExpiry?()
        for _ in 0..<100 where pauses < expected { await Task.yield() }
    }
}
