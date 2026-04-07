import XCTest
@testable import TerminalKit

final class URLHandlingTests: XCTestCase {
    func testAutomaticModeOpensHTTPAndHTTPSLinks() throws {
        let httpURL = try XCTUnwrap(URL(string: "http://example.com"))
        let httpsURL = try XCTUnwrap(URL(string: "https://example.com/path"))

        XCTAssertEqual(
            TerminalLinkPolicy.action(for: httpURL.absoluteString, mode: .automatic),
            .open(httpURL)
        )
        XCTAssertEqual(
            TerminalLinkPolicy.action(for: httpsURL.absoluteString, mode: .automatic),
            .open(httpsURL)
        )
    }

    func testAutomaticModeConfirmsSSHAndFileTransferLinks() throws {
        let sshURL = try XCTUnwrap(URL(string: "ssh://example.com"))
        let ftpURL = try XCTUnwrap(URL(string: "ftp://example.com/archive"))
        let ftpsURL = try XCTUnwrap(URL(string: "ftps://example.com/archive"))

        XCTAssertEqual(
            TerminalLinkPolicy.action(for: sshURL.absoluteString, mode: .automatic),
            .confirm(sshURL)
        )
        XCTAssertEqual(
            TerminalLinkPolicy.action(for: ftpURL.absoluteString, mode: .automatic),
            .confirm(ftpURL)
        )
        XCTAssertEqual(
            TerminalLinkPolicy.action(for: ftpsURL.absoluteString, mode: .automatic),
            .confirm(ftpsURL)
        )
    }

    func testOffModeIgnoresSupportedLinks() {
        XCTAssertEqual(
            TerminalLinkPolicy.action(for: "https://example.com", mode: .off),
            .ignore
        )
        XCTAssertEqual(
            TerminalLinkPolicy.action(for: "ssh://example.com", mode: .off),
            .ignore
        )
    }

    func testConfirmAllModeConfirmsAllSupportedLinks() throws {
        let httpsURL = try XCTUnwrap(URL(string: "https://example.com"))
        let sshURL = try XCTUnwrap(URL(string: "ssh://example.com"))

        XCTAssertEqual(
            TerminalLinkPolicy.action(for: httpsURL.absoluteString, mode: .confirmAll),
            .confirm(httpsURL)
        )
        XCTAssertEqual(
            TerminalLinkPolicy.action(for: sshURL.absoluteString, mode: .confirmAll),
            .confirm(sshURL)
        )
    }

    func testUnsupportedOrMalformedLinksAreIgnored() {
        XCTAssertEqual(
            TerminalLinkPolicy.action(for: "mailto:test@example.com", mode: .automatic),
            .ignore
        )
        XCTAssertEqual(
            TerminalLinkPolicy.action(for: "not a url", mode: .automatic),
            .ignore
        )
    }

    func testSchemeMatchingIsCaseInsensitive() throws {
        let url = try XCTUnwrap(URL(string: "HTTPS://example.com/resource"))
        XCTAssertEqual(
            TerminalLinkPolicy.action(for: url.absoluteString, mode: .automatic),
            .open(url)
        )
    }
}
