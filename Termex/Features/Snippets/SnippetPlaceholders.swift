import Foundation

/// Parses and fills `{{name}}` placeholders in snippet commands so a single
/// snippet can be reused across hosts/contexts (e.g. `tail -f {{logfile}}`).
/// Pure and deterministic — unit-tested independently of the UI.
enum SnippetPlaceholders {
    /// Ordered, de-duplicated placeholder names found in `command`. Names are
    /// trimmed; `{{ host }}` and `{{host}}` collapse to one "host".
    static func names(in command: String) -> [String] {
        var ordered: [String] = []
        var seen = Set<String>()
        let scalars = Array(command)
        var i = 0
        while i < scalars.count - 1 {
            if scalars[i] == "{", scalars[i + 1] == "{" {
                if let close = closingIndex(in: scalars, from: i + 2) {
                    let raw = String(scalars[(i + 2)..<close]).trimmingCharacters(in: .whitespaces)
                    if !raw.isEmpty, !raw.contains("{"), !seen.contains(raw) {
                        seen.insert(raw)
                        ordered.append(raw)
                    }
                    i = close + 2
                    continue
                }
            }
            i += 1
        }
        return ordered
    }

    /// Replaces every `{{name}}` with its value. Missing values are left blank
    /// (an empty placeholder substitution), never left as literal braces.
    static func substitute(_ command: String, values: [String: String]) -> String {
        var result = ""
        let scalars = Array(command)
        var i = 0
        while i < scalars.count {
            if i < scalars.count - 1, scalars[i] == "{", scalars[i + 1] == "{",
               let close = closingIndex(in: scalars, from: i + 2) {
                let raw = String(scalars[(i + 2)..<close]).trimmingCharacters(in: .whitespaces)
                if !raw.isEmpty, !raw.contains("{") {
                    result += values[raw] ?? ""
                    i = close + 2
                    continue
                }
            }
            result.append(scalars[i])
            i += 1
        }
        return result
    }

    /// Names whose value contains a line break. A line break typed into a value
    /// would act as Enter on the remote shell, so such values are rejected.
    static func namesWithLineBreaks(in values: [String: String]) -> [String] {
        values.filter { $0.value.contains(where: \.isNewline) }.keys.sorted()
    }

    static func hasPlaceholders(_ command: String) -> Bool {
        !names(in: command).isEmpty
    }

    /// Index of the first character of the closing `}}` at or after `start`.
    private static func closingIndex(in scalars: [Character], from start: Int) -> Int? {
        var i = start
        while i < scalars.count - 1 {
            if scalars[i] == "}", scalars[i + 1] == "}" {
                return i
            }
            i += 1
        }
        return nil
    }
}
