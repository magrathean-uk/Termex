import Foundation

/// Scrubs known secret formats from text before it goes into a diagnostics archive.
///
/// Self-delimiting formats (PEM blocks, URL passwords, bare bearer tokens, known token
/// shapes) are replaced by regex. For named values (`key=value`, `--key value`, credential
/// headers) a regex finds where the value starts and `valueRange` decides where it ends:
///
/// 1. Never leak beats keeping structure. Where a value's end is ambiguous, redact more:
///    to the closing quote of the enclosing quoted string, else to the end of the line.
/// 2. A quote ends a value only when preceded by an even number of backslashes (zero
///    included); a quote after an odd number is part of the value, at any JSON depth.
/// 3. String context is trusted only when it is certain (D23): the line has no quote
///    before the name, or the whole line parses as JSON. Then a value inside a quoted
///    string runs at most to that string's closing quote. Otherwise (a stray or unbalanced
///    quote, a shell-quoted command) the value runs to the end of the line.
/// 4. A quoted name (`"Cookie": "..."`, `'password' => '...'`) makes a quoted value that
///    string, ended by rule 2, whatever the line around it. Otherwise a header value
///    (Cookie, Set-Cookie, Authorization, Proxy-Authorization, X-API-Key, X-Auth-Token)
///    runs to the enclosing string's closing quote under rule 3, else to the end of the
///    line, even when it starts with a quote.
/// 5. A value is skipped as already redacted only when it is exactly a marker.
///
/// Every replacement is a marker that no rule touches again, so redaction is idempotent.
enum DiagnosticsRedactor {
    static let generic = "<redacted>"
    static let privateKey = "<redacted-private-key>"

    /// Key names whose value is a secret, matched at the end of a longer name too
    /// (`AWS_SECRET_ACCESS_KEY`, `GITHUB_TOKEN`, `accessToken`, `db_password`).
    private static let secretKeyNames =
        #"password|passwd|passphrase|secret|token|api[-_]?key|access[-_]?key|secret[-_]?key|private[-_]?key"#

    /// The end of a key or header name: an optional closing quote (escaped to any JSON
    /// depth), then one of `marks` and spaces.
    private static func separator(_ marks: String) -> String { #"\\*["']?[ \t]*"# + marks + #"[ \t]*"# }

    private enum ValueKind {
        /// Ends at whitespace, at the enclosing string's closing quote, or at the line end.
        case word
        /// Ends at the enclosing string's closing quote (when certain), or at the line end.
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
        .pattern(regex(#"-----BEGIN [A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----(?:[^"\\-]+|\\.|-(?!----END ))*+"# +
                       #"(?:-----END [A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----)?"#, options: .dotMatchesLineSeparators),
                 privateKey),
        // Password in URL userinfo: scheme://user:password@host, slashes possibly JSON-escaped.
        // `'` is legal in userinfo; `"` is not (it must be %22), so a raw `"` ends the URL.
        .pattern(regex(#"(?i)\b([a-z][a-z0-9+.-]{0,31}:(?:\\*/){2}(?:[^\s/:@"\\]|\\.)*:)(?:[^\s/"\\]|\\.)*@"#),
                 "$1\(generic)@"),
        // Authorization headers, keeping a plain scheme word.
        .value(regex(#"(?i)\b(?:proxy-)?authorization"# + separator(":") +
                     #"(?:(?:bearer|basic|token|digest)[ \t]+)?"#), .header),
        .value(regex(#"(?i)\b(?:set-cookie|cookie|x-api-key|x-auth-token)"# + separator(":")), .header),
        // A bearer token anywhere else (must contain a digit, so "bearer of news" survives).
        .pattern(regex(#"(?i)\b(bearer[ \t]+)(?=[A-Za-z._~+/=-]*[0-9])[A-Za-z0-9._~+/=-]{8,}"#), "$1\(generic)"),
        // key=value, key: value, "key": "value", 'key' => 'value'. A name right after "/" is a file path
        // ("/etc/passwd: Permission denied"), not a key.
        .value(regex(#"(?i)(?<!/)(?:"# + secretKeyNames + ")" + separator("(?:=>|[:=])")), .word),
        // Options followed by a separate value: --password hunter2, --db-password x. A next
        // option is not a value.
        .value(regex(#"(?i)--[A-Za-z0-9_-]*?(?:"# + secretKeyNames + #")[ \t]+(?![-\s])"#), .word),
        // Well-known token formats that are secrets on their own.
        .pattern(regex([
            #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#,                          // AWS access key ID
            #"\bgh[pousr]_[A-Za-z0-9]{36,}"#,                           // GitHub tokens
            #"\bgithub_pat_[A-Za-z0-9_]{22,}"#,                         // GitHub fine-grained PAT
            #"\bglpat-[A-Za-z0-9_-]{20,}"#,                             // GitLab PAT
            #"\bxox[abposr]-[A-Za-z0-9-]{10,}"#,                        // Slack
            #"\bsk-[A-Za-z0-9_-]{20,}"#,                                // OpenAI/Anthropic-style keys
            #"\b[rs]k_(?:live|test)_[A-Za-z0-9]{16,}"#,                 // Stripe
            #"\bAIza[0-9A-Za-z_-]{35}"#,                                // Google API key
            #"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*"#, // JWT
        ].joined(separator: "|")), generic),
    ]

    /// The patterns are constants covered by tests; a typo should fail loudly.
    private static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    static func redact(_ text: String) -> String {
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
        var outer: (quote: UInt16, end: Int)?
        for match in matches where match.range.location >= copied {
            let nameStart = match.range.location
            let start = nameStart + match.range.length
            _ = quotes.state(at: nameStart, in: chars)
            let quoteBeforeName = quotes.sawQuoteOnLine
            var enclosing = quotes.state(at: start, in: chars)
            if start > lineEnd {
                lineStart = (chars[..<start].lastIndex(where: isNewline) ?? -1) + 1
                lineEnd = chars[start...].firstIndex(where: isNewline) ?? chars.count
                lineIsJSON = nil
                outer = nil
            }
            // Rule 3: string context from the tracker is certain only on a line with no quote
            // before the name, or on a line that is JSON.
            var certain = !quoteBeforeName
            if !certain {
                if lineIsJSON == nil { lineIsJSON = parsesAsJSON(chars[lineStart..<lineEnd]) }
                certain = lineIsJSON == true
            }
            if !certain { enclosing = nil }
            var outerEnd = lineEnd
            if let quote = enclosing {
                if let cached = outer, cached.quote == quote, start <= cached.end {
                    outerEnd = cached.end
                } else {
                    outerEnd = closingQuote(quote, in: chars, from: start, to: lineEnd) ?? lineEnd
                    outer = (quote, outerEnd)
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

    /// Whether the matched name is quoted: the separator holds a quote, and the same quote
    /// (possibly escaped) opens the name, skipping any longer-name prefix (`"db_password"`).
    private static func isQuotedName(_ s: [UInt16], from nameStart: Int, to end: Int) -> Bool {
        guard let quote = s[nameStart..<end].first(where: isQuote) else { return false }
        var k = nameStart - 1
        while k >= 0, isNameCharacter(s[k]) { k -= 1 }
        return k >= 0 && s[k] == quote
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

    /// Tracks, left to right, whether a position is inside a quoted string on its line,
    /// using rule 2. A `'` opens a string only at a token boundary, so apostrophes in
    /// prose ("don't") are not strings. Positions must be queried in increasing order.
    private struct QuoteTracker {
        /// Whether a quote opened or closed a string earlier on the current line.
        private(set) var sawQuoteOnLine = false
        private var position = 0
        private var open: UInt16?
        private var run = 0
        private var previous: UInt16?

        mutating func state(at target: Int, in s: [UInt16]) -> UInt16? {
            while position < target {
                let c = s[position]
                if DiagnosticsRedactor.isNewline(c) {
                    open = nil
                    run = 0
                    sawQuoteOnLine = false
                } else if c == DiagnosticsRedactor.backslash {
                    run += 1
                } else {
                    if DiagnosticsRedactor.isQuote(c), run.isMultiple(of: 2) {
                        if let quote = open {
                            if quote == c {
                                sawQuoteOnLine = true
                                if DiagnosticsRedactor.isShellQuoteEscape(s, at: position), position + 3 < target {
                                    position += 3
                                } else {
                                    open = nil
                                }
                            }
                        } else if c == DiagnosticsRedactor.doubleQuote || opensString(after: previous) {
                            open = c
                            sawQuoteOnLine = true
                        }
                    }
                    run = 0
                }
                previous = c
                position += 1
            }
            return open
        }

        private func opensString(after c: UInt16?) -> Bool {
            guard let c else { return true }
            return DiagnosticsRedactor.isSpace(c) || DiagnosticsRedactor.isNewline(c) || "=:([{,".utf16.contains(c)
        }
    }
}
