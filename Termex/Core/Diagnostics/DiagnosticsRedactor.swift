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

    /// `--name ` for an option whose next argument is a secret.
    private static let optionName = "(?i)(--(?:\(secretKeyNames))[ \\t]+)"

    /// The `: "` between a header name (plain or a JSON-escaped key) and its value. Atomic,
    /// so a second pass cannot re-split an already redacted `Bearer <redacted>`.
    private static let headerSeparator = #"(?>\\?["']?[ \t]*:[ \t]*\\?["']?)"#

    /// Header values run to the end of the line, stopping only at a closing quote, so a
    /// header inside `-H '...'` or a JSON string keeps its quote. `="..."` segments
    /// (quoted cookie values, Digest parameters) are part of the value.
    private static let headerValue =
        #"(?!<redacted)(?:=(?:"(?![\s,;}\]])[^"\r\n]*"|'(?![\s,;}\]])[^'\r\n]*')|"# +
        #"[^\r\n'"\\]|["'](?![\s,;}\]\\]|\z)|\\(?!["']))+"#

    /// Unquoted values stop at whitespace, at a quote or separator that closes something
    /// (followed by whitespace, a quote, backslash, bracket, separator or the end), and at
    /// a separator followed by the next `name=` (`a=1,b=2`, `?token=x&y=1`). Any other
    /// quote, separator or backslash is inside the value (`O'Brien`, `ab,cd`, `p\w`).
    private static let unquotedValue = #"(?!<redacted|\\?["'])(?:[^\s"'\\,;}\]&]|[,;}\]&](?!"# +
        #"[\s"'\\{}\[\],;&]|\z|[\w.-]+[=:])|["'](?![\s,;}\]\\]|\z)|\\(?!["']))+"#

    private static let rules: [(regex: NSRegularExpression, template: String)] = [
        // PEM private key blocks, including ones cut off before the END line.
        (#"(?s)-----BEGIN [A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----.*?(?:-----END [A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----|\z)"#,
         privateKey),
        // Password in URL userinfo: scheme://user:password@host (user may be empty).
        (#"(?i)\b([a-z][a-z0-9+.-]{0,31}://[^\s/:@]*:)[^\s/]*@"#, "$1\(generic)@"),
        // Authorization and Proxy-Authorization headers, keeping any scheme word.
        (#"(?i)(authorization(?>"# + headerSeparator + #"(?:(?:bearer|basic|token|digest)[ \t]+)?))"# + headerValue,
         "$1\(generic)"),
        // A bearer token anywhere else (must contain a digit, so "bearer of news" survives).
        (#"(?i)\b(bearer[ \t]+)(?=[A-Za-z._~+/=-]*[0-9])[A-Za-z0-9._~+/=-]{8,}"#, "$1\(generic)"),
        // Credential headers.
        (#"(?i)\b(cookie|set-cookie|x-api-key|x-auth-token)("# + headerSeparator + ")" + headerValue,
         "$1$2\(generic)"),
        // key=value, key: value and "key": "value". A name right after "/" is a file path
        // ("/etc/passwd: Permission denied"), not a key. Only the characters inside quotes
        // are replaced; an unterminated quote is redacted to the end of the line.
        (keyAssignment + #""(?:[^"\\\r\n]|\\.)*""#, "$1$2\"\(generic)\""),
        (keyAssignment + #"\\"(?:(?!\\")[^\r\n])*\\""#, #"$1$2\\"\#(generic)\\""#),
        (keyAssignment + #"'[^'\r\n]*'"#, "$1$2'\(generic)'"),
        (keyAssignment + #"(\\?["'])(?!<redacted)[^\r\n]*"#, "$1$2$3\(generic)"),
        (keyAssignment + unquotedValue, "$1$2\(generic)"),
        // Options followed by a separate value: --password hunter2, --token "a b"
        (optionName + #"(["'])(?!<redacted)[^\r\n]*?\2"#, "$1$2\(generic)$2"),
        (optionName + #"(["'])(?!<redacted)[^\r\n]*"#, "$1$2\(generic)"),
        (optionName + "(?!-)" + unquotedValue, "$1\(generic)"),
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
