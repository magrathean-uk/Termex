import Foundation

/// Text a remote program put on the clipboard (OSC 52).
public struct TerminalClipboardWrite: Equatable, Sendable {
    public let text: String
    /// The pasteboard's change count right after the write; it tells whether anything was copied since.
    let changeCount: Int

    /// The start of the text on one line, for a notice.
    public var preview: String {
        let limit = 60
        let start = text.prefix(limit).split { character in
            character.isWhitespace || character.unicodeScalars.contains { $0.properties.generalCategory == .control }
        }
        let line = start.joined(separator: " ")
        return text.dropFirst(limit).isEmpty ? line : line + "…"
    }
}

/// What came of a remote program's request to set the clipboard. The app shows each one to the user.
public enum TerminalClipboardEvent: Equatable, Sendable {
    case wrote(TerminalClipboardWrite)
    /// Larger than `TerminalClipboardPolicy.maximumByteCount`; the clipboard is unchanged.
    case refusedTooLarge(byteCount: Int)
}

/// Decides about a remote program's request to set the clipboard.
public enum TerminalClipboardPolicy {
    public static let maximumByteCount = 1_000_000

    enum Decision: Equatable {
        case write(String)
        case refuseTooLarge(byteCount: Int)
        case ignore
    }

    /// `isVisible`: the user can see this terminal, and so the notice about the write.
    static func decide(content: Data, isVisible: Bool) -> Decision {
        // An empty request would only wipe what the user copied.
        guard isVisible, !content.isEmpty else { return .ignore }
        guard content.count <= maximumByteCount else { return .refuseTooLarge(byteCount: content.count) }
        // A server that does not use UTF-8 sends its own encoding; ISO Latin 1 reads any byte.
        guard let text = String(data: content, encoding: .utf8) ?? String(data: content, encoding: .isoLatin1) else {
            return .ignore
        }
        return .write(text)
    }
}
