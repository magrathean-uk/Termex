import Foundation

struct QuickConnectRequest: Equatable {
    let username: String?
    let hostname: String
    /// `nil` only when the input omitted the port. An explicit but invalid port never reaches here.
    let port: Int?
    /// The input carried a password. It is never kept, so the user has to be told.
    var droppedPassword = false
}

enum QuickConnectInputError: Error, Equatable, LocalizedError {
    case empty
    case missingHost
    case invalidHost
    case missingUser
    case invalidUser
    case multipleAtSigns
    case unclosedBracket
    case unexpectedTextAfterBracket
    case emptyPort
    case nonNumericPort
    case portOutOfRange
    case invalidIPv6
    case ambiguousIPv6

    var errorDescription: String? {
        switch self {
        case .empty:
            return "Enter a target such as user@host or user@host:port."
        case .missingHost:
            return "The host is missing."
        case .invalidHost:
            return "The host contains characters that are not allowed."
        case .missingUser:
            return "Enter a user name."
        case .invalidUser:
            return "The user name must not contain spaces."
        case .multipleAtSigns:
            return "Use a single @ between the user and the host."
        case .unclosedBracket:
            return "The IPv6 address is missing its closing bracket."
        case .unexpectedTextAfterBracket:
            return "After the bracketed address, use only :port."
        case .emptyPort:
            return "The port is empty after the colon. Enter a number from 1 to 65535, or remove the colon to use port 22."
        case .nonNumericPort:
            return "The port must contain digits only, from 1 to 65535."
        case .portOutOfRange:
            return "The port must be between 1 and 65535."
        case .invalidIPv6:
            return "That is not a valid IPv6 address. To give a port, write [address]:port."
        case .ambiguousIPv6:
            return "This could be an IPv6 address or an address with a port. Put the address in brackets: [address] or [address]:port."
        }
    }
}

/// A fully validated destination: every field is resolved and safe to connect to.
struct QuickConnectTarget: Equatable {
    static let defaultPort = 22

    let username: String
    let hostname: String
    let port: Int

    /// Existing profiles match on hostname case-insensitively, user and port exactly.
    func matches(hostname otherHost: String, username otherUser: String, port otherPort: Int) -> Bool {
        let host = otherHost.trimmingCharacters(in: .whitespacesAndNewlines)
        return host.caseInsensitiveCompare(hostname) == .orderedSame
            && otherUser == username
            && otherPort == port
    }

    var displayAddress: String {
        let host = hostname.contains(":") ? "[\(hostname)]" : hostname
        return "\(username)@\(host):\(port)"
    }
}

enum QuickConnectParser {
    /// Lenient convenience: the request, or `nil` when the input is invalid.
    static func parse(_ rawInput: String) -> QuickConnectRequest? {
        try? evaluate(rawInput).get()
    }

    /// Parses typed or incoming input. Invalid ports are reported, never dropped.
    static func evaluate(_ rawInput: String) -> Result<QuickConnectRequest, QuickConnectInputError> {
        var input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return .failure(.empty) }

        var fromURL = false
        if input.lowercased().hasPrefix("ssh://") {
            fromURL = true
            input = String(input.dropFirst("ssh://".count))
            if let end = input.firstIndex(where: { "/?#".contains($0) }) {
                input = String(input[..<end])
            }
        }

        var userPart: String?
        var hostAndPort = input
        var droppedPassword = false
        if let at = input.lastIndex(of: "@") {
            // Before percent-decoding, because an encoded colon belongs to the user name.
            let userInfo = input[..<at].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard !userInfo[0].contains("@") else { return .failure(.multipleAtSigns) }
            userPart = String(userInfo[0])
            droppedPassword = userInfo.count > 1 && !userInfo[1].isEmpty
            hostAndPort = String(input[input.index(after: at)...])
        }

        var username = normalized(userPart)
        if fromURL, let decoded = username?.removingPercentEncoding {
            username = normalized(decoded)
        }

        let split = splitHostAndPort(hostAndPort.trimmingCharacters(in: .whitespacesAndNewlines))
        switch split {
        case let .failure(error):
            return .failure(error)
        case let .success((host, portText)):
            var port: Int?
            if let portText {
                switch validatePort(portText) {
                case let .success(value): port = value
                case let .failure(error): return .failure(error)
                }
            }
            return .success(QuickConnectRequest(
                username: username,
                hostname: host,
                port: port,
                droppedPassword: droppedPassword
            ))
        }
    }

    /// Reads the host field of a server form. A plain host and every IPv6 literal are taken as they
    /// are, also one that could be read as an address with a port; other text is a pasted destination.
    static func evaluateHostField(_ rawInput: String) -> Result<QuickConnectRequest, QuickConnectInputError> {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if isPlausibleHostname(input) || isIPv6Literal(input) {
            return .success(QuickConnectRequest(username: nil, hostname: input, port: nil))
        }
        return evaluate(input)
    }

    /// For showing a refused link again. It cuts from the first colon of the user part to the last
    /// "@", so that a password with a slash, which makes the link malformed, does not remain.
    static func removingPassword(from rawInput: String) -> String {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = input.range(of: "ssh://", options: [.anchored, .caseInsensitive])
        guard let at = input.lastIndex(of: "@"),
              let colon = input[(scheme?.upperBound ?? input.startIndex)..<at].firstIndex(of: ":")
        else { return input }
        return String(input[..<colon] + input[at...])
    }

    /// Validates the editable confirmation fields. An empty port field means the default port.
    static func resolve(
        username rawUser: String,
        hostname rawHost: String,
        portText rawPort: String
    ) -> Result<QuickConnectTarget, QuickConnectInputError> {
        let user = rawUser.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else { return .failure(.missingUser) }
        guard !user.contains(where: \.isWhitespace) else { return .failure(.invalidUser) }

        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        guard !host.isEmpty else { return .failure(.missingHost) }
        if host.contains(":") {
            guard isIPv6Literal(host) else { return .failure(.invalidIPv6) }
        } else {
            guard isPlausibleHostname(host) else { return .failure(.invalidHost) }
        }

        let portText = rawPort.trimmingCharacters(in: .whitespacesAndNewlines)
        let port: Int
        if portText.isEmpty {
            port = QuickConnectTarget.defaultPort
        } else {
            switch validatePort(portText) {
            case let .success(value): port = value
            case let .failure(error): return .failure(error)
            }
        }
        return .success(QuickConnectTarget(username: user, hostname: host, port: port))
    }

    // MARK: - Host and port

    private static func splitHostAndPort(_ value: String) -> Result<(String, String?), QuickConnectInputError> {
        guard !value.isEmpty else { return .failure(.missingHost) }

        if value.hasPrefix("[") {
            guard let close = value.firstIndex(of: "]") else { return .failure(.unclosedBracket) }
            let inside = String(value[value.index(after: value.startIndex)..<close])
            guard !inside.isEmpty else { return .failure(.missingHost) }
            guard isIPv6Literal(inside) else { return .failure(.invalidIPv6) }
            let rest = value[value.index(after: close)...]
            if rest.isEmpty { return .success((inside, nil)) }
            guard rest.hasPrefix(":") else { return .failure(.unexpectedTextAfterBracket) }
            return .success((inside, String(rest.dropFirst())))
        }

        let colonCount = value.filter { $0 == ":" }.count
        switch colonCount {
        case 0:
            guard isPlausibleHostname(value) else { return .failure(.invalidHost) }
            return .success((value, nil))
        case 1:
            let colon = value.firstIndex(of: ":")!
            let host = String(value[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty else { return .failure(.missingHost) }
            guard isPlausibleHostname(host) else { return .failure(.invalidHost) }
            return .success((host, String(value[value.index(after: colon)...])))
        default:
            // Bare IPv6 without a port.
            guard isIPv6Literal(value) else { return .failure(.invalidIPv6) }
            if looksLikeAddressPlusPort(value) { return .failure(.ambiguousIPv6) }
            return .success((value, nil))
        }
    }

    private static func validatePort(_ text: String) -> Result<Int, QuickConnectInputError> {
        guard !text.isEmpty else { return .failure(.emptyPort) }
        guard text.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else { return .failure(.nonNumericPort) }
        guard let value = Int(text), (1...65_535).contains(value) else { return .failure(.portOutOfRange) }
        return .success(value)
    }

    private static func isPlausibleHostname(_ host: String) -> Bool {
        guard !host.isEmpty else { return false }
        let forbidden = Set("/\\?#@[]:%")
        return !host.contains { $0.isWhitespace || $0.isNewline || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } || forbidden.contains($0) }
    }

    /// Valid IPv6 literal, with an optional `%zone` suffix.
    private static func isIPv6Literal(_ value: String) -> Bool {
        var address = value
        if let percent = value.firstIndex(of: "%") {
            address = String(value[..<percent])
            let zone = value[value.index(after: percent)...]
            guard !zone.isEmpty,
                  zone.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) })
            else { return false }
        }
        guard address.contains(":") else { return false }
        var storage = in6_addr()
        return address.withCString { inet_pton(AF_INET6, $0, &storage) } == 1
    }

    /// `2001:db8::1:2222` parses as an address, but dropping the last group still
    /// leaves a valid address, so it may equally mean `[2001:db8::1]:2222`.
    private static func looksLikeAddressPlusPort(_ value: String) -> Bool {
        guard !value.contains("%"), let colon = value.lastIndex(of: ":") else { return false }
        let tail = value[value.index(after: colon)...]
        guard !tail.isEmpty, tail.count <= 5, tail.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        return isIPv6Literal(String(value[..<colon]))
    }

    private static func normalized(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}
