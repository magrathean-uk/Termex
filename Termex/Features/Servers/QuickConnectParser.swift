import Foundation

struct QuickConnectRequest: Equatable {
    let username: String?
    let hostname: String
    let port: Int?
}

enum QuickConnectParser {
    static func parse(_ rawInput: String) -> QuickConnectRequest? {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }

        if input.lowercased().hasPrefix("ssh://"),
           let components = URLComponents(string: input),
           let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
           !host.isEmpty
        {
            return QuickConnectRequest(
                username: normalized(components.user),
                hostname: host,
                port: components.port
            )
        }

        let userSplit = input.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let username = userSplit.count == 2 ? normalized(String(userSplit[0])) : nil
        let hostAndPort = String(userSplit.count == 2 ? userSplit[1] : userSplit[0])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hostAndPort.isEmpty else { return nil }

        let host: String
        let port: Int?
        if let colon = hostAndPort.lastIndex(of: ":") {
            host = String(hostAndPort[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
            let portString = String(hostAndPort[hostAndPort.index(after: colon)...])
            port = Int(portString)
        } else {
            host = hostAndPort
            port = nil
        }

        guard !host.isEmpty else { return nil }
        if let port, !(1..<65_536).contains(port) {
            return nil
        }
        return QuickConnectRequest(username: username, hostname: host, port: port)
    }

    private static func normalized(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}
