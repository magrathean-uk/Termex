import Foundation

/// Makes text from a server safe to show. A file name can hold characters that reorder, hide or break the text
/// around them, so that one file looks like another. They are shown as escapes. Use this for display only:
/// operations need the real name.
enum RemoteNameDisplay {
    static func name(_ raw: String) -> String {
        escaped(raw, keepsLineBreaks: false)
    }

    /// For messages, which can hold a name or a server's own words. Line breaks stay.
    static func message(_ raw: String) -> String {
        escaped(raw, keepsLineBreaks: true)
    }

    private static func escaped(_ raw: String, keepsLineBreaks: Bool) -> String {
        var result = String.UnicodeScalarView()
        var previous: Unicode.Scalar?
        for scalar in raw.unicodeScalars {
            if mustEscape(scalar, after: previous), !(keepsLineBreaks && scalar == "\n") {
                result.append(contentsOf: "\\u{\(String(scalar.value, radix: 16, uppercase: true))}".unicodeScalars)
            } else {
                result.append(scalar)
            }
            previous = scalar
        }
        return String(result)
    }

    private static func mustEscape(_ scalar: Unicode.Scalar, after previous: Unicode.Scalar?) -> Bool {
        // Emoji and some scripts need the joiners. After an ASCII character, or at the start, they are only hidden.
        if scalar == "\u{200C}" || scalar == "\u{200D}" {
            return previous?.isASCII ?? true
        }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator:
            return true
        default:
            return false
        }
    }
}
