import Foundation
import TerminalKit
import XCTest

/// What the terminal controller does without its view on screen. It needs UIKit, so the package's own tests,
/// which run on macOS, cannot cover it.
@MainActor
final class TerminalControllerTests: XCTestCase {
    private func folderReport(_ url: String) -> Data {
        Data("\u{1B}]7;\(url)\u{07}".utf8)
    }

    func testIngestUpdatesRemoteCWD() {
        let controller = TerminalController()
        XCTAssertNil(controller.remoteCWD)
        controller.ingest(folderReport("file://h/etc/nginx"))
        XCTAssertEqual(controller.remoteCWD, "/etc/nginx")
    }

    func testReportCountGrowsOnRepeatsAndSurvivesReset() {
        let controller = TerminalController()
        let report = folderReport("file://h/etc")
        controller.ingest(report)
        controller.ingest(report)
        XCTAssertEqual(controller.remoteCWDReportCount, 2)
        controller.reset()
        XCTAssertEqual(controller.remoteCWDReportCount, 2)
        controller.ingest(report)
        XCTAssertEqual(controller.remoteCWDReportCount, 3)
    }

    func testFolderReportFromASecondMachineIsNoticed() {
        let controller = TerminalController()
        XCTAssertFalse(controller.remoteCWDIsFromAnotherHost)
        controller.ingest(folderReport("file://web1/srv"))
        XCTAssertFalse(controller.remoteCWDIsFromAnotherHost)
        controller.ingest(folderReport("file://db1/home/me"))
        XCTAssertTrue(controller.remoteCWDIsFromAnotherHost)
        XCTAssertEqual(controller.remoteCWDHost, "db1")
        controller.ingest(folderReport("file://web1/srv"))
        XCTAssertFalse(controller.remoteCWDIsFromAnotherHost, "back on the first machine")

        controller.forgetReportedHost()
        controller.ingest(folderReport("file://db1/home/me"))
        XCTAssertFalse(controller.remoteCWDIsFromAnotherHost, "a new connection has a new login shell")
    }

    func testIngestPassesBytesThroughExistingFeedPath() {
        let controller = TerminalController()
        controller.ingest(Data("hello\n".utf8))
        XCTAssertNil(controller.remoteCWD)
        XCTAssertEqual(controller.transcriptText(), "hello\n")
    }

    func testEndOfOutputShowsACharacterThatWasCutOff() {
        let controller = TerminalController()
        controller.ingest(Data([0x61, 0xE2, 0x82]))
        XCTAssertEqual(controller.transcriptText(), "a")
        controller.finishOutput()
        XCTAssertEqual(controller.transcriptText(), "a\u{FFFD}")
    }

    func testLocalClearAndResetPreserveEverySplitOfRemoteUTF8() {
        for character in ["é", "界", "🙂"] {
            let bytes = Array(character.utf8)
            for split in 1..<bytes.count {
                for reset in [false, true] {
                    let controller = TerminalController()
                    controller.ingest(Data("before".utf8))
                    controller.ingest(Data(bytes[..<split]))

                    if reset {
                        controller.resetTerminal()
                    } else {
                        controller.clearScreen()
                    }
                    controller.ingest(Data(bytes[split...]))
                    controller.finishOutput()

                    let prefix = reset ? "\u{1B}c" : "before\u{1B}[2J\u{1B}[H"
                    XCTAssertEqual(controller.exportTranscript(), Data((prefix + character).utf8))
                }
            }
        }
    }

    func testControllerZoomIsLocalAndFallsBackToDefault() {
        let a = TerminalController()
        let b = TerminalController()
        XCTAssertEqual(a.effectiveFontSize(default: 14), 14)
        a.fontSizeOverride = 20
        XCTAssertEqual(a.effectiveFontSize(default: 14), 20)
        XCTAssertEqual(b.effectiveFontSize(default: 14), 14)
        a.fontSizeOverride = nil
        XCTAssertEqual(a.effectiveFontSize(default: 15), 15)
    }
}
