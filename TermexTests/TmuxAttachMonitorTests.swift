import XCTest
import SSHCore
@testable import Termex

final class TmuxAttachMonitorTests: XCTestCase {
    func testResolveReportsSuccessfulAttach() {
        let resolution = TmuxAttachMonitor.resolve(
            buffer: Array("hello \(TmuxAttachResult.attached.marker) world".utf8)
        )

        XCTAssertEqual(resolution.attachResult, .attached)
        XCTAssertFalse(resolution.startupCommandFailed)
        XCTAssertFalse(String(decoding: resolution.cleanedBuffer, as: UTF8.self).contains(TmuxAttachResult.attached.marker))
    }

    func testResolveReportsCreatedAndSessionGoneDistinctlyFromAttached() {
        let created = TmuxAttachMonitor.resolve(buffer: Array("x \(TmuxAttachResult.created.marker) y".utf8))
        XCTAssertEqual(created.attachResult, .created)
        XCTAssertFalse(String(decoding: created.cleanedBuffer, as: UTF8.self).contains(TmuxAttachResult.created.marker))

        let gone = TmuxAttachMonitor.resolve(buffer: Array(TmuxAttachResult.sessionGone.marker.utf8))
        XCTAssertEqual(gone.attachResult, .sessionGone)
        XCTAssertEqual(
            TmuxAttachMonitor.resolve(buffer: Array(TmuxAttachResult.attached.marker.utf8)).attachResult,
            .attached
        )
    }

    /// A server that goes on printing without a marker must not fill the memory.
    func testCoordinatorGivesUpOnEndlessOutputWithoutAMarker() {
        var coordinator = TmuxResumeCoordinator()
        let block = [UInt8](repeating: UInt8(ascii: "x"), count: TmuxResumeCoordinator.maximumBufferedBytes)
        XCTAssertNil(coordinator.consume(block).attachResult)
        XCTAssertEqual(coordinator.consume(Array("y".utf8)).attachResult, .attachFailed)
        XCTAssertEqual(
            coordinator.consume(Array(TmuxAttachResult.sessionGone.marker.utf8)).attachResult, .sessionGone,
            "the earlier output is still kept"
        )
    }

    func testResolveReportsSpecificAttachFailures() {
        let tmuxMissing = TmuxAttachMonitor.resolve(
            buffer: Array(TmuxAttachResult.tmuxMissing.marker.utf8)
        )
        XCTAssertEqual(tmuxMissing.attachResult, .tmuxMissing)

        let tmuxTooOld = TmuxAttachMonitor.resolve(buffer: Array(TmuxAttachResult.tmuxTooOld.marker.utf8))
        XCTAssertEqual(tmuxTooOld.attachResult, .tmuxTooOld)

        let workingDirectoryMissing = TmuxAttachMonitor.resolve(
            buffer: Array(TmuxAttachResult.workingDirectoryMissing.marker.utf8)
        )
        XCTAssertEqual(workingDirectoryMissing.attachResult, .workingDirectoryMissing)

        let attachFailed = TmuxAttachMonitor.resolve(
            buffer: Array(TmuxAttachResult.attachFailed.marker.utf8)
        )
        XCTAssertEqual(attachFailed.attachResult, .attachFailed)
    }

    func testResolveReportsLoaderAndClientEndWithoutDecidingTheAttach() {
        let ready = TmuxAttachMonitor.resolve(buffer: Array("a\(TmuxSessionPlan.scriptReadyMarker)b".utf8))
        XCTAssertTrue(ready.scriptReady)
        XCTAssertNil(ready.attachResult)
        XCTAssertEqual(String(decoding: ready.cleanedBuffer, as: UTF8.self), "ab")

        for end in TmuxClientEnd.allCases {
            let ended = TmuxAttachMonitor.resolve(buffer: Array("[exited]\(end.marker)".utf8))
            XCTAssertEqual(ended.clientEnd, end)
            XCTAssertNil(ended.attachResult)
            XCTAssertEqual(String(decoding: ended.cleanedBuffer, as: UTF8.self), "[exited]")
        }
    }

    func testResolveTracksStartupCommandFailureWithoutFailingAttach() {
        let resolution = TmuxAttachMonitor.resolve(
            buffer: Array("prefix \(TmuxAttachResult.startupCommandFailed.marker) suffix".utf8)
        )

        XCTAssertNil(resolution.attachResult)
        XCTAssertTrue(resolution.startupCommandFailed)
        XCTAssertFalse(String(decoding: resolution.cleanedBuffer, as: UTF8.self).contains(TmuxAttachResult.startupCommandFailed.marker))
    }

    func testResolvePreservesAttachSuccessWhenStartupCommandAlsoFails() {
        let resolution = TmuxAttachMonitor.resolve(
            buffer: Array("\(TmuxAttachResult.startupCommandFailed.marker)\n\(TmuxAttachResult.attached.marker)".utf8)
        )

        XCTAssertEqual(resolution.attachResult, .attached)
        XCTAssertTrue(resolution.startupCommandFailed)
    }

    /// A packet can end in the middle of a character, both while the attach is
    /// pending and in the chunk that carries the marker.
    func testCharactersSplitBetweenChunksSurvive() {
        let screen = Array("\(TmuxAttachResult.attached.marker)├── é".utf8)
        let first = Array("é".utf8.prefix(1))
        let second = Array("é".utf8.dropFirst()) + screen.dropLast()
        var coordinator = TmuxResumeCoordinator()

        XCTAssertNil(coordinator.consume(first).attachResult)
        let result = coordinator.consume(second)

        XCTAssertEqual(result.attachResult, .attached)
        XCTAssertEqual(
            String(decoding: result.cleanedOutput + screen.suffix(1), as: UTF8.self),
            "é├── é"
        )
    }

    func testResolveDoesNotInferAttachSuccessFromGenericTerminalOutput() {
        let cases = [
            "\u{1b}[?1049h$ ",
            "Last login: today\r\n$ ",
            "bash: tmux: command not found\r\n"
        ]

        for output in cases {
            let resolution = TmuxAttachMonitor.resolve(buffer: Array(output.utf8))

            XCTAssertNil(resolution.attachResult, "output: \(output)")
            XCTAssertEqual(String(decoding: resolution.cleanedBuffer, as: UTF8.self), output)
            XCTAssertFalse(resolution.startupCommandFailed)
        }
    }
}
