import ConfigKit
import Foundation
import SwiftData

enum ConfigStoreError: Error, LocalizedError {
    case missingBookmark
    case accessDenied
    case configFileMissing
    /// The imported config is still there and still used.
    case removalFailed
    case changedDuringImport

    var errorDescription: String? {
        switch self {
        case .missingBookmark:
            return "No SSH config location selected."
        case .accessDenied:
            return "Unable to access the selected SSH config location."
        case .configFileMissing:
            return "SSH config file not found."
        case .removalFailed:
            return "The imported SSH config could not be removed."
        case .changedDuringImport:
            return "The SSH config changed while this file was being read. Import it again to replace the newer change."
        }
    }
}

/// The imported config as the screens show it.
struct SSHConfigOverview: Sendable {
    var hosts: [ResolvedHostConfig]
    /// What the config asks for and Termex does not do, in sentences.
    var notices: [String]
}

/// Where the imported config and the settings that belong to it are kept. The app has one such place;
/// a test passes its own, so that it neither sees nor changes the config of the app that runs it.
struct ConfigStorage {
    /// Holds nothing but the imported config, and goes when the config is cleared.
    let directory: URL
    let defaults: UserDefaults

    static var standard: ConfigStorage {
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return ConfigStorage(
            directory: applicationSupport.appendingPathComponent(ConfigStore.importedDirectoryName, isDirectory: true),
            defaults: .standard
        )
    }
}

struct ConfigStore {
    private static let bookmarkKey = "settings.sshConfigBookmark"
    private static let importedDescriptionKey = "settings.sshConfigImportedDescription"
    /// In Application Support.
    static let importedDirectoryName = "SSHConfig"
    private static let importedFileName = "config"

    /// Without a look at the saved servers. Used when an older bookmark is migrated.
    static func saveBookmark(for url: URL, storage: ConfigStorage = .standard) throws {
        try store(prepareSource(from: url), in: storage)
    }

    /// Imports the config and returns what the user has to know about it, nil when there is nothing.
    @MainActor
    static func importConfig(
        from url: URL,
        in context: ModelContext,
        storage: ConfigStorage = .standard
    ) throws -> String? {
        try commitImport(prepareImport(from: url), in: context, storage: storage).message
    }

    struct CommittedImport {
        let overview: SSHConfigOverview
        let location: String
        let importDate: Date?
        let message: String?
    }

    /// Apply route changes against the saved records and publish the checked copy as one main-actor operation.
    /// Only a successful commit hands its prepared rows to the caller.
    @MainActor
    static func commitImport(
        _ prepared: PreparedImport,
        in context: ModelContext,
        storage: ConfigStorage = .standard
    ) throws -> CommittedImport {
        let redirected = try changingConfig(to: prepared.source.resolver, in: context, storage: storage) {
            try store(prepared.source, in: storage)
        }
        let notices = redirectNotice(redirected) + prepared.overview.notices
        return CommittedImport(
            overview: prepared.overview,
            location: prepared.source.description,
            importDate: lastImportDate(storage: storage),
            message: notices.isEmpty ? nil : notices.joined(separator: "\n\n")
        )
    }

    /// Removes the config and returns what the user has to know about it, nil when there is nothing.
    /// When it throws, the config is still in use and everything is as before.
    @MainActor
    static func clearConfig(in context: ModelContext, storage: ConfigStorage = .standard) throws -> String? {
        let redirected = try changingConfig(to: nil, in: context, storage: storage) {
            try removeConfig(storage: storage)
        }
        return redirectNotice(redirected).first
    }

    /// `clearConfig(in:)` without a look at the saved servers, for a wipe.
    static func clearBookmark(storage: ConfigStorage = .standard) {
        try? removeConfig(storage: storage)
    }

    /// The file goes first, because it is what connections read. While it is there, its description stays too.
    private static func removeConfig(storage: ConfigStorage) throws {
        let url = importedConfigURL(in: storage)
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            // Nothing is imported, or only the bookmark of an earlier version is left.
        } catch {
            let details = error as NSError
            Log.diagnosticsError("Could not remove the imported SSH config: \(details.domain) \(details.code)")
            throw ConfigStoreError.removalFailed
        }
        storage.defaults.removeObject(forKey: bookmarkKey)
        storage.defaults.removeObject(forKey: importedDescriptionKey)
        // Nothing reads what else is in the folder.
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    static func locationDescription(storage: ConfigStorage = .standard) -> String? {
        if FileManager.default.fileExists(atPath: importedConfigURL(in: storage).path) {
            // Earlier versions could lose the description while the file stayed in use.
            return storage.defaults.string(forKey: importedDescriptionKey) ?? "Imported SSH config"
        }
        guard let url = resolveBookmarkURL(in: storage) else { return nil }
        return url.path
    }

    static func overview(storage: ConfigStorage = .standard) throws -> SSHConfigOverview {
        makeOverview(for: try loadResolver(in: storage))
    }

    private static func makeOverview(for resolver: SSHConfigResolver) -> SSHConfigOverview {
        let hosts = resolver.resolveAllHosts()
        return SSHConfigOverview(
            hosts: hosts,
            notices: SSHConfigImportSupport.notices(for: resolver, hosts: hosts)
        )
    }

    /// Changes with every import, nil without one.
    static func lastImportDate(storage: ConfigStorage = .standard) -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: importedConfigURL(in: storage).path)
        return attributes?[.modificationDate] as? Date
    }

    static func resolveHosts(storage: ConfigStorage = .standard) throws -> [ResolvedHostConfig] {
        let resolver = try loadResolver(in: storage)
        return resolver.resolveAllHosts()
    }

    static func resolveHost(
        _ host: String,
        savedPort: Int? = nil,
        storage: ConfigStorage = .standard
    ) throws -> ResolvedHostConfig? {
        let resolver = try loadResolver(in: storage)
        return resolver.resolve(host: host, savedPort: savedPort)
    }

    fileprivate struct PreparedSource: Sendable {
        var contents: String
        var resolver: SSHConfigResolver
        var description: String
    }

    struct PreparedImport: Sendable {
        fileprivate let source: PreparedSource
        let overview: SSHConfigOverview
    }

    /// Read, expand, validate and resolve the source once, on the importer's worker.
    static func prepareImport(from url: URL) throws -> PreparedImport {
        let source = try prepareSource(from: url)
        return PreparedImport(source: source, overview: makeOverview(for: source.resolver))
    }

    /// Reads and checks the picked file or folder. Nothing is stored yet.
    private static func prepareSource(from url: URL) throws -> PreparedSource {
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
        return PreparedSource(contents: expanded, resolver: resolver, description: url.path)
    }

    private static func store(_ prepared: PreparedSource, in storage: ConfigStorage) throws {
        let destinationURL = importedConfigURL(in: storage)
        try FileManager.default.createDirectory(at: storage.directory, withIntermediateDirectories: true)
        try prepared.contents.write(to: destinationURL, atomically: true, encoding: .utf8)
        removeLeftoverImport(in: storage)
        storage.defaults.removeObject(forKey: bookmarkKey)
        storage.defaults.set(prepared.description, forKey: importedDescriptionKey)
    }

    /// Another config can send a saved server to another host, and a saved password must not follow
    /// it there. So that server loses its link to the password before the config changes, and the
    /// next connection asks. The password itself stays in the Keychain. Returns the names of these
    /// servers.
    @MainActor
    private static func changingConfig(
        to newResolver: SSHConfigResolver?,
        in context: ModelContext,
        storage: ConfigStorage,
        _ change: () throws -> Void
    ) throws -> [String] {
        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        let withPasswords = servers.filter { $0.passwordKeychainID != nil }
        guard !withPasswords.isEmpty else {
            try change()
            return []
        }
        // No connection works with a config that cannot be read, so it counts as none.
        let oldResolver = try? loadResolver(in: storage)
        let redirected = withPasswords.filter { server in
            let routes = [oldResolver, newResolver].map { resolver in
                SSHConfigImportSupport.loginRoute(of: server, in: servers) { host, savedPort in
                    resolver?.resolve(host: host, savedPort: savedPort)
                }
            }
            return routes[0] != routes[1]
        }
        guard !redirected.isEmpty else {
            try change()
            return []
        }

        let passwordIDs = redirected.map(\.passwordKeychainID)
        do {
            for server in redirected {
                server.passwordKeychainID = nil
            }
            try context.save()
            try change()
        } catch {
            for (server, passwordID) in zip(redirected, passwordIDs) {
                server.passwordKeychainID = passwordID
            }
            try? context.save()
            throw error
        }
        return redirected.map(\.displayName)
    }

    private static func redirectNotice(_ serverNames: [String]) -> [String] {
        guard !serverNames.isEmpty else { return [] }
        let names = SSHConfigImportSupport.shortList(serverNames)
        return ["This change sends these servers to another host, user or jump host: \(names). "
            + "Their saved passwords are no longer used. Termex asks for the password at the next connection."]
    }

    /// Earlier versions wrote the picked file here before they parsed it, and left it if it was
    /// not a config.
    private static func removeLeftoverImport(in storage: ConfigStorage) {
        let url = storage.directory.appendingPathComponent("\(importedFileName).tmp")
        try? FileManager.default.removeItem(at: url)
    }

    private static func loadResolver(in storage: ConfigStorage) throws -> SSHConfigResolver {
        try withConfigURL(in: storage) { fileURL in
            let loader = SSHConfigLoader()
            return try loader.load(from: fileURL)
        }
    }

    private static func withConfigURL<T>(in storage: ConfigStorage, _ body: (URL) throws -> T) throws -> T {
        removeLeftoverImport(in: storage)
        let importedURL = importedConfigURL(in: storage)
        if FileManager.default.fileExists(atPath: importedURL.path) {
            return try body(importedURL)
        }

        guard let configURL = resolveBookmarkURL(in: storage) else {
            throw ConfigStoreError.missingBookmark
        }

        // Earlier versions read the picked file in place. A change to it could then send a server
        // elsewhere without an import, so it becomes a stored copy like any other config.
        if (try? saveBookmark(for: configURL, storage: storage)) != nil,
           FileManager.default.fileExists(atPath: importedURL.path) {
            return try body(importedURL)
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
        guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
            throw ConfigStoreError.accessDenied
        }

        return try body(fileURL)
    }

    private static func resolveBookmarkURL(in storage: ConfigStorage) -> URL? {
        guard let data = storage.defaults.data(forKey: bookmarkKey) else {
            return nil
        }

        var isStale = false
        #if os(iOS)
        let options: URL.BookmarkResolutionOptions = [.withoutUI]
        #else
        let options: URL.BookmarkResolutionOptions = [.withoutUI, .withSecurityScope]
        #endif
        return try? URL(
            resolvingBookmarkData: data,
            options: options,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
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
        guard FileManager.default.isReadableFile(atPath: configURL.path) else {
            throw ConfigStoreError.accessDenied
        }
        return try body(configURL)
    }

    private static func importedConfigURL(in storage: ConfigStorage) -> URL {
        storage.directory.appendingPathComponent(importedFileName)
    }
}
