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
