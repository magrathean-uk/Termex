import Foundation

/// Scrubs known secret formats from text before it goes into a diagnostics archive.
///
/// Self-delimiting formats (PEM blocks, URL passwords, bare bearer tokens, known token
/// shapes) are replaced by regex. For named values (`key=value`, `--key value`, credential
/// headers) a regex finds where the value starts and `valueRange` decides where it ends:
///
/// 1. Never leak beats keeping structure. Where a value's end is ambiguous, redact more:
///    to the closing quote of the enclosing JSON string when rule 3 makes that certain,
///    else to the end of the line.
/// 2. A quote ends a value only when preceded by an even number of backslashes (zero
///    included); a quote after an odd number is part of the value, at any JSON depth.
/// 3. String context is trusted only when it is certain (D23): no quote character of any
///    kind appears on the line before the value, or the whole line parses as JSON (then a
///    value inside a JSON string runs at most to that string's closing quote). Otherwise
///    (a stray or unbalanced quote, an apostrophe, a shell-quoted command) every named
///    value runs to the end of the line.
/// 4. A quoted value (`password="a b"`, `--token 'x y'`) loses only its contents, ended by
///    rule 2, when rule 3 holds or its name is a quoted key (`"Cookie": "..."`,
///    `'password' => '...'`, the quote opening the key at a key boundary). A header value
///    (Cookie, Set-Cookie, Authorization, Proxy-Authorization, X-API-Key, X-Auth-Token)
///    after an unquoted name is never a quoted value: it runs under rules 1 and 3. An
///    unquoted key or option value also ends at whitespace when rule 3 holds.
/// 5. A value is skipped as already redacted only when it is exactly a marker.
///
/// Terminal output goes through `TerminalPlainText` first. It leaves U+001F where the cursor
/// jumped, which is where a long value can continue on the next row, so names, values and
/// tokens run on across it: rather mask the start of the next row than show half a secret.
/// The break can fall inside a name too, so a word in «» in a pattern also matches with one.
///
/// Every replacement is a marker that no rule touches again, so redaction is idempotent.
enum DiagnosticsRedactor {
    static let generic = "<redacted>"
    static let privateKey = "<redacted-private-key>"

    /// Key names whose value is a secret, matched at the end of a longer name too
    /// (`AWS_SECRET_ACCESS_KEY`, `GITHUB_TOKEN`, `accessToken`, `db_password`).
    private static let secretKeyNames =
        "«password»|«passwd»|«passphrase»|«secret»|«token»|"
            + #"(?:«api»|«access»|«secret»|«private»)\x1F?[-_]?\x1F?«key»"#

    /// The end of a key or header name: an optional closing quote (escaped to any JSON
    /// depth), then one of `marks` and spaces.
    private static func separator(_ marks: String) -> String {
        #"\x1F?\\*["']?[ \t\x1F]*"# + marks + #"[ \t\x1F]*"#
    }

    /// The rest of the line that opens or closes a private key.
    private static let privateKeyLabel = #"[ \x1F][A-Z0-9 \x1F]*«PRIVATE»[ \x1F]+«KEY»[A-Z \x1F]*«-----»"#

    private enum ValueKind {
        /// May be quoted; unquoted, ends at whitespace when certain (rule 3), else as a header.
        case word
        /// Ends at the enclosing JSON string's closing quote when certain, else at the line end.
        case header
    }

    private enum Rule {
        /// Replace each whole match using a template.
        case pattern(NSRegularExpression, String)
        /// Each match is the prefix before a secret value; the value is found by scanning.
        case value(NSRegularExpression, ValueKind)
    }

    private static let rules: [Rule] = [
        // PEM private keys. A key cut off before its END line runs to the closing quote of
        // the string it sits in (base64 never contains a quote), else to the end of the text.
        // Possessive, so a long truncated key cannot exhaust the regex backtracking stack.
        .pattern(regex("«-----BEGIN»" + privateKeyLabel + #"(?:[^"\\-]+|\\.|-(?!----END ))*+"# +
                       "(?:-----END" + privateKeyLabel + ")?", options: .dotMatchesLineSeparators),
                 privateKey),
        // Password in URL userinfo: scheme://user:password@host, slashes possibly JSON-escaped.
        // `'` is legal in userinfo; `"` is not (it must be %22), so a raw `"` ends the URL.
        .pattern(regex(#"(?i)\b([a-z][a-z0-9+.-]{0,31}\x1F?:(?:\x1F?\\*/){2}(?:[^\s/:@"\\]|\\.)*:)(?:[^\s/"\\]|\\.)*@"#),
                 "$1\(generic)@"),
        // Authorization headers, keeping a plain scheme word.
        .value(regex(#"(?i)\b(?:«proxy-»\x1F?)?«authorization»"# + separator(":") +
                     #"(?:(?:bearer|basic|token|digest)[ \t\x1F]+)?"#), .header),
        .value(regex(#"(?i)\b(?:«set-cookie»|«cookie»|«x-api-key»|«x-auth-token»)"# + separator(":")), .header),
        // A bearer token anywhere else (must contain a digit, so "bearer of news" survives).
        .pattern(regex(#"(?i)\b(«bearer»[ \t\x1F]+)(?=[A-Za-z._~+/=\x1F-]*[0-9])[A-Za-z0-9._~+/=\x1F-]{8,}"#), "$1\(generic)"),
        // key=value, key: value, "key": "value", 'key' => 'value'. A name right after "/" is a file path
        // ("/etc/passwd: Permission denied"), not a key.
        .value(regex(#"(?i)(?<!/)(?:"# + secretKeyNames + ")" + separator("(?:=>|[:=])")), .word),
        // Options followed by a separate value: --password hunter2, --db-password x. A next
        // option is not a value. A match starts at the first dash of a run, so that a long ruler
        // of dashes is read once and not once for each dash. The part of the name before the secret
        // word may hold one soft break; with any number, long output would take minutes.
        .value(regex(#"(?i)(?<!-)(?<!-\x1F)-\x1F?-[A-Za-z0-9_-]*?(?:\x1F[A-Za-z0-9_-]*?)??(?:"# + secretKeyNames + #")[ \t\x1F]+(?![-\s\x1F])"#), .word),
        // Well-known token formats that are secrets on their own.
        .pattern(regex([
            #"\b(?:«AKIA»|«ASIA»)(?:\x1F?[0-9A-Z]){16}\b"#,             // AWS access key ID
            #"\b«gh»\x1F?[pousr]\x1F?_[A-Za-z0-9\x1F]{36,}"#,           // GitHub tokens
            #"\b«github_pat_»[A-Za-z0-9_\x1F]{22,}"#,                   // GitHub fine-grained PAT
            #"\b«glpat-»[A-Za-z0-9_\x1F-]{20,}"#,                       // GitLab PAT
            #"\b«xox»\x1F?[abposr]\x1F?-[A-Za-z0-9\x1F-]{10,}"#,        // Slack
            #"\b«sk-»[A-Za-z0-9_\x1F-]{20,}"#,                          // OpenAI/Anthropic-style keys
            #"\b(?:«rk»|«sk»)\x1F?_\x1F?(?:«live_»|«test_»)[A-Za-z0-9\x1F]{16,}"#, // Stripe
            #"\b«AIza»(?:\x1F?[0-9A-Za-z_-]){35}"#,                     // Google API key
            #"\b«tskey-»[A-Za-z0-9_\x1F-]{10,}"#,                       // Tailscale
            #"\b«eyJ»[A-Za-z0-9_\x1F-]{8,}\.\x1F?«eyJ»[A-Za-z0-9_\x1F-]{8,}\.[A-Za-z0-9_\x1F-]*"#, // JWT
        ].joined(separator: "|")), generic),
    ]

    /// The patterns are constants covered by tests; a typo should fail loudly.
    private static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: allowingBreaks(in: pattern), options: options)
    }

    /// Puts an optional soft break between the characters of each word in «».
    private static func allowingBreaks(in pattern: String) -> String {
        pattern.components(separatedBy: "«").enumerated().map { index, part in
            guard index > 0, let end = part.firstIndex(of: "»") else { return part }
            let word = part[..<end].map { String($0) }.joined(separator: #"\x1F?"#)
            return word + part[part.index(after: end)...]
        }.joined()
    }

    static func redact(_ text: String) -> String {
        guard TerminalPlainText.isNeeded(for: text) else { return applyRules(to: text) }
        let plain = String(decoding: TerminalPlainText.units(of: text), as: UTF16.self)
        return applyRules(to: plain).replacingOccurrences(of: "\u{1F}", with: "\n", options: .literal)
    }

    private static func applyRules(to text: String) -> String {
        rules.reduce(text) { output, rule in
            switch rule {
            case let .pattern(regex, template):
                let range = NSRange(location: 0, length: (output as NSString).length)
                return regex.stringByReplacingMatches(in: output, range: range, withTemplate: template)
            case let .value(regex, kind):
                return redactValues(in: output, after: regex, kind: kind)
            }
        }
    }

    // MARK: - Value scanning (UTF-16 code units, the same indices NSRegularExpression uses)

    private static let backslash = UInt16(UInt8(ascii: "\\"))
    private static let doubleQuote = UInt16(UInt8(ascii: "\""))
    private static let singleQuote = UInt16(UInt8(ascii: "'"))
    private static let openBrace = UInt16(UInt8(ascii: "{"))
    private static let openBracket = UInt16(UInt8(ascii: "["))
    private static let markers = [Array(generic.utf16), Array(privateKey.utf16)]

    private static func redactValues(in text: String, after prefix: NSRegularExpression, kind: ValueKind) -> String {
        let chars = Array(text.utf16)
        let matches = prefix.matches(in: text, range: NSRange(location: 0, length: chars.count))
        guard !matches.isEmpty else { return text }

        var output: [UInt16] = []
        output.reserveCapacity(chars.count)
        var copied = 0
        var quotes = QuoteTracker()
        // Line facts and enclosing-string ends are cached across matches so a long line
        // with many matches is scanned (and JSON-parsed) once, not once per match.
        var lineStart = 0
        var lineEnd = -1
        var lineIsJSON: Bool?
        var outerCache: Int?
        for match in matches where match.range.location >= copied {
            let nameStart = match.range.location
            let start = nameStart + match.range.length
            quotes.advance(to: start, in: chars)
            if start > lineEnd {
                lineStart = (chars[..<start].lastIndex(where: isNewline) ?? -1) + 1
                lineEnd = chars[start...].firstIndex(where: isNewline) ?? chars.count
                lineIsJSON = nil
                outerCache = nil
            }
            // Rule 3: string context is certain only when no quote precedes the value on this
            // line, or the line is JSON (where the tracker follows JSON quoting exactly).
            var certain = !quotes.sawQuoteOnLine
            if !certain {
                if lineIsJSON == nil { lineIsJSON = parsesAsJSON(chars[lineStart..<lineEnd]) }
                certain = lineIsJSON == true
            }
            var outerEnd = lineEnd
            if certain, quotes.inString {
                if let cached = outerCache, start <= cached {
                    outerEnd = cached
                } else {
                    outerEnd = closingQuote(doubleQuote, in: chars, from: start, to: lineEnd) ?? lineEnd
                    outerCache = outerEnd
                }
            }
            let quotable = isQuotedName(chars, from: nameStart, to: start) || (kind == .word && certain)
            guard let value = valueRange(in: chars, from: start, outerEnd: outerEnd, quotable: quotable,
                                         stopAtSpace: kind == .word && certain) else { continue }
            output += chars[copied..<value.lowerBound]
            output += generic.utf16
            copied = value.upperBound
        }
        output += chars[copied...]
        return String(decoding: output, as: UTF16.self)
    }

    /// The range to replace for a value starting at `start`, or nil when there is nothing
    /// to redact (empty, or exactly a marker). `outerEnd` is where the enclosing string
    /// closes when that is certain, else the line end. `quotable` says whether a leading
    /// quote opens a quoted value; `stopAtSpace` whether an unquoted value ends at a space.
    private static func valueRange(
        in s: [UInt16], from start: Int, outerEnd: Int, quotable: Bool, stopAtSpace: Bool
    ) -> Range<Int>? {
        var range = start..<outerEnd
        var i = start
        while i < outerEnd, s[i] == backslash { i += 1 }
        if quotable, i < outerEnd, isQuote(s[i]) {
            // An escaped quote opens a string nested inside the enclosing one, and its escaped
            // quotes are part of it (rule 2), so it runs to outerEnd. A plain quoted value
            // loses only its contents when its closing quote comes before outerEnd; an
            // unterminated one runs to outerEnd.
            if (i - start).isMultiple(of: 2), let close = closingQuote(s[i], in: s, from: i + 1, to: outerEnd) {
                range = i + 1..<close
            }
        } else if stopAtSpace, start < outerEnd, s[start] != openBrace, s[start] != openBracket,
                  let space = s[start..<outerEnd].firstIndex(where: isSpace) {
            // A word value that opens an object or array has no clear end (rule 1).
            range = start..<space
        }
        if range.isEmpty || markers.contains(where: { s[range].elementsEqual($0) }) { return nil }
        return range
    }

    /// Whether the matched name is a quoted key: the separator holds a quote, and the same
    /// quote opens the name (skipping a longer-name prefix such as `"db_password"`) at a key
    /// boundary: line or row start, whitespace, `{`, `[`, `(`, `,` or a backslash (an escaped key).
    private static func isQuotedName(_ s: [UInt16], from nameStart: Int, to end: Int) -> Bool {
        guard let quote = s[nameStart..<end].first(where: isQuote) else { return false }
        var k = nameStart - 1
        while k >= 0, isNameCharacter(s[k]) { k -= 1 }
        guard k >= 0, s[k] == quote else { return false }
        return k == 0 || isSpace(s[k - 1]) || isNewline(s[k - 1]) || s[k - 1] == TerminalPlainText.softBreak
            || "{[(,\\".utf16.contains(s[k - 1])
    }

    private static func parsesAsJSON(_ line: ArraySlice<UInt16>) -> Bool {
        let data = Data(String(decoding: line, as: UTF16.self).utf8)
        return (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) != nil
    }

    /// The first `quote` in `from..<to` preceded by an even number of backslashes. Inside a
    /// single-quoted shell string, the `'\''` idiom is an escaped quote, not a close.
    private static func closingQuote(_ quote: UInt16, in s: [UInt16], from: Int, to: Int) -> Int? {
        var run = 0
        var j = from
        while j < to {
            if s[j] == backslash {
                run += 1
            } else {
                if s[j] == quote, run.isMultiple(of: 2) {
                    guard isShellQuoteEscape(s, at: j), j + 3 < to else { return j }
                    j += 3
                }
                run = 0
            }
            j += 1
        }
        return nil
    }

    /// `'\''` at `j`: close a single-quoted string, an escaped quote, reopen it.
    private static func isShellQuoteEscape(_ s: [UInt16], at j: Int) -> Bool {
        j + 3 < s.count && s[j] == singleQuote && s[j + 1] == backslash && s[j + 2] == singleQuote
            && s[j + 3] == singleQuote
    }

    private static func isQuote(_ c: UInt16) -> Bool { c == doubleQuote || c == singleQuote }
    private static func isNewline(_ c: UInt16) -> Bool { c == 10 || c == 13 }
    private static func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 }
    private static func isNameCharacter(_ c: UInt16) -> Bool {
        (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) || "_.-".utf16.contains(c)
    }

    /// Tracks, left to right, whether a position is inside a double-quoted string on its
    /// line (rule 2) and whether any quote character has appeared on the line. The string
    /// state is used only on lines that parse as JSON (rule 3), where it is exact.
    /// Positions must be advanced in increasing order.
    private struct QuoteTracker {
        private(set) var sawQuoteOnLine = false
        private(set) var inString = false
        private var position = 0
        private var run = 0

        mutating func advance(to target: Int, in s: [UInt16]) {
            while position < target {
                let c = s[position]
                if DiagnosticsRedactor.isNewline(c) {
                    inString = false
                    sawQuoteOnLine = false
                    run = 0
                } else if c == DiagnosticsRedactor.backslash {
                    run += 1
                } else {
                    if DiagnosticsRedactor.isQuote(c) {
                        sawQuoteOnLine = true
                        if c == DiagnosticsRedactor.doubleQuote, run.isMultiple(of: 2) { inString.toggle() }
                    }
                    run = 0
                }
                position += 1
            }
        }
    }
}
