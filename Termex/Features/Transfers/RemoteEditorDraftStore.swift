import Foundation

/// Text from the remote editor that has not reached the server.
struct RemoteEditorDraft: Codable, Equatable, Sendable {
    var serverID: UUID
    var remotePath: String
    /// The version that the text was typed over, so that a restored draft goes through the usual conflict check.
    var originalHash: String
    var originalContents: Data
    var text: String
    var savedAt: Date
    /// When the text was last changed. Drafts of older versions do not have it.
    var editedAt: Date?

    var lastEdit: Date { editedAt ?? savedAt }
}

/// Keeps drafts in case iOS ends Termex in the background. Remote files often hold secrets, so the drafts can be
/// read only while the device is unlocked, stay out of backups and are removed after `maximumAge`.
struct RemoteEditorDraftStore: Sendable {
    static let maximumAge: TimeInterval = 7 * 24 * 60 * 60
    static let folderName = "RemoteEditorDrafts"

    static var live: RemoteEditorDraftStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return RemoteEditorDraftStore(rootURL: base.appendingPathComponent(folderName, isDirectory: true))
    }

    var rootURL: URL

    func save(_ draft: RemoteEditorDraft) throws {
        let url = fileURL(serverID: draft.serverID, remotePath: draft.remotePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Before the text is written, so that no backup can contain it.
        var root = rootURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        try JSONEncoder().encode(draft).write(to: url, options: [.atomic, .completeFileProtection])
    }

    func load(serverID: UUID, remotePath: String, now: Date = Date()) -> RemoteEditorDraft? {
        guard let data = try? Data(contentsOf: fileURL(serverID: serverID, remotePath: remotePath)),
              let draft = try? JSONDecoder().decode(RemoteEditorDraft.self, from: data),
              draft.serverID == serverID, draft.remotePath == remotePath
        else { return nil }
        guard now.timeIntervalSince(draft.savedAt) < Self.maximumAge else {
            remove(serverID: serverID, remotePath: remotePath)
            return nil
        }
        return draft
    }

    /// Removes exactly this draft. One that another editor has stored for the same file since then stays.
    func remove(_ draft: RemoteEditorDraft) {
        guard load(serverID: draft.serverID, remotePath: draft.remotePath) == draft else { return }
        remove(serverID: draft.serverID, remotePath: draft.remotePath)
    }

    private func remove(serverID: UUID, remotePath: String) {
        try? FileManager.default.removeItem(at: fileURL(serverID: serverID, remotePath: remotePath))
    }

    /// For a deleted server.
    func removeAll(serverID: UUID) {
        try? FileManager.default.removeItem(at: rootURL.appendingPathComponent(serverID.uuidString, isDirectory: true))
    }

    func removeExpired(now: Date = Date()) {
        let fileManager = FileManager.default
        let folders = (try? fileManager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            let files = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files {
                // The date of the file, because its contents can't be read while the device is locked.
                let saved = (try? fileManager.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
                if let saved, now.timeIntervalSince(saved) >= Self.maximumAge {
                    try? fileManager.removeItem(at: file)
                }
            }
        }
    }

    private func fileURL(serverID: UUID, remotePath: String) -> URL {
        let key = OfflineRemoteFileCacheKey(serverID: serverID, remotePath: remotePath)
        return rootURL.appendingPathComponent(key.relativePath).appendingPathExtension("json")
    }
}

/// Gives the editor the version that a draft was typed over as its first read. The next save then compares the server
/// with that version and reports a conflict instead of replacing a newer file. Everything else goes to the server.
final class RestoredDraftBackend: RemoteFileEditorBackend, @unchecked Sendable {
    private let backend: any RemoteFileBrowserBackend
    private let lock = NSLock()
    private var original: RemoteEditDraft.LoadedFile?

    init(draft: RemoteEditorDraft, backend: any RemoteFileBrowserBackend) {
        self.backend = backend
        original = RemoteEditDraft.LoadedFile(contents: draft.originalContents, hash: draft.originalHash)
    }

    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile {
        if let original = takeOriginal() { return original }
        return try await backend.loadFile(path: path)
    }

    func saveFile(path: String, contents: Data) async throws -> String {
        try await backend.saveFile(path: path, contents: contents)
    }

    func saveNewFile(path: String, contents: Data) async throws -> String {
        try await backend.saveNewFile(path: path, contents: contents)
    }

    private func takeOriginal() -> RemoteEditDraft.LoadedFile? {
        lock.withLock {
            defer { original = nil }
            return original
        }
    }
}
