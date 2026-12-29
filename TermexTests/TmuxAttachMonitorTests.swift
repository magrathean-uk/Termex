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

    // MARK: After tmux is attached

    private static let runtimeMarkers = TmuxClientEnd.allCases.map(\.marker)
        + [TmuxAttachResult.startupCommandFailed.marker, TmuxAttachResult.attachFailed.marker]

    private func run(_ chunks: [[UInt8]]) -> (output: String, found: [TmuxAttachMonitor.Resolution]) {
        var filter = TmuxRuntimeMarkerFilter()
        var output: [UInt8] = []
        var found: [TmuxAttachMonitor.Resolution] = []
        for chunk in chunks {
            let result = filter.consume(chunk, holdsPartialMarkers: true)
            output += result.output
            if let markers = result.markers { found.append(markers) }
        }
        return (String(decoding: output + filter.showHeldOutput(), as: UTF8.self), found)
    }

    func testRuntimeMarkersAreFoundAtEverySplit() {
        for marker in Self.runtimeMarkers {
            let whole = TmuxAttachMonitor.resolve(buffer: Array(marker.utf8))
            let bytes = Array("é_\r\n\(marker)\r\n__é".utf8)
            for first in 0...bytes.count {
                for second in [first, first + 1, first + 9] where second <= bytes.count {
                    let result = run([Array(bytes[..<first]), Array(bytes[first..<second]), Array(bytes[second...])])
                    XCTAssertEqual(result.output, "é_\r\n\r\n__é", "\(marker) cut at \(first) and \(second)")
                    XCTAssertTrue(result.found.contains {
                        $0.clientEnd == whole.clientEnd && $0.attachResult == whole.attachResult
                            && $0.startupCommandFailed == whole.startupCommandFailed
                    }, "\(marker) cut at \(first) and \(second)")
                }
            }
            XCTAssertEqual(run(bytes.map { [$0] }).output, "é_\r\n\r\n__é")
        }
    }

    func testTextThatOnlyLooksLikeAMarkerComesThroughUnchanged() {
        let texts = ["snake_case __init__ ____", "__TERMEX_TMUX_", "__TERMEX_TMUX_DETACHED_ x", "__TERMEX__", "_", "├──_é_"]
        for text in texts {
            let bytes = Array(text.utf8)
            for split in 0...bytes.count {
                let result = run([Array(bytes[..<split]), Array(bytes[split...])])
                XCTAssertEqual(result.output, text, "cut at \(split)")
            }
        }
    }

    /// A pause shows the first piece. The meaning of the marker must survive that.
    func testAMarkerIsRecognisedAfterItsStartWasShown() {
        for marker in Self.runtimeMarkers {
            let whole = TmuxAttachMonitor.resolve(buffer: Array(marker.utf8))
            let before = Array("a_".utf8)
            let bytes = before + Array(marker.utf8) + Array("\r\nb".utf8)
            let markerEnd = before.count + marker.utf8.count
            for first in before.count...markerEnd {
                for second in [first, first + 1, first + 9] where second <= markerEnd {
                    var filter = TmuxRuntimeMarkerFilter()
                    var output: [UInt8] = []
                    var found: [TmuxAttachMonitor.Resolution] = []
                    for piece in [bytes[..<first], bytes[first..<second], bytes[second...]] {
                        let result = filter.consume(Array(piece), holdsPartialMarkers: true)
                        output += result.output + filter.showHeldOutput()
                        XCTAssertFalse(filter.isHoldingOutput)
                        if let markers = result.markers { found.append(markers) }
                    }
                    let place = "\(marker) cut at \(first) and \(second)"
                    XCTAssertTrue(found.contains {
                        $0.clientEnd == whole.clientEnd && $0.attachResult == whole.attachResult
                            && $0.startupCommandFailed == whole.startupCommandFailed
                    }, place)
                    // Only what was shown before the marker was complete stays.
                    let shown = first == markerEnd ? before.count : second == markerEnd ? first : second
                    XCTAssertEqual(output, bytes[..<shown] + Array("\r\nb".utf8), place)
                }
            }
        }
    }

    func testTextThatWasShownIsNotShownTwice() {
        let text = Array("snake_case __TERMEX_TMUX_ __TERMEX_TMUX_DETACHED_x __TE__TERMEX_TMUX_DETACHED__ end".utf8)
        let expected = "snake_case __TERMEX_TMUX_ __TERMEX_TMUX_DETACHED_x __TE"
        var filter = TmuxRuntimeMarkerFilter()
        var output: [UInt8] = []
        for (index, byte) in text.enumerated() {
            output += filter.consume([byte], holdsPartialMarkers: true).output
            if index < expected.utf8.count { output += filter.showHeldOutput() }
        }
        XCTAssertEqual(String(decoding: output, as: UTF8.self), expected + " end")
    }

    func testOnlyAPossibleMarkerIsHeldAndOnlyWithTmux() {
        var filter = TmuxRuntimeMarkerFilter()
        XCTAssertEqual(filter.consume(Array("ls -l".utf8), holdsPartialMarkers: true).output, Array("ls -l".utf8))
        XCTAssertFalse(filter.isHoldingOutput)

        XCTAssertEqual(filter.consume(Array("a_".utf8), holdsPartialMarkers: true).output, Array("a".utf8))
        XCTAssertTrue(filter.isHoldingOutput)
        XCTAssertFalse(filter.isProbablyMarker, "a typed underscore must not wait long")
        XCTAssertEqual(filter.showHeldOutput(), Array("_".utf8))
        XCTAssertEqual(filter.showHeldOutput(), [])
        XCTAssertEqual(filter.consume(Array("b".utf8), holdsPartialMarkers: true).output, Array("b".utf8))

        XCTAssertEqual(filter.consume(Array("__TERMEX_TMUX_DET".utf8), holdsPartialMarkers: true).output, [])
        XCTAssertTrue(filter.isProbablyMarker)

        filter = TmuxRuntimeMarkerFilter()
        XCTAssertEqual(filter.consume(Array("a_".utf8), holdsPartialMarkers: false).output, Array("a_".utf8))
        XCTAssertFalse(filter.isHoldingOutput)
    }
}
