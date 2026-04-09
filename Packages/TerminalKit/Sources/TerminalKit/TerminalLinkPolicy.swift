import Foundation

public enum TerminalLinkHandlingMode: String, CaseIterable, Sendable {
    case off
    case automatic
    case confirmAll
}

public enum TerminalLinkAction: Equatable, Sendable {
    case ignore
    case open(URL)
    case confirm(URL)
}

public enum TerminalLinkPolicy {
    private static let supportedSchemes: Set<String> = ["http", "https", "ssh", "ftp", "ftps"]

    public static func action(for link: String, mode: TerminalLinkHandlingMode) -> TerminalLinkAction {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased() else {
            return .ignore
        }
        guard supportedSchemes.contains(scheme) else {
            return .ignore
        }

        switch mode {
        case .off:
            return .ignore
        case .automatic:
            switch scheme {
            case "http", "https":
                return .open(url)
            default:
                return .confirm(url)
            }
        case .confirmAll:
            return .confirm(url)
        }
    }
}
