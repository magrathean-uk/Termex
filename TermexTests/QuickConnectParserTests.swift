import XCTest
@testable import Termex

final class QuickConnectParserTests: XCTestCase {
    private func request(_ input: String, file: StaticString = #filePath, line: UInt = #line) throws -> QuickConnectRequest {
        try QuickConnectParser.evaluate(input).get()
    }

    private func error(_ input: String) -> QuickConnectInputError? {
        if case let .failure(error) = QuickConnectParser.evaluate(input) { return error }
        return nil
    }

    func testInvalidExplicitPortsAreRejectedNotDefaulted() {
        XCTAssertEqual(error("u@h:abc"), .nonNumericPort)
        XCTAssertEqual(error("u@h:22x"), .nonNumericPort)
        XCTAssertEqual(error("u@h:+22"), .nonNumericPort)
        XCTAssertEqual(error("u@h:-1"), .nonNumericPort)
        XCTAssertEqual(error("u@h:"), .emptyPort)
        XCTAssertEqual(error("u@h:0"), .portOutOfRange)
        XCTAssertEqual(error("u@h:65536"), .portOutOfRange)
        XCTAssertEqual(error("u@h:99999999999999999999"), .portOutOfRange)
        XCTAssertEqual(error("ssh://u@h:abc"), .nonNumericPort)
        XCTAssertEqual(error("ssh://u@h:"), .emptyPort)
        XCTAssertEqual(error("ssh://u@h:70000"), .portOutOfRange)
        XCTAssertNil(QuickConnectParser.parse("u@h:abc"))
    }

    func testOmittedPortStaysNilAndResolvesToDefault() throws {
        let parsed = try request("u@Host.example")
        XCTAssertNil(parsed.port)
        let target = try QuickConnectParser.resolve(username: "u", hostname: "Host.example", portText: "").get()
        XCTAssertEqual(target.port, 22)
        XCTAssertEqual(try request("u@h:65535").port, 65_535)
    }

    func testIPv6Forms() throws {
        let bracketed = try request("[2001:db8::1]:2222")
        XCTAssertEqual(bracketed.hostname, "2001:db8::1")
        XCTAssertEqual(bracketed.port, 2222)

        let withUser = try request("user@[::1]")
        XCTAssertEqual(withUser.username, "user")
        XCTAssertEqual(withUser.hostname, "::1")
        XCTAssertNil(withUser.port)

        XCTAssertEqual(try request("::1").hostname, "::1")
        XCTAssertEqual(try request("u@fe80::1%en0").hostname, "fe80::1%en0")
        XCTAssertEqual(try request("ssh://u@[::1]:2200").port, 2200)

        XCTAssertEqual(error("[::1"), .unclosedBracket)
        XCTAssertEqual(error("[::1]x"), .unexpectedTextAfterBracket)
        XCTAssertEqual(error("[::1]:99999"), .portOutOfRange)
        XCTAssertEqual(error("[host]:22"), .invalidIPv6)
    }

    func testBareIPv6ThatMightContainAPortIsAmbiguous() {
        XCTAssertEqual(error("2001:db8::1:2222"), .ambiguousIPv6)
        XCTAssertEqual(error("u@::1:22"), .ambiguousIPv6)
        XCTAssertEqual(error("1:2:3:4:5:6:7:8:22"), .invalidIPv6)
    }

    func testUserAndHostValidation() throws {
        XCTAssertEqual(error(""), .empty)
        XCTAssertEqual(error("u@"), .missingHost)
        XCTAssertEqual(error("u@:22"), .missingHost)
        XCTAssertEqual(error("u@ho st"), .invalidHost)
        XCTAssertNil(try request("host").username)
        XCTAssertEqual(try request("ssh://me%40corp@h/path?x=1").username, "me@corp")
        XCTAssertEqual(
            QuickConnectParser.resolve(username: " ", hostname: "h", portText: ""),
            .failure(.missingUser)
        )
        XCTAssertEqual(
            QuickConnectParser.resolve(username: "u", hostname: "h", portText: "0"),
            .failure(.portOutOfRange)
        )
    }

    func testPasswordInTheAddressIsDroppedAndReported() throws {
        for input in ["ssh://deploy:secret@h:2200", "deploy:secret@h:2200", "deploy:sec@ret@h:2200"] {
            let parsed = try request(input)
            XCTAssertEqual(parsed.username, "deploy", input)
            XCTAssertEqual(parsed.hostname, "h", input)
            XCTAssertEqual(parsed.port, 2200, input)
            XCTAssertTrue(parsed.droppedPassword, input)
            XCTAssertTrue(QuickConnectDraft(request: parsed).droppedPassword, input)
        }
        XCTAssertFalse(try request("deploy@h").droppedPassword)
        XCTAssertFalse(try request("ssh://deploy:@h").droppedPassword)
        // An encoded colon is part of the user name.
        let encoded = try request("ssh://deploy%3Aops@h")
        XCTAssertEqual(encoded.username, "deploy:ops")
        XCTAssertFalse(encoded.droppedPassword)
    }

    func testRefusedLinkCanBeShownWithoutItsPassword() {
        XCTAssertEqual(
            QuickConnectParser.removingPassword(from: "ssh://deploy:secret@h:70000"),
            "ssh://deploy@h:70000"
        )
        XCTAssertEqual(QuickConnectParser.removingPassword(from: "ssh://deploy:sec/ret@h"), "ssh://deploy@h")
        XCTAssertEqual(QuickConnectParser.removingPassword(from: "deploy@h:x"), "deploy@h:x")
        XCTAssertEqual(QuickConnectParser.removingPassword(from: "ssh://[::1]:x"), "ssh://[::1]:x")
    }

    func testTheLastAtSignEndsTheUserName() throws {
        for input in ["me@corp.example@h:2200", "ssh://me@corp.example@h:2200"] {
            let parsed = try request(input)
            XCTAssertEqual(parsed.username, "me@corp.example", input)
            XCTAssertEqual(parsed.hostname, "h", input)
            XCTAssertEqual(parsed.port, 2200, input)
            XCTAssertFalse(parsed.droppedPassword, input)
        }
        let withPassword = try request("me@corp.example:secret@h")
        XCTAssertEqual(withPassword.username, "me@corp.example")
        XCTAssertTrue(withPassword.droppedPassword)
    }

    func testUserNameMayBeAnEmailAddress() throws {
        let target = try QuickConnectParser.resolve(username: "me@corp.example", hostname: "h", portText: "").get()
        XCTAssertEqual(target.username, "me@corp.example")
        XCTAssertEqual(
            QuickConnectParser.resolve(username: "a b", hostname: "h", portText: ""),
            .failure(.invalidUser)
        )
    }

    func testSavedProfileMatchIsCaseInsensitiveOnHostAndExactOnUserAndPort() {
        let target = QuickConnectTarget(username: "deploy", hostname: "Example.COM", port: 22)
        XCTAssertTrue(target.matches(hostname: "example.com", username: "deploy", port: 22))
        XCTAssertFalse(target.matches(hostname: "example.com", username: "Deploy", port: 22))
        XCTAssertFalse(target.matches(hostname: "example.com", username: "deploy", port: 2222))
        XCTAssertFalse(target.matches(hostname: "other.com", username: "deploy", port: 22))
    }
}
