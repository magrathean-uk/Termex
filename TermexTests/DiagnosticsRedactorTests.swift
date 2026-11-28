import XCTest
@testable import Termex

/// Issue #31: redaction must cover the common secret formats, not only `key=value`.
///
/// Token-shaped fixtures are assembled from parts at runtime so the repository's
/// secret scanner does not mistake them for real credentials.
final class DiagnosticsRedactorTests: XCTestCase {
    private struct Case {
        let name: String
        let input: String
        let leaked: [String]
        let kept: [String]
    }

    private static let awsSecret = "wJalr" + "XUtnFEMI/K7MDENG/" + "bPxRfiCY" + "FAKEKEY"
    private static let awsKeyID = "AK" + "IA" + "Q3EGRZ7W2XJ5K4LP"
    private static let githubToken = "gh" + "p_" + String(repeating: "a1B2", count: 9)
    private static let slackToken = "xo" + "xb-" + "123456789012-" + "abcdefghijkl"
    private static let skToken = "s" + "k-" + String(repeating: "Zq9", count: 10)
    private static let jwtPayload = "ey" + "JzdWIiOiIxMjM0NTY3ODkwIn0"
    private static let jwt = "ey" + "JhbGciOiJIUzI1NiJ9" + "." + jwtPayload + "." + "sigPart_0123456789abc"
    private static let urlPassword = "s3cret" + "PW"
    private static let keyBody = ["b3Blbn", "NzaC1r", "ZXkt", "djEAAAAA"].joined()
    private static let begin = "-----BEGIN"
    private static let end = "-----END"

    private let cases: [Case] = [
        Case(name: "quoted json key", input: #"{"password":"hunter2","user":"bob"}"#,
             leaked: ["hunter2"], kept: ["bob", "password"]),
        Case(name: "quoted json key with space", input: #"{"api_key": "abc123xyz", "n": 1}"#,
             leaked: ["abc123xyz"], kept: [#""n": 1"#]),
        Case(name: "camel case json key", input: #"{"accessToken":"opaque-value-42"}"#,
             leaked: ["opaque-value-42"], kept: ["accessToken"]),
        Case(name: "escaped quote inside value", input: #"{"secret":"a\"b c","x":2}"#,
             leaked: ["b c"], kept: [#""x":2"#]),
        Case(name: "prefixed env var", input: "export AWS_SECRET_ACCESS_KEY=\(awsSecret)",
             leaked: [awsSecret, "wJalr"], kept: ["export AWS_SECRET_ACCESS_KEY="]),
        Case(name: "prefixed token var", input: "GITHUB_TOKEN=notagithubtoken next",
             leaked: ["notagithubtoken"], kept: ["GITHUB_TOKEN", "next"]),
        Case(name: "dotted properties key", input: "spring.datasource.password=letmein99",
             leaked: ["letmein99"], kept: ["spring.datasource.password"]),
        Case(name: "double quoted value with spaces", input: #"password: "two words here" ok"#,
             leaked: ["two words here", "two", "words"], kept: ["ok"]),
        Case(name: "single quoted value with spaces", input: "passphrase='correct horse battery' end",
             leaked: ["correct horse", "battery"], kept: ["end"]),
        Case(name: "plain key value", input: "password=letmein token: abc123",
             leaked: ["letmein", "abc123"], kept: []),
        Case(name: "url userinfo", input: "git clone https://alice:\(urlPassword)@example.com/repo.git",
             leaked: [urlPassword], kept: ["example.com/repo.git", "alice"]),
        Case(name: "url userinfo with empty user", input: "redis://:\(urlPassword)@cache:6379",
             leaked: [urlPassword], kept: ["cache:6379"]),
        Case(name: "json escaped inside a log line", input: #"body={\"password\":\"hunter2\"} sent"#,
             leaked: ["hunter2"], kept: ["sent"]),
        Case(name: "unterminated quoted value", input: #"password="abc def"#,
             leaked: ["abc", "def"], kept: []),
        Case(name: "long option with separate value", input: "mysql --password hunter2 -h db",
             leaked: ["hunter2"], kept: ["-h db"]),
        Case(name: "json authorization key", input: #"{"Author"# + #"ization": "Basic dXNlcjpwYXNz", "x": 1}"#,
             leaked: ["dXNlcjpwYXNz"], kept: [#""x": 1"#]),
        Case(name: "json cookie key", input: #"{"cookie": "sid=abc987"}"#,
             leaked: ["abc987"], kept: []),
        Case(name: "url userinfo with port", input: "postgres://svc:p4ss@db.internal:5432/app",
             leaked: ["p4ss"], kept: ["db.internal:5432/app"]),
        Case(name: "url password containing @", input: "redis://u:p@ss@cache:6379",
             leaked: ["p@ss", "ss@"], kept: ["cache:6379"]),
        Case(name: "complete private key then text",
             input: "\(begin) RSA PRIVATE KEY-----\nAAAABBBB\nCCCCDDDD\n\(end) RSA PRIVATE KEY-----\nafter",
             leaked: ["AAAABBBB", "CCCCDDDD"], kept: ["after"]),
        Case(name: "truncated private key", input: "before\n\(begin) OPENSSH PRIVATE KEY-----\n\(keyBody)\nQyNTUxOQAAACD",
             leaked: [keyBody, "QyNTUxOQAAACD"], kept: ["before"]),
        Case(name: "pgp private key block",
             input: "\(begin) PGP PRIVATE KEY BLOCK-----\nlQOYBF0\n\(end) PGP PRIVATE KEY BLOCK-----\ndone",
             leaked: ["lQOYBF0"], kept: ["done"]),
        Case(name: "private key inside escaped json",
             input: #"{"key":""# + begin + #" EC PRIVATE KEY-----\nMHcCAQEE\n"# + end + #" EC PRIVATE KEY-----","id":7}"#,
             leaked: ["MHcCAQEE"], kept: [#""id":7"#]),
        Case(name: "authorization bearer header", input: "curl -H 'Author" + "ization: Bearer abc.def-123' https://x",
             leaked: ["abc.def-123"], kept: ["https://x"]),
        Case(name: "authorization token scheme", input: "Authorization: token \(githubToken)",
             leaked: [githubToken], kept: []),
        Case(name: "proxy authorization basic", input: "Proxy-Authorization: Basic dXNlcjpwYXNz",
             leaked: ["dXNlcjpwYXNz"], kept: ["Proxy-Authorization"]),
        Case(name: "bearer token outside header", input: "sent bearer \(jwtPayload) to server",
             leaked: [jwtPayload], kept: ["server"]),
        Case(name: "cookie header", input: "Cookie: session=xyz987\nnext line",
             leaked: ["xyz987"], kept: ["next line"]),
        Case(name: "aws access key id", input: "key id \(awsKeyID) used",
             leaked: [awsKeyID], kept: ["used"]),
        Case(name: "github token", input: "pushed with \(githubToken) ok",
             leaked: [githubToken], kept: ["ok"]),
        Case(name: "slack token", input: "hook \(slackToken)",
             leaked: [slackToken], kept: ["hook"]),
        Case(name: "sk style api key", input: "using \(skToken) now",
             leaked: [skToken], kept: ["now"]),
        Case(name: "jwt", input: "jwt \(jwt) end",
             leaked: [jwtPayload, "sigPart"], kept: ["end"]),
    ]

    func testCommonSecretFormatsAreRedacted() {
        for testCase in cases {
            let output = DiagnosticsRedactor.redact(testCase.input)
            for secret in testCase.leaked {
                XCTAssertFalse(output.contains(secret), "\(testCase.name): leaked '\(secret)' in '\(output)'")
            }
            for text in testCase.kept {
                XCTAssertTrue(output.contains(text), "\(testCase.name): lost '\(text)' in '\(output)'")
            }
        }
    }

    /// Quoted values lose only the characters inside the quotes, and unquoted values stop
    /// at their delimiter: every other byte of the line is kept exactly.
    func testRedactionKeepsSurroundingStructure() {
        let r = DiagnosticsRedactor.generic
        let auth = "Author" + "ization"
        let cases: [(input: String, expected: String)] = [
            (#"{"cookie": "sid=abc987"}"#, #"{"cookie": "\#(r)"}"#),
            (#"body={\"password\":\"hunter2\"} sent"#, #"body={\"password\":\"\#(r)\"} sent"#),
            (#"{"password":"hunter2","user":"bob"}"#, #"{"password":"\#(r)","user":"bob"}"#),
            (#"{"secret":"a\"b c","x":2}"#, #"{"secret":"\#(r)","x":2}"#),
            (#"{"token":12345,"n":1}"#, #"{"token":\#(r),"n":1}"#),
            ("password=ab12,user=x;next", "password=\(r),user=x;next"),
            ("passphrase='a b' end", "passphrase='\(r)' end"),
            (#"password="abc def"#, #"password="\#(r)"#),
            (#"mysql --password "a b" -h db"#, #"mysql --password "\#(r)" -h db"#),
            ("curl -H 'Cookie: a=b; c=d' https://x", "curl -H 'Cookie: \(r)' https://x"),
            ("Cookie: session=xyz987; HttpOnly", "Cookie: \(r)"),
            (#"{"\#(auth)": "Basic dXNlcjpwYXNz", "x": 1}"#, #"{"\#(auth)": "Basic \#(r)", "x": 1}"#),
            (#"{\"cookie\":\"sid=abc987\",\"n\":1}"#, #"{\"cookie\":\"\#(r)\",\"n\":1}"#),
            // Quotes, backslashes and separators inside a value are part of the value.
            (#"Set-Cookie: sid="abc 123"; Path=/"#, "Set-Cookie: \(r)"),
            ("Cookie: n=O'Brien; sid=s3cr3t", "Cookie: \(r)"),
            (#"curl -H 'Cookie: a="x y"' https://x"#, "curl -H 'Cookie: \(r)' https://x"),
            (#"\#(auth): Digest username="bob", response="ab12""#, "\(auth): Digest \(r)"),
            ("password=ab,cd next", "password=\(r) next"),
            ("password=pa'ss next", "password=\(r) next"),
            (#"password=p\w next"#, "password=\(r) next"),
            ("password=<hunter2 next", "password=\(r) next"),
            (#"password=\hunter2 next"#, "password=\(r) next"),
            ("GET /cb?token=ab&cd HTTP/1.1", "GET /cb?token=\(r) HTTP/1.1"),
            ("GET /cb?token=ab12&x=1", "GET /cb?token=\(r)&x=1"),
            (#"mysql --password "abc def"#, #"mysql --password "\#(r)"#),
            ("ssh-tool --access-key AK1234 -v", "ssh-tool --access-key \(r) -v"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(DiagnosticsRedactor.redact(input), expected)
        }
    }

    func testRedactedJSONAndEscapedJSONStillParse() throws {
        let json = #"{"cookie": "sid=abc987", "log": "{\"password\":\"hunter2\",\"n\":1}", "x": [1]}"#
        let output = DiagnosticsRedactor.redact(json)

        let outer = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
        XCTAssertEqual(outer["cookie"] as? String, DiagnosticsRedactor.generic)
        let log = try XCTUnwrap(outer["log"] as? String)
        let inner = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(log.utf8)) as? [String: Any])
        XCTAssertEqual(inner["password"] as? String, DiagnosticsRedactor.generic)
        XCTAssertEqual(inner["n"] as? Int, 1)
        XCTAssertFalse(output.contains("abc987"))
        XCTAssertFalse(output.contains("hunter2"))
    }

    func testRedactedJSONStaysValid() throws {
        let json = #"{"token":"abc123","nested":{"client_secret":"x y"},"count":2}"#
        let output = DiagnosticsRedactor.redact(json)

        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
        XCTAssertEqual(parsed["token"] as? String, DiagnosticsRedactor.generic)
        XCTAssertEqual(parsed["count"] as? Int, 2)
        XCTAssertFalse(output.contains("abc123"))
    }

    func testOrdinaryOutputIsUntouched() {
        let lines = [
            "Connected to prod.example.com as root, 3 tokens parsed, ssh://alice@host:22/path",
            "cat: /etc/passwd: Permission denied",
            "Enter passphrase for key '/home/me/.ssh/id_ed25519':",
            "the bearer of bad news",
            "Secrets: 3 loaded",
            "https://example.com:8443/path?q=1",
        ]
        for line in lines {
            XCTAssertEqual(DiagnosticsRedactor.redact(line), line)
        }
    }

    func testEmptyPromptDoesNotSwallowTheNextLine() {
        let text = "root@host's password: \nLast login: Fri Nov 27"
        XCTAssertEqual(DiagnosticsRedactor.redact(text), text)
    }

    func testRedactionIsIdempotent() {
        for testCase in cases {
            let once = DiagnosticsRedactor.redact(testCase.input)
            XCTAssertEqual(DiagnosticsRedactor.redact(once), once, testCase.name)
        }
    }

    @MainActor
    func testArchiveTranscriptIsRedacted() throws {
        defer { try? DiagnosticsArchiveBuilder.clearStoredDiagnostics() }
        let transcript = """
        $ cat config.json
        {"password":"hunter2"}
        $ cat id
        \(Self.begin) OPENSSH PRIVATE KEY-----
        \(Self.keyBody)
        """
        let archiveURL = try DiagnosticsArchiveBuilder.buildArchive(
            for: DiagnosticsArchiveRequest(
                scopeName: "redactor",
                serverID: nil,
                connectionReport: nil,
                transcript: Data(transcript.utf8)
            )
        )
        let written = try String(contentsOf: archiveURL.appendingPathComponent("transcript.txt"), encoding: .utf8)

        XCTAssertFalse(written.contains("hunter2"))
        XCTAssertFalse(written.contains(Self.keyBody))
        XCTAssertTrue(written.contains("$ cat config.json"))
    }
}
