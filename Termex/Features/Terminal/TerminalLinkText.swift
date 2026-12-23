import Foundation

/// Compares what the screen shows for a link with the address behind it. A program in the terminal chooses
/// both, so the text can name one site and the link can open another.
enum TerminalLinkText {
    /// True when a word in `text` looks like an address that is not `link`. Ordinary words never do, so a
    /// link such as "documentation" is no reason to ask.
    static func names(anotherAddressThan link: String, in text: String) -> Bool {
        let target = Address(link)
        return visible(text).split(whereSeparator: \.isWhitespace).contains { word in
            // Punctuation around an address belongs to the sentence, or to the address itself.
            let bare = word.trimmingCharacters(in: CharacterSet(charactersIn: "()<>[]{}\"'.,;:!"))
            return looksLikeAddress(bare)
                && !target.matches(Address(bare))
                && !target.matches(Address(String(word)))
        }
    }

    /// The text without characters that take no space, and with look-alike full-width forms as plain ones.
    private static func visible(_ text: String) -> String {
        let shown = text.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .format: false
            case .control: scalar.properties.isWhitespace
            default: true
            }
        }
        return String(String.UnicodeScalarView(shown)).precomposedStringWithCompatibilityMapping
    }

    /// A web address, or a bare host such as example.com/page, www.example.com:8080 or 192.0.2.1.
    private static func looksLikeAddress(_ word: String) -> Bool {
        if word.contains("://") { return true }
        var host = word.prefix { !"/?#".contains($0) }
        if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
        if let colon = host.lastIndex(of: ":"), host[colon...].dropFirst().allSatisfy(\.isNumber) {
            host = host[..<colon]
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, let last = labels.last, labels.allSatisfy({ !$0.isEmpty }) else { return false }
        return (last.count > 1 && last.allSatisfy(\.isLetter))
            || last.hasPrefix("xn--")
            || (labels.count == 4 && labels.allSatisfy { Int($0) != nil })
    }

    private struct Address {
        /// Lower case; nil when the text leaves it out, as people do.
        let scheme: String?
        /// Host, port and path. Only the host ignores case, and a slash at the end does not count.
        let rest: String

        init(_ text: String) {
            var remainder = text[...]
            if let separator = text.range(of: "://") {
                scheme = text[..<separator.lowerBound].lowercased()
                remainder = text[separator.upperBound...]
            } else {
                scheme = nil
            }
            let host = remainder.prefix { !"/?#".contains($0) }
            var rest = host.lowercased() + String(remainder[host.endIndex...])
            if rest.hasSuffix("/") { rest.removeLast() }
            self.rest = rest
        }

        func matches(_ other: Address) -> Bool {
            rest == other.rest && (other.scheme == nil || other.scheme == scheme)
        }
    }
}
