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

    func testResolveReportsSpecificAttachFailures() {
        let tmuxMissing = TmuxAttachMonitor.resolve(
            buffer: Array(TmuxAttachResult.tmuxMissing.marker.utf8)
        )
        XCTAssertEqual(tmuxMissing.attachResult, .tmuxMissing)

        let workingDirectoryMissing = TmuxAttachMonitor.resolve(
            buffer: Array(TmuxAttachResult.workingDirectoryMissing.marker.utf8)
        )
        XCTAssertEqual(workingDirectoryMissing.attachResult, .workingDirectoryMissing)

        let attachFailed = TmuxAttachMonitor.resolve(
            buffer: Array(TmuxAttachResult.attachFailed.marker.utf8)
        )
        XCTAssertEqual(attachFailed.attachResult, .attachFailed)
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
