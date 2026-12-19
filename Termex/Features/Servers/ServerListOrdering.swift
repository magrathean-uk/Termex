import Foundation

enum ServerListSortKey: String, CaseIterable {
    case name
    case host
    case recent

    var label: String {
        switch self {
        case .name: return "Name"
        case .host: return "Host"
        case .recent: return "Recent"
        }
    }

    var systemImage: String {
        switch self {
        case .name: return "textformat"
        case .host: return "network"
        case .recent: return "clock"
        }
    }
}

/// Pure ordering for the server list: pinned servers first, then the chosen
/// sort, then a case-insensitive search filter. Kept free of SwiftUI so it can
/// be unit-tested with plain `ServerProfile` instances.
enum ServerListOrdering {
    static func ordered(
        _ servers: [ServerProfile],
        sort: ServerListSortKey,
        search: String,
        lastConnected: (ServerProfile) -> Date? = { _ in nil }
    ) -> [ServerProfile] {
        let sorted = servers.sorted { lhs, rhs in
            if lhs.isFavorite != rhs.isFavorite {
                return lhs.isFavorite && !rhs.isFavorite
            }
            switch sort {
            case .name:
                return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            case .host:
                return lhs.hostname.localizedCaseInsensitiveCompare(rhs.hostname) == .orderedAscending
            case .recent:
                let l = lastConnected(lhs)
                let r = lastConnected(rhs)
                switch (l, r) {
                case let (l?, r?): return l > r
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil):
                    return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
                }
            }
        }
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return sorted }
        return sorted.filter {
            $0.displayName.localizedCaseInsensitiveContains(query)
                || $0.hostname.localizedCaseInsensitiveContains(query)
                || $0.username.localizedCaseInsensitiveContains(query)
        }
    }
}

/// Real connection state of a server row.
enum ServerRowState: Equatable {
    case connected
    case connecting
    case idle

    /// Derived from the live session, never invented: `connected` wins, a session
    /// that is mid-handshake, reconnecting or paused is `connecting`, anything else is `idle`.
    static func resolve(isConnected: Bool, phase: ConnectionPhase?) -> ServerRowState {
        if isConnected { return .connected }
        switch phase {
        case .resolvingConfig, .connectingTransport, .awaitingTrust, .authenticating,
             .openingShell, .checkingTmux, .attachingTmux, .reconnecting, .checkingConnection:
            return .connecting
        case .connected:
            return .connected
        case .idle, .suspended, .failed, nil:
            return .idle
        }
    }

    var label: String {
        switch self {
        case .connected: return "Connected"
        case .connecting: return "Connecting"
        case .idle: return "Not connected"
        }
    }
}

enum ServerRowFormatter {
    static let standardPort = 22

    /// Display names (case-insensitive) used by more than one server.
    static func collidingNames(_ servers: [ServerProfile]) -> Set<String> {
        var seen = Set<String>()
        var duplicates = Set<String>()
        for server in servers {
            let key = server.displayName.lowercased()
            if !seen.insert(key).inserted { duplicates.insert(key) }
        }
        return duplicates
    }

    /// `user@host`, with `:port` when the port is non-standard or the name is not unique.
    static func subtitle(for server: ServerProfile, collidingNames: Set<String>) -> String {
        let base = "\(server.username)@\(server.hostname)"
        if server.port != standardPort || collidingNames.contains(server.displayName.lowercased()) {
            return "\(base):\(server.port)"
        }
        return base
    }
}

/// Which dashboard sections are visible, kept free of SwiftUI so it can be tested.
enum DashboardLayout {
    enum Content: Equatable {
        /// No servers and no workplaces: one welcoming empty state.
        case empty
        /// Active query: only matching hosts and workplaces, or a no-match state.
        case search
        /// Returning user: summary, active sessions, pinned and workplaces, then the library.
        case library
    }

    static func content(serverCount: Int, workplaceCount: Int, search: String) -> Content {
        if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .search }
        return serverCount == 0 && workplaceCount == 0 ? .empty : .library
    }

    enum Summary: Hashable {
        case transfersNeedingAttention(Int)
        case credentialIssues(Int)
    }

    /// Only non-zero summaries are shown.
    static func summaries(transfersNeedingAttention: Int, credentialIssues: Int) -> [Summary] {
        var items: [Summary] = []
        if transfersNeedingAttention > 0 { items.append(.transfersNeedingAttention(transfersNeedingAttention)) }
        if credentialIssues > 0 { items.append(.credentialIssues(credentialIssues)) }
        return items
    }

    /// Workplaces whose name matches, or that contain a server that matches.
    static func workplaces(
        _ workplaces: [Workplace],
        matching search: String,
        matchingServers: [ServerProfile]
    ) -> [Workplace] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return workplaces }
        let matchedIDs = Set(matchingServers.map(\.id))
        return workplaces
            .filter { workplace in
                workplace.name.localizedCaseInsensitiveContains(query)
                    || workplace.serverIDs.contains(where: matchedIDs.contains)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
