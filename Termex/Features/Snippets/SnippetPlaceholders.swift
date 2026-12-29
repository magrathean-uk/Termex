import Foundation

/// Parses and fills `{{name}}` placeholders in snippet commands so a single
/// snippet can be reused across hosts/contexts (e.g. `tail -f {{logfile}}`).
/// Pure and deterministic — unit-tested independently of the UI.
///
/// A name has letters, digits, spaces, hyphens and underscores only. Everything else between double braces
/// belongs to the command, such as the template in `docker ps --format '{{.Names}}'`. A template that looks
/// like a name is written with a backslash: `\{{end}}` is sent as `{{end}}`.
enum SnippetPlaceholders {
    /// Ordered, de-duplicated placeholder names found in `command`. Names are
    /// trimmed; `{{ host }}` and `{{host}}` collapse to one "host".
    static func names(in command: String) -> [String] {
        var ordered: [String] = []
        for case .placeholder(let name) in parts(of: command) where !ordered.contains(name) {
            ordered.append(name)
        }
        return ordered
    }

    /// The command as it is sent: every `{{name}}` becomes its value, and an escaped one loses its backslash.
    /// Missing values are left blank, never left as literal braces. Apply it once only, because a value can
    /// contain braces too.
    static func substitute(_ command: String, values: [String: String]) -> String {
        parts(of: command).map { part in
            switch part {
            case .text(let text): text
            case .placeholder(let name): values[name] ?? ""
            }
        }.joined()
    }

    /// Names whose value contains a line break. A line break typed into a value
    /// would act as Enter on the remote shell, so such values are rejected.
    static func namesWithLineBreaks(in values: [String: String]) -> [String] {
        values.filter { $0.value.contains(where: \.isNewline) }.keys.sorted()
    }

    static func hasPlaceholders(_ command: String) -> Bool {
        !names(in: command).isEmpty
    }

    private enum Part {
        case text(String)
        case placeholder(String)
    }

    private static func parts(of command: String) -> [Part] {
        // Both ordinary and escaped placeholders need an opening brace.
        guard command.utf8.contains(0x7B) else { return command.isEmpty ? [] : [.text(command)] }
        let characters = Array(command)
        var parts: [Part] = []
        var text = ""
        var i = 0
        while i < characters.count {
            if characters[i] == "\\", let (_, end) = placeholder(in: characters, at: i + 1) {
                text += String(characters[(i + 1)..<end])
                i = end
            } else if let (name, end) = placeholder(in: characters, at: i) {
                if !text.isEmpty { parts.append(.text(text)) }
                text = ""
                parts.append(.placeholder(name))
                i = end
            } else {
                text.append(characters[i])
                i += 1
            }
        }
        if !text.isEmpty { parts.append(.text(text)) }
        return parts
    }

    /// The placeholder that starts at `start`, and the index after it.
    private static func placeholder(in characters: [Character], at start: Int) -> (name: String, end: Int)? {
        guard start + 1 < characters.count, characters[start] == "{", characters[start + 1] == "{" else { return nil }
        var close = start + 2
        while close < characters.count, isNameCharacter(characters[close]) { close += 1 }
        guard close + 1 < characters.count, characters[close] == "}", characters[close + 1] == "}" else { return nil }
        let name = String(characters[(start + 2)..<close]).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : (name, close + 2)
    }

    private static func isNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == " " || character == "-" || character == "_"
    }
}
