/// Quotes text that becomes one word of a remote shell command.
enum ShellQuoting {
    /// One single-quoted word that sh, bash, zsh, csh and fish all read as `value`.
    ///
    /// It walks unicode scalars, because a quote and a combining mark after it are one `Character`,
    /// and a search for the quote as a character misses it. The backslash stands outside the
    /// quotes too: fish reads `\\` and `\'` as escapes inside them, the other shells do not.
    static func quote(_ value: String) -> String {
        var word = "'"
        for scalar in value.unicodeScalars {
            switch scalar {
            case "'":
                word += "'\"'\"'"
            case "\\":
                word += "'\\\\'"
            default:
                word.unicodeScalars.append(scalar)
            }
        }
        return word + "'"
    }
}
