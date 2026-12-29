import XCTest
@testable import Termex

/// Issue #31: diagnostics redaction must not leak any secret kind it claims to cover,
/// in any of the contexts a terminal transcript or log line puts it in (D22).
///
/// Token-shaped fixtures are assembled from parts at runtime so the repository's
/// secret scanner does not mistake them for real credentials.
final class DiagnosticsRedactorTests: XCTestCase {
    // MARK: - Matrix

    /// One generated input: the text to redact and the secret fragments that must vanish.
    private struct Cell {
        let name: String
        let input: String
        let secrets: [String]
    }

    /// A secret placed in a statement, before the statement is wrapped in a context.
    private struct Statement {
        let name: String
        let text: String
        let secrets: [String]
    }

    private static let begin = "-----BEGIN"
    private static let end = "-----END"
    private static let auth = "Author" + "ization"

    /// Distinct secret bytes per statement, always containing a digit.
    private static func secret(_ n: Int) -> String { "Qv\(n)k" + "Wm9z" }
    /// A secret that starts with the redaction marker's prefix but is not a marker (D23).
    private static func markerLike(_ n: Int) -> String { "<redacted" + secret(n) }
    /// A secret with an embedded double quote; both halves must vanish.
    private static func quoted(_ n: Int) -> (value: String, parts: [String]) {
        let a = "Ra\(n)Lp", b = "Tz\(n)Hd"
        return (a + "\"" + b, [a, b])
    }

    private static func jsonString(_ text: String) -> String {
        // JSONEncoder escapes "/" as "\/", like real log encoders do.
        String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
    }

    private static func statements() -> [Statement] {
        var out: [Statement] = []
        var n = 0
        func next() -> Int { n += 1; return n }

        let keys = ["password", "passwd", "passphrase", "secret", "token", "api_key", "apiKey",
                    "access_key", "secret_key", "private_key", "AWS_SECRET_ACCESS_KEY", "GITHUB_TOKEN",
                    "accessToken", "spring.datasource.password", "api-key", "access-key"]
        for key in keys {
            var s = secret(next())
            out.append(Statement(name: "\(key)=v", text: "\(key)=\(s)", secrets: [s]))
            s = secret(next())
            out.append(Statement(name: "\(key): v", text: "\(key): \(s)", secrets: [s]))
            s = secret(next())
            out.append(Statement(name: "\(key)='v'", text: "\(key)='\(s) x'", secrets: [s]))
            s = secret(next())
            out.append(Statement(name: "\(key)=\"v\"", text: "\(key)=\"\(s) x\"", secrets: [s]))
            s = secret(next())
            out.append(Statement(name: "json \(key)", text: "{\"\(key)\":\(jsonString(s)),\"n\":1}", secrets: [s]))
            let q = quoted(next())
            out.append(Statement(name: "json \(key) embedded quote",
                                 text: "{\"\(key)\":\(jsonString(q.value)),\"n\":1}", secrets: q.parts))
            let q2 = quoted(next())
            s = secret(next())
            out.append(Statement(name: "\(key)=marker-prefixed v", text: "\(key)=\(markerLike(n))", secrets: [s]))
            s = secret(next())
            out.append(Statement(name: "\(key)=\"marker-prefixed v\"", text: "\(key)=\"\(markerLike(n)) x\"", secrets: [s]))
            out.append(Statement(name: "\(key)=\"v\\\"v\"",
                                 text: "\(key)=\"\(q2.value.replacingOccurrences(of: "\"", with: "\\\""))\"",
                                 secrets: q2.parts))
        }

        for option in ["--password", "--token", "--api-key", "--secret", "--passphrase", "--private-key"] {
            var s = secret(next())
            out.append(Statement(name: "\(option) v", text: "tool \(option) \(s) -v", secrets: [s]))
            s = secret(next())
            out.append(Statement(name: "\(option) \"v\"", text: "tool \(option) \"\(s) x\" -v", secrets: [s]))
            s = secret(next())
            out.append(Statement(name: "\(option) 'v'", text: "tool \(option) '\(s) x' -v", secrets: [s]))
        }

        typealias Header = (name: String, value: (String) -> String)
        let headers: [Header] = [
            (auth, { "Bearer \($0)" }),
            (auth, { "Basic \($0)" }),
            (auth, { "Token \($0)" }),
            (auth, { "Digest username=\"bob\", response=\"\($0)\"" }),
            ("Proxy-\(auth)", { "Basic \($0)" }),
            ("Cookie", { "sid=\($0); theme=dark" }),
            ("Cookie", { "sid=\"\($0) x\"; theme=dark" }),
            ("Cookie", { "\"theme=dark\"; sid=\($0)" }),
            ("Set-Cookie", { "sid=\($0); Path=/; HttpOnly" }),
            ("Set-Cookie", { "sid=\"\($0)\"; Path=/" }),
            ("X-API-Key", { $0 }),
            ("X-Auth-Token", { "\($0) extra" }),
        ]
        for header in headers {
            var s = secret(next())
            let line = "\(header.name): \(header.value(s))"
            out.append(Statement(name: "header \(line)", text: line, secrets: [s]))
            s = secret(next())
            out.append(Statement(name: "json header \(header.name)",
                                 text: "{\(jsonString(header.name)):\(jsonString(header.value(s))),\"n\":1}",
                                 secrets: [s]))
            s = secret(next())
            out.append(Statement(name: "header \(header.name) marker-prefixed",
                                 text: "\(header.name): \(header.value(markerLike(n)))", secrets: [s]))
            let q = quoted(next())
            out.append(Statement(name: "header \(header.name) embedded quote",
                                 text: "\(header.name): \(header.value(q.value))", secrets: q.parts))
        }

        var s = secret(next())
        out.append(Statement(name: "url", text: "git clone https://alice:\(s)@example.com/repo.git", secrets: [s]))
        s = secret(next())
        out.append(Statement(name: "url empty user", text: "redis://:\(s)@cache:6379", secrets: [s]))
        s = secret(next())
        out.append(Statement(name: "url password with @", text: "redis://u:\(s)@x@cache:6379", secrets: [s, "@x@"]))
        s = secret(next())
        out.append(Statement(name: "bare bearer", text: "sent bearer \(s) to server", secrets: [s]))

        let tokens = [
            "aws": "AK" + "IA" + "Q3EGRZ7W2XJ5K4LP",
            "aws session": "AS" + "IA" + "Q3EGRZ7W2XJ5K4LQ",
            "github oauth": "gh" + "o_" + String(repeating: "c3D4", count: 9),
            "github": "gh" + "p_" + String(repeating: "a1B2", count: 9),
            "github pat": "github" + "_pat_" + String(repeating: "Ab3_", count: 6),
            "gitlab": "gl" + "pat-" + String(repeating: "x9Y", count: 8),
            "slack": "xo" + "xb-" + "123456789012-" + "abcdefghijkl",
            "slack user": "xo" + "xp-" + "210987654321-" + "lkjihgfedcba",
            "sk": "s" + "k-" + String(repeating: "Zq9", count: 10),
            "stripe": "sk" + "_live_" + String(repeating: "P4r", count: 6),
            "stripe restricted": "rk" + "_test_" + String(repeating: "R5s", count: 6),
            "google": "AI" + "za" + String(repeating: "Gh7", count: 11) + "ab",
            "tailscale": "ts" + "key-" + "auth-" + String(repeating: "k3Xy", count: 6),
            "jwt": "ey" + "JhbGciOiJIUzI1NiJ9" + ".ey" + "JzdWIiOiIxMjM0NTY3ODkwIn0" + ".sigPart_0123456789abc",
        ]
        for (name, token) in tokens.sorted(by: { $0.key < $1.key }) {
            out.append(Statement(name: "token \(name)", text: "using \(token) now", secrets: [token]))
        }

        let pemKinds = ["RSA PRIVATE KEY", "OPENSSH PRIVATE KEY", "EC PRIVATE KEY", "ENCRYPTED PRIVATE KEY",
                        "PGP PRIVATE KEY BLOCK"]
        for kind in pemKinds {
            for (label, closed) in [("complete", true), ("truncated", false)] {
                let bodyA = "MIIEo\(next())wIBAAKCAQ", bodyB = "EAx\(next())Y2Vk"
                // A backslash before a line break must not stop the block.
                var pem = "\(begin) \(kind)-----\n\(bodyA)\\\n\(bodyB)"
                if closed { pem += "\n\(end) \(kind)-----" }
                out.append(Statement(name: "pem \(kind) \(label)", text: pem, secrets: [bodyA, bodyB]))
            }
        }
        return out
    }

    /// The contexts a statement is placed in, each escaping the statement the way that
    /// context requires (JSON encoding, `\"` in double quotes, `'\''` in single quotes).
    private static let contexts: [(name: String, wrap: @Sendable (String) -> String)] = [
        ("plain line", { $0 }),
        ("JSON string value", { "{\"log\":\(jsonString($0)),\"n\":1}" }),
        ("JSON string inside a JSON string", { "{\"outer\":\(jsonString("{\"log\":\(jsonString($0))}"))}" }),
        ("single-quoted shell", { "echo '" + $0.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }),
        // A stray or unbalanced quote earlier on the line puts the quote tracker out of
        // step; string context is not certain there (D23).
        ("stray double quote earlier", { "size 15\" " + $0 }),
        ("unbalanced single quote earlier", { "note 'x " + $0 }),
        ("apostrophe earlier", { "it's x" + "'" + "s " + $0 }),
        ("double-quoted shell", {
            "echo \"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }),
    ]

    private static func cells() -> [Cell] {
        statements().flatMap { statement in
            contexts.map { context in
                Cell(name: "\(statement.name) in \(context.name)", input: context.wrap(statement.text),
                     secrets: statement.secrets)
            }
        }
    }

    private static func parsesAsJSON(_ text: String) -> Bool {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil
    }

    func testMatrixNeverLeaksAndKeepsJSONParseable() {
        let cells = Self.cells()
        XCTAssertGreaterThan(cells.count, 900)
        for cell in cells {
            let output = DiagnosticsRedactor.redact(cell.input)
            for secret in cell.secrets {
                XCTAssertFalse(output.contains(secret), "\(cell.name): leaked \(secret) in \(output)")
            }
            if Self.parsesAsJSON(cell.input) {
                XCTAssertTrue(Self.parsesAsJSON(output), "\(cell.name): JSON no longer parses: \(output)")
            }
        }
    }

    func testMatrixRedactionIsIdempotent() {
        for cell in Self.cells() {
            let once = DiagnosticsRedactor.redact(cell.input)
            XCTAssertEqual(DiagnosticsRedactor.redact(once), once, cell.name)
        }
    }

    // MARK: - Values that contain escaped quotes, exact output

    func testQuotedCookieInsideJSONStringIsRedactedToTheClosingQuote() {
        let input = #"{"log":"Cookie: sid=\"s3ss10n\"; theme=dark","n":1}"#
        XCTAssertEqual(DiagnosticsRedactor.redact(input), #"{"log":"Cookie: <redacted>","n":1}"#)
    }

    func testEscapedQuoteInNestedJSONPasswordIsPartOfTheValue() {
        let input = #"{"log":"{\"password\":\"ab\\\"cd\",\"n\":1}"}"#
        XCTAssertEqual(DiagnosticsRedactor.redact(input), #"{"log":"{\"password\":<redacted>"}"#)
    }

    // MARK: - Structure is kept where the end is unambiguous

    func testUnambiguousValuesKeepTheirSurroundings() {
        let r = DiagnosticsRedactor.generic
        let cases: [(input: String, expected: String)] = [
            (#"{"password":"hunter2","user":"bob"}"#, #"{"password":"\#(r)","user":"bob"}"#),
            (#"{"secret":"a\"b c","x":2}"#, #"{"secret":"\#(r)","x":2}"#),
            ("passphrase='a b' end", "passphrase='\(r)' end"),
            ("password=ab12 next", "password=\(r) next"),
            ("curl -H Cookie:a=b https://x", "curl -H Cookie:\(r)"),
            ("\(Self.auth): Bearer abc123", "\(Self.auth): Bearer \(r)"),
            ("Cookie: session=xyz987\nnext line", "Cookie: \(r)\nnext line"),
            ("mysql --password hunter2 -h db", "mysql --password \(r) -h db"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(DiagnosticsRedactor.redact(input), expected)
        }
    }

    // MARK: - False positives

    func testOrdinaryOutputIsUntouched() {
        let lines = [
            "Connected to prod.example.com as root, 3 tokens parsed, ssh://alice@host:22/path",
            "cat: /etc/passwd: Permission denied",
            "Enter passphrase for key '/home/me/.ssh/id_ed25519':",
            "the bearer of bad news",
            "Secrets: 3 loaded",
            "https://example.com:8443/path?q=1",
            #"{"user":"bob","count":2,"tags":["a","b"]}"#,
            "it's fine, don't worry",
        ]
        for line in lines {
            XCTAssertEqual(DiagnosticsRedactor.redact(line), line)
        }
    }

    func testHeaderLineValueStartingWithAQuoteRunsToTheEndOfTheLine() {
        XCTAssertEqual(DiagnosticsRedactor.redact(#"Cookie: "theme=dark"; sid=abc123"#), "Cookie: <redacted>")
    }

    func testManySecretsOnOneLongLineStayLinear() {
        let line = "{\"log\":\"" + String(repeating: "token=a1b2 ", count: 50_000) + "\"}"
        let started = Date()
        let output = DiagnosticsRedactor.redact(line)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        XCTAssertFalse(output.contains("a1b2"))
    }

    func testLensFindingsRoundThree() {
        let cases: [(input: String, leaked: String)] = [
            (#"15" monitor {"token":"Ab3cD4"}"#, "Ab3cD4"),          // stray quote earlier on the line
            ("postgres://u:pa'ss9@h/db", "pa'ss9"),                  // ' is legal in URL userinfo
            ("--db-password Hn7tr2 -v", "Hn7tr2"),                  // option name with a prefix
            ("--client-secret Cs8xq2", "Cs8xq2"),
            ("'password' => 'Rb4yz1'", "Rb4yz1"),                    // Ruby/PHP hash syntax
            (#"{"secret": {"k": "Nv5ob1"}}"#, "Nv5ob1"),             // a secret holding an object
        ]
        for (input, leaked) in cases {
            XCTAssertFalse(DiagnosticsRedactor.redact(input).contains(leaked), input)
        }
    }

    func testLongTruncatedPrivateKeyIsRedacted() {
        let body = String(repeating: "QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVo0NTY3ODkw\n", count: 40_000)
        let output = DiagnosticsRedactor.redact("x \(Self.begin) RSA PRIVATE KEY-----\n" + body)
        XCTAssertEqual(output, "x <redacted-private-key>")
    }

    func testShellQuoteEscapeIsPartOfTheValue() {
        XCTAssertEqual(DiagnosticsRedactor.redact(#"password='ab'\''cd' next"#), "password='<redacted>' next")
    }

    // MARK: - Round 4 (D23): string context is trusted only when it is certain

    func testStrayQuoteBeforeHeaderMasksToTheLineEnd() {
        XCTAssertEqual(DiagnosticsRedactor.redact(#"size 15" Cookie: sid="Kb4nP7"; theme=dark"#),
                       #"size 15" Cookie: <redacted>"#)
        XCTAssertEqual(DiagnosticsRedactor.redact("note 'x \(Self.auth): Basic 'Kb4nP8' tail"),
                       "note 'x \(Self.auth): Basic <redacted>")
    }

    func testShellQuotedHeaderIsNotCertainSoMasksToTheLineEnd() {
        XCTAssertEqual(DiagnosticsRedactor.redact("curl -H 'Cookie: a=b; c=d' https://x"), "curl -H 'Cookie: <redacted>")
        XCTAssertEqual(DiagnosticsRedactor.redact(#"echo 'password=ab'\''cd' next"#), "echo 'password=<redacted>")
    }

    func testHeaderInsideAJSONLineRunsToTheStringsClosingQuote() {
        let input = #"{"msg":"size 15\" Cookie: sid=\"Kb4nP9\"","n":1}"#
        XCTAssertEqual(DiagnosticsRedactor.redact(input), #"{"msg":"size 15\" Cookie: <redacted>","n":1}"#)
    }

    func testLensFindingsRoundFour() {
        let cases: [(input: String, leaked: String)] = [
            (#"Cookie": "Lb1qZ9""#, "Lb1qZ9"),                         // quote in the separator, line start
            (#"password": "Lb2qZ9""#, "Lb2qZ9"),
            ("echo x'password=a Lb3qZ9'", "Lb3qZ9"),                  // quote not at a token boundary
            (#"msg=\"login password=a Lb4qZ9\""#, "Lb4qZ9"),           // escaped quotes earlier
            (#"5"Cookie": "a" ; sid=Lb5qZ9"#, "Lb5qZ9"),               // quoted name not at a key boundary
        ]
        for (input, leaked) in cases {
            XCTAssertFalse(DiagnosticsRedactor.redact(input).contains(leaked), input)
        }
    }

    func testValueStartingWithTheMarkerPrefixIsRedacted() {
        let cases: [(input: String, expected: String)] = [
            (#"password="<redactedPw9x""#, #"password="<redacted>""#),
            (#"password="<redacted> Pw9x""#, #"password="<redacted>""#),
            ("password=<redacted>Pw9x next", "password=<redacted> next"),
            ("Cookie: <redacted>; sid=Pw9x", "Cookie: <redacted>"),
            (#"{"token":"<redacted-private-key>Pw9x"}"#, #"{"token":"<redacted>"}"#),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(DiagnosticsRedactor.redact(input), expected, input)
        }
    }

    func testEmptyPromptDoesNotSwallowTheNextLine() {
        let text = "root@host's password: \nLast login: Fri Nov 27"
        XCTAssertEqual(DiagnosticsRedactor.redact(text), text)
    }

    // MARK: - Terminal output

    func testEscapeSequencesDoNotHideSecrets() {
        let r = DiagnosticsRedactor.generic
        let token = "gh" + "p_" + String(repeating: "a1B2", count: 9)
        let cases: [(input: String, expected: String)] = [
            // Coloured JSON: codes between the key, the colon and the value.
            ("  \u{1B}[34;1m\"password\"\u{1B}[0m\u{1B}[1;39m:\u{1B}[0m \u{1B}[0;32m\"Hn7tr2\"\u{1B}[0m,",
             "  \"password\": \"\(r)\","),
            // A search tool that highlights the match.
            ("\u{1B}[01;31m\u{1B}[Kpassword\u{1B}[m\u{1B}[K=Hn7tr2 next", "password=\(r) next"),
            ("password\u{1B}]0;title\u{07}=Hn7tr2 next", "password=\(r) next"),
            ("using \(token.prefix(20))\u{1B}[0m\(token.dropFirst(20)) now", "using \(r) now"),
            ("https://alice:\u{1B}[1mHn7tr2\u{1B}[0m@example.com/x", "https://alice:\(r)@example.com/x"),
            // A name corrected with Backspace while it was typed.
            ("export TOKEX\u{08}N=Hn7tr2 next", "export TOKEN=\(r) next"),
        ]
        for (input, expected) in cases {
            let output = DiagnosticsRedactor.redact(input)
            XCTAssertEqual(output, expected)
            XCTAssertEqual(DiagnosticsRedactor.redact(output), output)
        }
    }

    func testSecretWrappedOntoTheNextRowIsRedactedOnBothRows() {
        let r = DiagnosticsRedactor.generic
        let token = "gh" + "p_" + String(repeating: "a1B2", count: 9)
        // A shell wraps with a space and a carriage return, tmux by moving the cursor.
        for wrap in [" \r", "\u{1B}[7;1H"] {
            XCTAssertEqual(DiagnosticsRedactor.redact("using \(token.prefix(20))\(wrap)\(token.dropFirst(20)) now"),
                           "using \(r) now")
            XCTAssertEqual(DiagnosticsRedactor.redact("token=Hn7tr2\(wrap)Kb4nP7 next"), "token=\(r) next")
        }
    }

    func testNameBrokenAtTheEndOfARowStillHidesItsValue() {
        let token = "gh" + "p_" + String(repeating: "a1B2", count: 9)
        let lines: [(text: String, name: String, secret: String)] = [
            ("password=Hn7tr2 next", "password", "Hn7tr2"),
            ("GITHUB_TOKEN: Hn7tr2", "GITHUB_TOKEN", "Hn7tr2"),
            (#"{"private_key": "Hn7tr2 x"}"#, #"{"private_key""#, "Hn7tr2"),
            ("mysql --db-password Hn7tr2 -v", "mysql --db-password", "Hn7tr2"),
            ("\(Self.auth): Basic Hn7tr2", Self.auth, "Hn7tr2"),
            ("X-API-Key: Hn7tr2", "X-API-Key", "Hn7tr2"),
            ("https://alice:Hn7tr2@example.com/x", "https://", "Hn7tr2"),
            ("using \(token) now", "using ghp", String(token.suffix(20))),
            ("\(Self.begin) RSA PRIVATE KEY-----\nHn7tr2\n", "\(Self.begin) RSA PRIVATE KEY-----", "Hn7tr2"),
        ]
        for wrap in [" \r", "\u{1B}[7;1H"] {
            for line in lines {
                for cut in 1...line.name.count {
                    let input = line.text.prefix(cut) + wrap + line.text.dropFirst(cut)
                    let output = DiagnosticsRedactor.redact(String(input))
                    XCTAssertFalse(output.contains(line.secret), output)
                }
            }
        }
    }

    func testManyOptionsOnOneScreenStayLinear() {
        let output = String(repeating: "--a\u{1B}[1;1H", count: 20_000)
        let started = Date()
        XCTAssertFalse(DiagnosticsRedactor.redact(output + " --token Hn7tr2").contains("Hn7tr2"))
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testTerminalOutputWithoutSecretsKeepsItsTextAndLines() {
        XCTAssertEqual(DiagnosticsRedactor.redact("\u{1B}[32mok\u{1B}[0m done\r\nnext\t1\u{1B}[?2004h\r\n"),
                       "ok done\r\nnext\t1\r\n")
        XCTAssertEqual(DiagnosticsRedactor.redact("10%\r20%\r\n"), "10%\n20%\r\n")
        let prompt = "root@host's password: \r\nLast login: Fri Nov 27"
        XCTAssertEqual(DiagnosticsRedactor.redact(prompt), prompt)
    }

    func testSpaceTypedIntoASecretDoesNotShowItsEnd() {
        let r = DiagnosticsRedactor.generic
        for typed in [" ", "a ", "ab\t", "\u{1B}[@ "] {
            let output = DiagnosticsRedactor.redact("token: Zq9Xw8Vt7Rk\u{1B}[9D\(typed)")
            XCTAssertTrue(output.hasPrefix("token: \(r)"), output)
            XCTAssertFalse(output.contains("8Vt7Rk"), output)
        }
    }

    func testEndlessCorrectionsStayBounded() {
        let output = String(repeating: "a", count: 4_000) + "\u{1B}[3900D" + String(repeating: "\u{08}x", count: 100_000)
        let started = Date()
        XCTAssertFalse(DiagnosticsRedactor.redact(output + "\npassword=Hn7tr2 end").contains("Hn7tr2"))
        XCTAssertLessThan(Date().timeIntervalSince(started), 30)
    }

    func testLongDashRulerStaysLinear() {
        let ruler = String(repeating: "-", count: 60_000) + " end"
        let started = Date()
        XCTAssertEqual(DiagnosticsRedactor.redact(ruler), ruler)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    /// Read real files and persisted reports without using the host app's defaults or log.
    private func storedInputs(log: Data = Data(), reports: [Data] = []) throws -> DiagnosticsArchiveBuilder.Inputs {
        let url = try makeOwnedFolder().appendingPathComponent("app-log.txt")
        try log.write(to: url)
        let suite = "DiagnosticsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        defaults.set(reports, forKey: "termex.crashDiagnostics")
        return .stored(logURL: url, crashes: CrashDiagnosticsStore(defaults: defaults))
    }

    // MARK: - App log

    /// The log is cut at a byte count, which can fall inside a character of a server name.
    @MainActor
    func testScopedArchiveLeavesOutOtherServersWhenTheLogStartsInsideACharacter() throws {
        let wanted = UUID()
        let other = UUID()
        var log = Data([0xA9])
        log.append(Data("rest [server:\(other.uuidString)] other.example.com\n".utf8))
        log.append(Data("[INFO] [SSH] [server:\(wanted.uuidString)] wanted.example.com\n".utf8))
        log.append(Data("[INFO] [SSH] [server:\(other.uuidString)] other.example.com\n".utf8))

        let archiveURL = try DiagnosticsArchiveBuilder.buildArchive(
            for: DiagnosticsArchiveRequest(scopeName: "one", serverID: wanted, connectionReport: nil, transcript: nil),
            in: try makeOwnedFolder(),
            inputs: storedInputs(log: log)
        )
        let written = try String(contentsOf: archiveURL.appendingPathComponent("app-log.txt"), encoding: .utf8)
        XCTAssertTrue(written.contains("wanted.example.com"), written)
        XCTAssertFalse(written.contains("other.example.com"), written)
    }

    func testLogIsCutAtTheStartOfALine() {
        let log = Data("first é line\nsecond\nthird\n".utf8)
        XCTAssertEqual(Log.newestLines(of: log, limit: 100), log)
        XCTAssertEqual(Log.newestLines(of: log, limit: 12), Data("third\n".utf8))
        XCTAssertEqual(Log.newestLines(of: log, limit: 13), Data("second\nthird\n".utf8))
        for limit in 14..<log.count {
            XCTAssertEqual(String(decoding: Log.newestLines(of: log, limit: limit), as: UTF8.self), "second\nthird\n")
        }

        let finalLine = Data("éclair\n".utf8)
        let withLongFinalLine = Data("earlier\n".utf8) + finalLine
        XCTAssertEqual(Log.newestLines(of: withLongFinalLine, limit: finalLine.count), finalLine)
        XCTAssertEqual(Log.newestLines(of: withLongFinalLine, limit: finalLine.count - 1), Data())
    }

    // MARK: - Archive

    @MainActor
    func testReadmeNamesEveryFileOfTheArchive() throws {
        let archiveURL = try DiagnosticsArchiveBuilder.buildArchive(
            for: DiagnosticsArchiveRequest(
                scopeName: "readme", serverID: nil, connectionReport: nil, transcript: Data("$ ls\n".utf8)
            ),
            in: try makeOwnedFolder(),
            inputs: .init(readMirroredLog: { Data("a line for the app log\n".utf8) })
        )
        let readme = try String(contentsOf: archiveURL.appendingPathComponent("README.txt"), encoding: .utf8)
        let files = try FileManager.default.contentsOfDirectory(atPath: archiveURL.path)
        XCTAssertTrue(files.contains("app-log.txt") && files.contains("transcript.txt"), "\(files)")
        for file in files where file != "README.txt" {
            XCTAssertTrue(readme.contains("- \(file): "), file)
        }
    }

    /// A folder that only one test uses.
    private func makeExportFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiagnosticsExports-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// The contents of each file of a bundle, by name.
    private func files(of bundle: URL) throws -> [String: Data] {
        let names = try FileManager.default.contentsOfDirectory(atPath: bundle.path)
        return try Dictionary(uniqueKeysWithValues: names.map {
            ($0, try Data(contentsOf: bundle.appendingPathComponent($0)))
        })
    }

    /// The README lists exactly the other files of its own bundle.
    private func assertReadmeMatches(_ files: [String: Data], line: UInt = #line) {
        let listed = String(decoding: files["README.txt"] ?? Data(), as: UTF8.self)
            .split(separator: "\n")
            .filter { $0.hasPrefix("- ") }
            .compactMap { $0.dropFirst(2).split(separator: ":").first.map(String.init) }
        XCTAssertEqual(listed.sorted(), files.keys.filter { $0 != "README.txt" }.sorted(), line: line)
    }

    @MainActor
    func testBundlesOfTheSameScopeAndMomentKeepTheirOwnFiles() throws {
        let folder = makeExportFolder()
        let now = Date(timeIntervalSince1970: 1_700_000_000.1)
        let first = try DiagnosticsArchiveBuilder.buildArchive(
            for: DiagnosticsArchiveRequest(scopeName: "app", transcript: Data("$ ls\n".utf8)), in: folder, inputs: .init(), now: now
        )
        let firstFiles = try files(of: first)

        let second = try DiagnosticsArchiveBuilder.buildArchive(
            for: DiagnosticsArchiveRequest(scopeName: "app"), in: folder, inputs: .init(), now: now
        )
        let secondFiles = try files(of: second)

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first.lastPathComponent, "2023-11-14T22-13-20Z-app.termexdiag")
        XCTAssertEqual(second.lastPathComponent, first.lastPathComponent)
        XCTAssertEqual(try files(of: first), firstFiles)
        XCTAssertNotNil(firstFiles["transcript.txt"])
        XCTAssertNil(secondFiles["transcript.txt"])
        assertReadmeMatches(firstFiles)
        assertReadmeMatches(secondFiles)

        // What a closing share sheet does.
        ExportFolder.remove(first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertEqual(try files(of: second), secondFiles)
    }

    @MainActor
    func testCancelledOrFailedBundleLeavesTheOtherUsable() async throws {
        let folder = makeExportFolder()
        let now = Date(timeIntervalSince1970: 1_700_000_000.1)
        let request = DiagnosticsArchiveRequest(scopeName: "app")
        let first = try DiagnosticsArchiveBuilder.buildArchive(for: request, in: folder, inputs: .init(), now: now)
        let firstFiles = try files(of: first)

        let cancelled = Task {
            try await DiagnosticsArchiveBuilder.buildArchiveInBackground(for: request, in: folder, inputs: .init(), now: now)
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Expected the bundle to stop")
        } catch is CancellationError {}
        XCTAssertEqual(try files(of: first), firstFiles)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        XCTAssertThrowsError(try DiagnosticsArchiveBuilder.buildArchive(for: request, in: folder, inputs: .init(), now: now))
        XCTAssertEqual(try files(of: first), firstFiles)
    }

    /// MetricKit blobs may be pretty-printed; a line like `"reason" : "Cookie: x",` is not
    /// JSON on its own, so text redaction alone would mask past the closing quote.
    @MainActor
    func testPrettyPrintedCrashPayloadStaysValidJSON() throws {
        let payload: [String: Any] = [
            "exceptionReason": "failed Cookie: sid=Cr4sH9; theme=dark",
            "command": "deploy --token Tk7pQ2 -v",
            "count": 3,
        ]
        let blob = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])

        let archiveURL = try DiagnosticsArchiveBuilder.buildArchive(
            for: DiagnosticsArchiveRequest(scopeName: "crash", serverID: nil, connectionReport: nil, transcript: nil),
            in: try makeOwnedFolder(),
            inputs: storedInputs(reports: [blob])
        )
        let written = try Data(contentsOf: archiveURL.appendingPathComponent("crash-diagnostics.json"))
        let text = String(decoding: written, as: UTF8.self)

        XCTAssertFalse(text.contains("Cr4sH9"), text)
        XCTAssertFalse(text.contains("Tk7pQ2"), text)
        let array = try XCTUnwrap(JSONSerialization.jsonObject(with: written) as? [[String: Any]], text)
        XCTAssertEqual(array.first?["count"] as? Int, 3)
    }

    @MainActor
    func testArchiveTranscriptIsRedacted() throws {
        let keyBody = ["b3Blbn", "NzaC1r", "ZXkt", "djEAAAAA"].joined()
        let transcript = """
        $ cat config.json
        {"password":"hunter2"}
        $ cat id
        \(Self.begin) OPENSSH PRIVATE KEY-----
        \(keyBody)
        """
        let archiveURL = try DiagnosticsArchiveBuilder.buildArchive(
            for: DiagnosticsArchiveRequest(
                scopeName: "redactor",
                serverID: nil,
                connectionReport: nil,
                transcript: Data(transcript.utf8)
            ),
            in: try makeOwnedFolder(),
            inputs: .init()
        )
        let written = try String(contentsOf: archiveURL.appendingPathComponent("transcript.txt"), encoding: .utf8)

        XCTAssertFalse(written.contains("hunter2"))
        XCTAssertFalse(written.contains(keyBody))
        XCTAssertTrue(written.contains("$ cat config.json"))
    }

    @MainActor
    func testArchiveBuiltInBackgroundIsRedacted() async throws {
        let archiveURL = try await DiagnosticsArchiveBuilder.buildArchiveInBackground(
            for: DiagnosticsArchiveRequest(
                scopeName: "background",
                serverID: nil,
                connectionReport: nil,
                transcript: Data("$ env\r\npassword=hunter2\r\n".utf8)
            ),
            in: try makeOwnedFolder(),
            inputs: .init()
        )
        let written = try String(contentsOf: archiveURL.appendingPathComponent("transcript.txt"), encoding: .utf8)

        XCTAssertEqual(written, "$ env\r\npassword=<redacted>\r\n")
    }
}
