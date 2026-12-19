#if canImport(UIKit)
import Foundation
import XCTest
@testable import TerminalKit

final class TerminalControllerOSC7Tests: XCTestCase {
    func testIngestUpdatesRemoteCWD() {
        let controller = TerminalController()
        XCTAssertNil(controller.remoteCWD)
        controller.ingest(Data("\u{1B}]7;file://h/etc/nginx\u{07}".utf8))
        XCTAssertEqual(controller.remoteCWD, "/etc/nginx")
    }

    func testReportCountGrowsOnRepeatsAndSurvivesReset() {
        let controller = TerminalController()
        let report = Data("\u{1B}]7;file://h/etc\u{07}".utf8)
        controller.ingest(report)
        controller.ingest(report)
        XCTAssertEqual(controller.remoteCWDReportCount, 2)
        controller.reset()
        XCTAssertEqual(controller.remoteCWDReportCount, 2)
        controller.ingest(report)
        XCTAssertEqual(controller.remoteCWDReportCount, 3)
    }

    func testIngestPassesBytesThroughExistingFeedPath() {
        let controller = TerminalController()
        controller.ingest(Data("hello\n".utf8))
        XCTAssertNil(controller.remoteCWD)
        XCTAssertEqual(controller.transcriptText(), "hello\n")
    }
}
#endif
