import Foundation
import ConfigKit

enum ConfigStoreError: Error, LocalizedError {
    case missingBookmark
    case accessDenied
    case configFileMissing

    var errorDescription: String? {
        switch self {
        case .missingBookmark:
            return "No SSH config location selected."
        case .accessDenied:
            return "Unable to access the selected SSH config location."
        case .configFileMissing:
            return "SSH config file not found."
        }
    }
}

struct ConfigStore {
    private static let bookmarkKey = "settings.sshConfigBookmark"

    static func saveBookmark(for url: URL) throws {
        #if os(iOS)
        let options: URL.BookmarkCreationOptions = .minimalBookmark
        #else
        let options: URL.BookmarkCreationOptions = .withSecurityScope
        #endif
        let data = try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(data, forKey: bookmarkKey)
    }

    static func clearBookmark() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
    }

    static func locationDescription() -> String? {
        guard let url = resolveBookmarkURL() else { return nil }
        return url.path
    }

    static func resolveHosts() throws -> [ResolvedHostConfig] {
        let resolver = try loadResolver()
        return resolver.resolveAllHosts()
    }

    static func resolveHost(_ host: String) throws -> ResolvedHostConfig? {
        let resolver = try loadResolver()
        return resolver.resolve(host: host)
    }

    private static func loadResolver() throws -> SSHConfigResolver {
        try withConfigURL { fileURL in
            let loader = SSHConfigLoader()
            return try loader.load(from: fileURL)
        }
    }

    private static func withConfigURL<T>(_ body: (URL) throws -> T) throws -> T {
        guard let configURL = resolveBookmarkURL() else {
            throw ConfigStoreError.missingBookmark
        }

        let needsAccess = configURL.startAccessingSecurityScopedResource()
        defer {
            if needsAccess {
                configURL.stopAccessingSecurityScopedResource()
            }
        }
        let fileURL = configURL.hasDirectoryPath ? configURL.appendingPathComponent("config") : configURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw ConfigStoreError.configFileMissing
        }

        return try body(fileURL)
    }

    private static func resolveBookmarkURL() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else {
            return nil
        }

        var isStale = false
        #if os(iOS)
        let options: URL.BookmarkResolutionOptions = [.withoutUI]
        #else
        let options: URL.BookmarkResolutionOptions = [.withoutUI, .withSecurityScope]
        #endif
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: options,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }

        if isStale {
            try? saveBookmark(for: url)
        }
        return url
    }
}
