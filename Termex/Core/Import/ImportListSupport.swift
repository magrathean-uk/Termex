import Foundation

/// Shared, UI-free rules for the discovery and import lists (SSH Config, Shared Servers, Tailnet).
enum SavedServerMatcher {
    /// Hostnames compare without case, surrounding spaces or a trailing DNS root dot
    /// ("Mac.local." is "mac.local").
    static func normalizedHost(_ host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        return value
    }

    /// The saved profile for an endpoint, or nil. `user` nil means the source does not know a user
    /// (Bonjour), so any saved user matches. Usernames are case-sensitive in SSH, so the default
    /// compares them exactly; Tailnet keeps its older case-insensitive rule through
    /// `caseSensitiveUser: false`.
    static func savedServer(
        host: String,
        port: Int,
        user: String?,
        caseSensitiveUser: Bool = true,
        in servers: [ServerProfile]
    ) -> ServerProfile? {
        let wanted = normalizedHost(host)
        guard !wanted.isEmpty else { return nil }
        let wantedUser = user?.trimmingCharacters(in: .whitespacesAndNewlines)
        return servers.first { server in
            guard normalizedHost(server.hostname) == wanted, server.port == port else { return false }
            guard let wantedUser, !wantedUser.isEmpty else { return true }
            return caseSensitiveUser
                ? server.username == wantedUser
                : server.username.caseInsensitiveCompare(wantedUser) == .orderedSame
        }
    }

    /// "user@host:port", with "?" for an unknown user as the SSH Config list always showed.
    static func destination(user: String?, host: String, port: Int) -> String {
        let trimmedUser = user?.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = (trimmedUser?.isEmpty == false) ? "\(trimmedUser!)@" : ""
        return "\(prefix)\(host):\(port)"
    }
}

/// Result of committing a selection: counts plus a reason for every entry that was not imported.
struct ImportOutcome: Equatable {
    struct Entry: Equatable, Identifiable {
        var id: String
        var label: String
        var reason: String
    }

    var imported: Int = 0
    var skipped: [Entry] = []
    var failed: [Entry] = []

    var summary: String {
        "\(imported) imported, \(skipped.count) skipped, \(failed.count) failed."
    }

    /// Skipped and failed entries stay selected so the user can retry or review them.
    var retainedSelectionIDs: Set<String> {
        Set(skipped.map(\.id)).union(failed.map(\.id))
    }

    var hasProblems: Bool { !skipped.isEmpty || !failed.isEmpty }
}

/// Loading, unavailable, empty and loaded treatments shared by every import list.
enum ImportListState: Equatable {
    case loading
    case unavailable(title: String, message: String, recovery: Recovery)
    case empty(message: String)
    case loaded

    enum Recovery: Equatable {
        case retry
        case openSettings
        case signIn
        case chooseFile
    }
}

enum TailnetImportPlan {
    struct Result: Equatable {
        var toImport: [TailnetServerImportCandidate]
        var skipped: [ImportOutcome.Entry]
    }

    /// Splits a selection into what can be saved now and what is skipped with a reason, using the
    /// saved servers as they are at commit time.
    static func plan(
        selectedIDs: Set<String>,
        devices: [TailnetDevice],
        username: String,
        existingServers: [ServerProfile]
    ) -> Result {
        var toImport: [TailnetServerImportCandidate] = []
        var skipped: [ImportOutcome.Entry] = []
        var seen = Set<String>()
        var handled = Set<String>()
        for device in devices where selectedIDs.contains(device.stableID) {
            let id = device.stableID
            guard handled.insert(id).inserted else { continue }
            guard let candidate = TailnetServerImportPlanner.candidate(
                from: device, username: username, existingServers: existingServers
            ) else {
                skipped.append(.init(id: id, label: device.displayName, reason: "Not available for SSH, or the SSH user is empty."))
                continue
            }
            if let savedName = candidate.savedName {
                skipped.append(.init(id: id, label: candidate.name, reason: "Already saved as \(savedName)."))
                continue
            }
            let key = "\(SavedServerMatcher.normalizedHost(candidate.hostname))|\(candidate.port)|\(candidate.username.lowercased())"
            guard seen.insert(key).inserted else {
                skipped.append(.init(id: id, label: candidate.name, reason: "Same destination as another selected device."))
                continue
            }
            toImport.append(candidate)
        }
        // Selected IDs that no longer match any fetched device.
        let known = Set(devices.map(\.stableID))
        for id in selectedIDs.subtracting(known).sorted() {
            skipped.append(.init(id: id, label: id, reason: "No longer in the fetched device list."))
        }
        return Result(toImport: toImport, skipped: skipped)
    }
}
