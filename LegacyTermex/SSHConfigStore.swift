import Foundation

enum SSHConfigStoreError: Error, LocalizedError {
    case missingBookmark
    case bookmarkUnavailable
    case configFileMissing

    var errorDescription: String? {
        switch self {
        case .missingBookmark:
            return "No SSH config location selected."
        case .bookmarkUnavailable:
            return "Unable to access the selected SSH config location."
        case .configFileMissing:
            return "SSH config file not found at the selected location."
        }
    }
}

struct SSHConfigStore {
    static func saveBookmark(for url: URL) throws {
        #if os(iOS)
        let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
        SettingsDefaults.sshConfigBookmark = data
    }

    static func clearBookmark() {
        SettingsDefaults.sshConfigBookmark = nil
    }

    static func resolveHosts() throws -> [ResolvedHostConfig] {
        let resolver = try loadResolver()
        return resolver.resolveAllHosts()
    }

    static func resolveHost(_ host: String) throws -> ResolvedHostConfig? {
        let resolver = try loadResolver()
        return resolver.resolve(host: host)
    }

    static func locationDescription() -> String {
        guard let url = try? bookmarkURL() else { return "Not set" }
        return url.lastPathComponent
    }

    private static func loadResolver() throws -> SSHConfigResolver {
        let bookmark = try bookmarkURL()
        return try withSecurityScope(bookmark) {
            let configURL = try configFileURL(from: bookmark)
            let loader = SSHConfigLoader()
            return try loader.load(from: configURL)
        }
    }

    private static func bookmarkURL() throws -> URL {
        guard let data = SettingsDefaults.sshConfigBookmark else {
            throw SSHConfigStoreError.missingBookmark
        }

        var stale = false
        #if os(iOS)
        let url = try URL(
            resolvingBookmarkData: data,
            options: [.withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        )
        #else
        let url = try URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        )
        #endif

        if stale {
            try saveBookmark(for: url)
        }

        return url
    }

    private static func withSecurityScope<T>(_ url: URL, _ work: () throws -> T) throws -> T {
        guard url.startAccessingSecurityScopedResource() else {
            throw SSHConfigStoreError.bookmarkUnavailable
        }
        defer {
            url.stopAccessingSecurityScopedResource()
        }
        return try work()
    }

    private static func configFileURL(from url: URL) throws -> URL {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey])
        if values.isDirectory == true {
            let candidate = url.appendingPathComponent("config")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            throw SSHConfigStoreError.configFileMissing
        }

        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        throw SSHConfigStoreError.configFileMissing
    }
}
