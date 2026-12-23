import Foundation
import XCTest
@testable import TerminalKit

final class OSC7ParserTests: XCTestCase {
    func testCountsEveryReportIncludingRepeats() {
        var parser = OSC7Parser()
        XCTAssertEqual(parser.reportCount, 0)
        parser.feed(Data("\u{1B}]7;file://h/srv\u{07}\u{1B}]7;file://h/srv\u{07}".utf8))
        XCTAssertEqual(parser.reportCount, 2)
        parser.feed(Data("\u{1B}]0;title\u{07}\u{1B}]7;not-a-file-url\u{07}".utf8))
        XCTAssertEqual(parser.reportCount, 2)
    }

    func testRemembersTheFirstHostUntilToldToForget() {
        var parser = OSC7Parser()
        XCTAssertNil(parser.latestHost)
        parser.feed(Data("\u{1B}]7;file://Web1/srv\u{07}".utf8))
        parser.feed(Data("\u{1B}]7;file://db1/home/me\u{07}".utf8))
        XCTAssertEqual(parser.firstHost, "web1")
        XCTAssertEqual(parser.latestHost, "db1")

        parser.forgetFirstHost()
        parser.feed(Data("\u{1B}]7;file:///srv\u{07}".utf8))
        XCTAssertEqual(parser.firstHost, "")
        XCTAssertEqual(parser.latestCWD, "/srv")
    }

    func testReportIsFoundBetweenPlainOutputOfASlice() {
        var parser = OSC7Parser()
        let bytes = Array("skipped total 0\u{1B}[0m\u{1B}]7;file://h/srv\u{07}$ ".utf8)
        parser.feed(bytes[7...])
        XCTAssertEqual(parser.latestCWD, "/srv")
    }

    func testExtractsBELTerminatedPath() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;file://host/usr/local/bin\u{07}".utf8))
        XCTAssertEqual(parser.latestCWD, "/usr/local/bin")
    }

    func testExtractsSTTerminatedPath() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;file://host/var/log\u{1B}\\".utf8))
        XCTAssertEqual(parser.latestCWD, "/var/log")
    }

    func testHandlesPercentEncoding() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;file:///home/me/My%20Docs%20%23/build\u{07}".utf8))
        XCTAssertEqual(parser.latestCWD, "/home/me/My Docs #/build")
    }

    func testIgnoresOtherOSC() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]0;Window Title\u{07}".utf8))
        XCTAssertNil(parser.latestCWD)
    }

    func testHandlesSplitAcrossChunks() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;file://host/etc".utf8))
        XCTAssertNil(parser.latestCWD)
        parser.feed(Data("\u{07}".utf8))
        XCTAssertEqual(parser.latestCWD, "/etc")
    }

    func testIgnoresMalformedSchemes() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;ssh://host/whatever\u{07}".utf8))
        XCTAssertNil(parser.latestCWD)
    }

    func testRecoversAfterBogusInput() {
        var parser = OSC7Parser()
        parser.feed(Data([0x1B, 0x5D, 0x37, 0x3B, 0xFF, 0x07]))
        XCTAssertNil(parser.latestCWD)
        parser.feed(Data("\u{1B}]7;file://h/tmp\u{07}".utf8))
        XCTAssertEqual(parser.latestCWD, "/tmp")
    }

    func testEmptyPath() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;file://h\u{07}".utf8))
        XCTAssertEqual(parser.latestCWD, "")
    }

    func testKeepsLatestValueWhenNextOSCIsInvalid() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;file://h/ok\u{07}".utf8))
        parser.feed(Data("\u{1B}]7;http://h/bad\u{07}".utf8))
        XCTAssertEqual(parser.latestCWD, "/ok")
    }

    func testIgnoresInvalidPercentEncoding() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;file://h/%E0%A4%A\u{07}".utf8))
        XCTAssertNil(parser.latestCWD)
    }

    func testOversizedPayloadIsDiscardedAndParserRecovers() {
        var parser = OSC7Parser()
        parser.feed(Data("\u{1B}]7;file://h/".utf8) + Data(repeating: 0x61, count: 5000) + Data([0x07]))
        XCTAssertNil(parser.latestCWD)
        parser.feed(Data("\u{1B}]7;file://h/ok\u{07}".utf8))
        XCTAssertEqual(parser.latestCWD, "/ok")
    }

    func testLargePayloadParsesInLinearTime() {
        var parser = OSC7Parser()
        let path = String(repeating: "a", count: 4000)
        let bytes = Data("\u{1B}]7;file://h/\(path)\u{07}".utf8)
        let start = Date()
        for _ in 0..<500 { parser.feed(bytes) }
        XCTAssertEqual(parser.reportCount, 500)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
}
