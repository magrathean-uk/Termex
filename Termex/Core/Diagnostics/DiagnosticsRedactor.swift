import Foundation

/// Scrubs known secret formats from text before it goes into a diagnostics archive.
///
/// Rules run in order; each one replaces only the secret part of a match so the
/// surrounding context stays readable. Every replacement is a fixed marker that no
/// rule matches again, so redaction is idempotent.
enum DiagnosticsRedactor {
    static let generic = "<redacted>"
    static let privateKey = "<redacted-private-key>"

    /// Key names whose value is a secret, matched at the end of a longer name too
    /// (`AWS_SECRET_ACCESS_KEY`, `GITHUB_TOKEN`, `accessToken`, `db_password`).
    private static let secretKeyNames =
        #"password|passwd|passphrase|secret|token|api[-_]?key|access[-_]?key|secret[-_]?key|private[-_]?key"#

    /// `name`, then an optional (possibly JSON-escaped) closing quote, then `:` or `=`.
    private static let keyAssignment =
        "(?i)(?<!/)(\(secretKeyNames))(\\\\?[\"']?[ \\t]*[:=][ \\t]*)"

    /// Characters that end an unquoted value: whitespace, quotes, backslash (a JSON-escaped
    /// quote follows) and the usual separators, so `a=1,b=2` and `{"k":1}` keep their shape.
    private static let unquotedValue = #"(?![\\"'<])[^\s"'\\,;}\]&]+"#

    /// Header values: from the value start to the end of the line or the closing quote.
    /// The prefix before it is atomic, so a second pass cannot re-split an already
    /// redacted `Bearer <redacted>` into a shorter prefix and a new "value".
    private static let headerValue = #"(?!<redacted)[^\r\n'"\\]+"#

    private static let rules: [(regex: NSRegularExpression, template: String)] = [
        // PEM private key blocks, including ones cut off before the END line.
        (#"(?s)-----BEGIN [A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----.*?(?:-----END [A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----|\z)"#,
         privateKey),
        // Password in URL userinfo: scheme://user:password@host (user may be empty).
        (#"(?i)\b([a-z][a-z0-9+.-]{0,31}://[^\s/:@]*:)[^\s/]*@"#, "$1\(generic)@"),
        // Authorization and Proxy-Authorization headers, plain or as a (JSON-escaped) key,
        // with or without a scheme word. The opening quote and scheme are kept.
        (#"(?i)(authorization(?>\\?["']?[ \t]*:[ \t]*\\?["']?(?:(?:bearer|basic|token|digest)[ \t]+)?))"# + headerValue,
         "$1\(generic)"),
        // A bearer token anywhere else (must contain a digit, so "bearer of news" survives).
        (#"(?i)\b(bearer[ \t]+)(?=[A-Za-z._~+/=-]*[0-9])[A-Za-z0-9._~+/=-]{8,}"#, "$1\(generic)"),
        // Credential headers: the value up to the end of the line or its closing quote.
        (#"(?i)\b(cookie|set-cookie|x-api-key|x-auth-token)((?>\\?["']?[ \t]*:[ \t]*\\?["']?))"# + headerValue,
         "$1$2\(generic)"),
        // key=value, key: value and "key": "value". A name right after "/" is a file path
        // ("/etc/passwd: Permission denied"), not a key. Only the characters inside quotes
        // are replaced; an unterminated quote is redacted to the end of the line.
        (keyAssignment + #""(?:[^"\\\r\n]|\\.)*""#, "$1$2\"\(generic)\""),
        (keyAssignment + #"\\"(?:(?!\\")[^\r\n])*\\""#, #"$1$2\\"\#(generic)\\""#),
        (keyAssignment + #"'[^'\r\n]*'"#, "$1$2'\(generic)'"),
        (keyAssignment + #"(\\?["'])(?!<redacted)[^\r\n]*"#, "$1$2$3\(generic)"),
        (keyAssignment + unquotedValue, "$1$2\(generic)"),
        // Long options followed by a separate value: --password hunter2, --token "a b"
        (#"(?i)(--(?:password|passwd|passphrase|token|secret|api[-_]?key)[ \t]+)(["'])(?!<redacted)[^\r\n]*?\2"#,
         "$1$2\(generic)$2"),
        (#"(?i)(--(?:password|passwd|passphrase|token|secret|api[-_]?key)[ \t]+)(?!-)"# + unquotedValue,
         "$1\(generic)"),
        // Well-known token formats that are secrets on their own.
        ([
            #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#,                          // AWS access key ID
            #"\bgh[pousr]_[A-Za-z0-9]{36,}"#,                           // GitHub tokens
            #"\bgithub_pat_[A-Za-z0-9_]{22,}"#,                         // GitHub fine-grained PAT
            #"\bglpat-[A-Za-z0-9_-]{20,}"#,                             // GitLab PAT
            #"\bxox[abposr]-[A-Za-z0-9-]{10,}"#,                        // Slack
            #"\bsk-[A-Za-z0-9_-]{20,}"#,                                // OpenAI/Anthropic-style keys
            #"\b[rs]k_(?:live|test)_[A-Za-z0-9]{16,}"#,                 // Stripe
            #"\bAIza[0-9A-Za-z_-]{35}"#,                                // Google API key
            #"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*"#, // JWT
        ].joined(separator: "|"), generic),
    ].map { pattern, template in
        // The patterns are constants covered by tests; a typo should fail loudly.
        (try! NSRegularExpression(pattern: pattern), template)
    }

    static func redact(_ text: String) -> String {
        rules.reduce(text) { output, rule in
            let range = NSRange(output.startIndex..., in: output)
            return rule.regex.stringByReplacingMatches(in: output, range: range, withTemplate: rule.template)
        }
    }
}
