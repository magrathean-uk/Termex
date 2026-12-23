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
    private static let importedDescriptionKey = "settings.sshConfigImportedDescription"
    private static let importedDirectoryName = "SSHConfig"
    private static let importedFileName = "config"

    static func saveBookmark(for url: URL) throws {
        try importConfig(from: url)
    }

    static func clearBookmark() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        UserDefaults.standard.removeObject(forKey: importedDescriptionKey)
        if let directory = try? importedConfigDirectory() {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    static func locationDescription() -> String? {
        if let description = UserDefaults.standard.string(forKey: importedDescriptionKey),
           FileManager.default.fileExists(atPath: importedConfigURL().path) {
            return description
        }
        guard let url = resolveBookmarkURL() else { return nil }
        return url.path
    }

    static func resolveHosts() throws -> [ResolvedHostConfig] {
        let resolver = try loadResolver()
        return resolver.resolveAllHosts()
    }

    static func resolveHost(_ host: String, savedPort: Int? = nil) throws -> ResolvedHostConfig? {
        let resolver = try loadResolver()
        return resolver.resolve(host: host, savedPort: savedPort)
    }

    @discardableResult
    static func importConfig(from url: URL) throws -> [ResolvedHostConfig] {
        let expanded = try withSourceConfigURL(for: url) { sourceURL in
            try SSHConfigLoader().expandedContents(from: sourceURL)
        }
        // Every check comes before the write: a rejected file, above all a private key, must not
        // reach the disk, and the current config must survive it.
        guard !expanded.contains("PRIVATE KEY-----") else {
            throw SSHConfigError.invalidConfig("The file contains a private key. Import it in Keys instead. Nothing was saved.")
        }
        let resolver = try SSHConfigLoader().load(expandedContents: expanded)
        guard resolver.hasHostBlocks else {
            throw SSHConfigError.invalidConfig("The file has no Host entries. Nothing was saved.")
        }
        let hosts = resolver.resolveAllHosts()

        let destinationURL = importedConfigURL()
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try expanded.write(to: destinationURL, atomically: true, encoding: .utf8)
        removeLeftoverImport()
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        UserDefaults.standard.set(url.path, forKey: importedDescriptionKey)
        return hosts
    }

    /// Earlier versions wrote the picked file here before they parsed it, and left it if it was
    /// not a config.
    private static func removeLeftoverImport() {
        let url = importedConfigURL().deletingLastPathComponent().appendingPathComponent("\(importedFileName).tmp")
        try? FileManager.default.removeItem(at: url)
    }

    private static func loadResolver() throws -> SSHConfigResolver {
        try withConfigURL { fileURL in
            let loader = SSHConfigLoader()
            return try loader.load(from: fileURL)
        }
    }

    private static func withConfigURL<T>(_ body: (URL) throws -> T) throws -> T {
        removeLeftoverImport()
        let importedURL = importedConfigURL()
        if FileManager.default.fileExists(atPath: importedURL.path) {
            return try body(importedURL)
        }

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

    private static func withSourceConfigURL<T>(for url: URL, _ body: (URL) throws -> T) throws -> T {
        let needsAccess = url.startAccessingSecurityScopedResource()
        defer {
            if needsAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let resourceValues = try? url.resourceValues(forKeys: [.isDirectoryKey])
        let isDirectory = resourceValues?.isDirectory ?? url.hasDirectoryPath
        let configURL = isDirectory ? url.appendingPathComponent(importedFileName) : url
        guard FileManager.default.fileExists(atPath: configURL.path) else {
            throw ConfigStoreError.configFileMissing
        }
        return try body(configURL)
    }

    private static func importedConfigURL() -> URL {
        (try? importedConfigDirectory().appendingPathComponent(importedFileName)) ??
            FileManager.default.temporaryDirectory
                .appendingPathComponent(importedDirectoryName, isDirectory: true)
                .appendingPathComponent(importedFileName)
    }

    private static func importedConfigDirectory() throws -> URL {
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return applicationSupport.appendingPathComponent(importedDirectoryName, isDirectory: true)
    }
}
