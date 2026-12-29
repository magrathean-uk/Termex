import AgentKit
import Foundation
import NIOCore
@preconcurrency import NIOSSH
import Observation
import os
import SSHCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

protocol RemoteFileBrowserBackend: RemoteFileEditorBackend, Sendable {
    func homeDirectory() async throws -> String
    func listDirectory(_ path: String) async throws -> [SFTPClient.DirectoryEntry]
    /// Whether `path` leads to a folder, following symbolic links.
    func remoteIsDirectory(_ path: String) async throws -> Bool
    func createDirectory(path: String) async throws
    func rename(oldPath: String, newPath: String) async throws
    func removeFile(path: String) async throws
    func removeDirectory(path: String) async throws
    func chmod(path: String, permissions: UInt32) async throws
    func close() async
}

extension RemoteFileBrowserBackend {
    // For backends that never list a link.
    func remoteIsDirectory(_ path: String) async throws -> Bool { false }
}

struct RemoteBrowserDeleteResult: Equatable {
    var deletedPaths: Set<String>
    var failedPaths: Set<String>
    var deletedCount: Int
    var failedCount: Int
    /// Reason per failed path, shown beside the item that stays selected.
    var failureReasons: [String: String] = [:]
}

struct RemoteBrowserChmodResult: Equatable {
    var updatedPaths: Set<String>
    var failedPaths: Set<String>
    var updatedCount: Int
    var failedCount: Int
    var failureReasons: [String: String] = [:]
}

struct RemoteBrowserDownloadResult: Equatable {
    var queuedPaths: Set<String>
    var failedPaths: Set<String>
    var failureReasons: [String: String] = [:]
}

/// The single rule for whether an entry can be downloaded, used by swipe, toolbar and batch paths.
/// Files and folders are downloadable (the engine handles folders); anything whose kind is not
/// known to be one of those is refused up front rather than guessed.
enum RemoteBrowserDownloadEligibility: Equatable {
    case eligible
    /// A symbolic link: its target is not known from the listing.
    case symlinkTargetUnknown
    /// A special file, or a cached listing entry whose kind was not recorded.
    case kindUnknown

    init(_ entry: SFTPClient.DirectoryEntry) {
        switch entry.kind {
        case .file, .directory: self = .eligible
        case .symlink: self = .symlinkTargetUnknown
        case .unknown: self = .kindUnknown
        }
    }

    var isEligible: Bool { self == .eligible }

    var reason: String? {
        switch self {
        case .eligible: return nil
        case .symlinkTargetUnknown: return "This is a link and its target is unknown, so it can't be downloaded."
        case .kindUnknown: return "The type of this item is unknown, so it can't be downloaded. Refresh the folder and try again."
        }
    }
}

/// What the current listing is: confirmed by the server, rebuilt from the offline cache, or not available.
enum RemoteBrowserListingState: Equatable {
    case notLoaded
    case live
    /// Names (and kinds) only; permissions, sizes and dates are unknown.
    case cached(capturedAt: Date, reason: String)
    /// The requested folder could not be listed and nothing is cached for it.
    case unavailable(path: String, reason: String)
}

enum RemoteBrowserPendingDeletion {
    case single(SFTPClient.DirectoryEntry)
    case selection(Set<String>)

    var title: String {
        switch self {
        case .single(let entry): return "Delete \(RemoteNameDisplay.name(entry.filename))?"
        case .selection(let paths): return "Delete \(TermexDesign.plural(paths.count, "selected item"))?"
        }
    }
}

@MainActor @Observable
final class RemoteFileBrowserViewModel {
    private let backend: any RemoteFileBrowserBackend
    private let transferEngine: TransferEngine?
    private let defaultLocalDir: URL
    private let serverID: UUID
    private let offlineCache: OfflineRemoteFileCache
    private let serverName: String?
    /// The same warning and continuation the terminal upload route uses.
    let uploadCoordinator: UploadPickerCoordinator

    private(set) var currentPath: String
    private(set) var entries: [SFTPClient.DirectoryEntry] = []
    private(set) var isLoading = false
    private(set) var listingState: RemoteBrowserListingState = .notLoaded
    /// The folder most recently asked for; may differ from `currentPath` while loading or after a failure.
    private(set) var requestedPath: String
    /// Reasons for items left selected after a partial batch action.
    private(set) var itemFailures: [String: String] = [:]
    private var loadGeneration = 0
    /// Where "~" leads, once a listing of it was shown.
    private var homeFolder: String?
    /// Counts what the user opened from the list. Only the latest choice may show its result.
    private var openRequest = 0
    @ObservationIgnored private var snapshotWrite: Task<Void, Never>?
    var errorMessage: String?
    var pendingDeletion: RemoteBrowserPendingDeletion?
    /// Confirms queued uploads and downloads (progress lives in Transfers), and a save whose editor was closed.
    private(set) var transferNotice: String?
    /// The editor on screen.
    var editor: RemoteFileEditorViewModel?
    /// Closed editors whose save failed, waiting to be shown again with the user's text.
    private var unsavedEditors: [RemoteFileEditorViewModel] = []
    private var savesInProgress = 0
    /// Files stays open until a save whose editor was closed has shown its result.
    var isSavingAfterClose: Bool { savesInProgress > 0 && editor == nil }
    private let draftStore: RemoteEditorDraftStore
    /// Unsaved text from an earlier visit, offered before its file is opened again.
    var draftOffer: RemoteEditorDraft?
    /// What each editor stored last. `draftStore` has one draft per file, so another window may have replaced it since.
    private var keptDrafts: [UUID: RemoteEditorDraft] = [:]
    /// Files in the demo sandbox are simulated; the browser says so.
    var isDemo: Bool { backend is DemoRemoteFileBrowserBackend }

    init(
        serverID: UUID,
        initialPath: String,
        backend: any RemoteFileBrowserBackend,
        transferEngine: TransferEngine? = nil,
        defaultLocalDir: URL = TransferEngine.downloadsFolder,
        offlineCache: OfflineRemoteFileCache = .live,
        draftStore: RemoteEditorDraftStore = .live,
        serverName: String? = nil,
        uploadCoordinator: UploadPickerCoordinator = UploadPickerCoordinator()
    ) {
        self.serverName = serverName
        self.uploadCoordinator = uploadCoordinator
        self.serverID = serverID
        self.currentPath = initialPath
        self.requestedPath = initialPath
        self.backend = backend
        self.transferEngine = transferEngine
        self.defaultLocalDir = defaultLocalDir
        self.offlineCache = offlineCache
        self.draftStore = draftStore
    }

    /// Reloads the folder on screen, or the one being navigated to so a refresh never undoes navigation.
    func load() async {
        await load(path: isLoading ? requestedPath : currentPath)
    }

    /// Reads the folder again after a change, without hiding the list.
    private func refresh() async {
        await load(path: isLoading ? requestedPath : currentPath, quietly: true)
    }

    /// Retries the folder that failed to open.
    func retry() async {
        await load(path: requestedPath)
    }

    /// True only when the listing came from the server, so permissions and dates are real.
    var hasConfirmedMetadata: Bool {
        listingState == .live
    }

    /// Operations that depend on metadata call this first; a cached listing is refreshed. Returns the folder that the
    /// server has confirmed. When the user opens another folder meanwhile, that one does not count, and the operation
    /// is cancelled with a message.
    private func confirmedFolder(_ folder: String, action: String) async -> String? {
        var movedOn = !isOnScreen(folder)
        if !movedOn {
            if hasConfirmedMetadata { return currentPath }
            let path = currentPath
            await load(path: path)
            if hasConfirmedMetadata, isOnScreen(folder) { return currentPath }
            movedOn = requestedPath != path
        }
        errorMessage = movedOn
            ? "\(action) was cancelled because another folder was opened."
            : "\(action) needs details from the server, and this folder could not be refreshed. Try again when the connection is back."
        return nil
    }

    /// "~" is the same folder before and after its real name is known.
    private func isOnScreen(_ folder: String) -> Bool {
        currentPath == (folder == "~" ? homeFolder ?? folder : folder)
    }

    /// Opens a folder, or the editor for a file. The listing does not say where a link leads, so that is looked up first.
    func open(_ entry: SFTPClient.DirectoryEntry) async {
        openRequest &+= 1
        let request = openRequest
        // Two quick taps can both arrive before the first editor or offer is on screen. The later one counts.
        if editor?.hasUnsavedChanges != true { editor = nil }
        draftOffer = nil
        var isDirectory = entry.isDirectory
        var failure: Error?
        if entry.kind == .symlink || entry.kind == .unknown {
            let generation = loadGeneration
            do {
                isDirectory = try await backend.remoteIsDirectory(entry.path)
            } catch {
                failure = error
            }
            // The user may have opened something else or left the folder while the server answered.
            guard request == openRequest, generation == loadGeneration else { return }
            if Task.isCancelled || failure is CancellationError { return }
        }
        // An editor comes back by itself when its save fails. Nothing may replace its unsaved text.
        guard editor == nil else { return }
        if let failure {
            errorMessage = "Can't open \(RemoteNameDisplay.name(entry.filename)). \(failure.localizedDescription)"
            return
        }
        if isDirectory {
            await load(path: entry.path)
        } else if let draft = draftStore.load(serverID: serverID, remotePath: entry.path) {
            draftOffer = draft
        } else {
            editor = editorViewModel(for: entry)
        }
    }

    func goUp() async {
        guard currentPath != "/" else { return }
        let parent = URL(fileURLWithPath: currentPath).deletingLastPathComponent().path
        await load(path: parent.isEmpty ? "/" : parent)
    }

    /// `folder` is the one that was on screen when the user confirmed; without it, the one on screen now.
    func createFolder(named name: String, in folder: String? = nil) async {
        guard let trimmed = validatedName(name) else { return }
        guard let parent = await confirmedFolder(folder ?? currentPath, action: "Creating a folder") else { return }
        do {
            try await backend.createDirectory(path: join(parent, trimmed))
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func rename(_ entry: SFTPClient.DirectoryEntry, to name: String) async {
        guard let trimmed = validatedName(name) else { return }
        guard await confirmedFolder(currentPath, action: "Renaming") != nil else { return }
        guard entries.contains(where: { $0.path == entry.path }) else {
            errorMessage = "\(RemoteNameDisplay.name(entry.filename)) is no longer in this folder."
            return
        }
        do {
            try await backend.rename(oldPath: entry.path, newPath: join(currentPath, trimmed))
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func delete(_ entry: SFTPClient.DirectoryEntry) async {
        guard await confirmedFolder(currentPath, action: "Deleting") != nil else { return }
        // Use the refreshed entry so a file replaced by a folder is not removed as a file.
        guard let current = entries.first(where: { $0.path == entry.path }) else {
            errorMessage = "\(RemoteNameDisplay.name(entry.filename)) is no longer in this folder."
            return
        }
        // The user confirmed what was on screen, which the refresh may have shown to be something else by now.
        guard current.kind == entry.kind else {
            errorMessage = "\(RemoteNameDisplay.name(entry.filename)) has changed on the server. Check it, then delete it again."
            return
        }
        do {
            if current.isDirectory {
                try await backend.removeDirectory(path: entry.path)
            } else {
                try await backend.removeFile(path: entry.path)
            }
            entries.removeAll { $0.path == entry.path }
            await refresh()
        } catch {
            errorMessage = deletionFailure(error, isDirectory: current.isDirectory)
        }
    }

    /// Servers mostly refuse to delete a folder that is not empty with a bare "Failure".
    private func deletionFailure(_ error: Error, isDirectory: Bool) -> String {
        guard isDirectory, case SFTPError.serverFailure(let message) = error else {
            return error.localizedDescription
        }
        return message.isEmpty ? "The folder may not be empty." : "The folder may not be empty. The server said: \(message)"
    }

    func deleteEntries(matching paths: Set<String>) async -> RemoteBrowserDeleteResult {
        let shownKinds = Dictionary(entries.map { ($0.path, $0.kind) }, uniquingKeysWith: { first, _ in first })
        guard await confirmedFolder(currentPath, action: "Deleting") != nil else {
            return RemoteBrowserDeleteResult(
                deletedPaths: [],
                failedPaths: paths,
                deletedCount: 0,
                failedCount: paths.count,
                failureReasons: Dictionary(paths.map { ($0, "Could not refresh details from the server.") }, uniquingKeysWith: { first, _ in first })
            )
        }
        let selectedEntries = entries.filter { paths.contains($0.path) }
        let goneCount = paths.subtracting(selectedEntries.map(\.path)).count
        guard !selectedEntries.isEmpty else {
            errorMessage = goneCount > 0
                ? "The selected items are no longer in this folder."
                : "Select one or more files or folders to delete."
            return RemoteBrowserDeleteResult(
                deletedPaths: [],
                failedPaths: [],
                deletedCount: 0,
                failedCount: 0
            )
        }

        var deletedCount = 0
        var firstFailure: String?
        var failureCount = 0
        var deletedPaths = Set<String>()
        var failedPaths = Set<String>()
        var reasons: [String: String] = [:]
        itemFailures = [:]

        for entry in selectedEntries {
            // The user chose what was on screen, which the refresh may have shown to be something else by now.
            if let shown = shownKinds[entry.path], shown != entry.kind {
                failureCount += 1
                failedPaths.insert(entry.path)
                reasons[entry.path] = "This item has changed on the server. Check it, then delete it again."
                if firstFailure == nil {
                    firstFailure = "\(RemoteNameDisplay.name(entry.filename)): This item has changed on the server."
                }
                continue
            }
            do {
                if entry.isDirectory {
                    try await backend.removeDirectory(path: entry.path)
                } else {
                    try await backend.removeFile(path: entry.path)
                }
                deletedCount += 1
                deletedPaths.insert(entry.path)
            } catch {
                let reason = deletionFailure(error, isDirectory: entry.isDirectory)
                failureCount += 1
                failedPaths.insert(entry.path)
                reasons[entry.path] = reason
                if firstFailure == nil {
                    firstFailure = "\(RemoteNameDisplay.name(entry.filename)): \(reason)"
                }
            }
        }

        entries.removeAll { deletedPaths.contains($0.path) }
        await refresh()
        itemFailures = reasons

        let goneNote = goneCount > 0 ? " \(TermexDesign.plural(goneCount, "selected item")) \(goneCount == 1 ? "was" : "were") no longer in this folder." : ""
        guard failureCount > 0 else {
            if goneCount > 0 {
                errorMessage = "Deleted \(TermexDesign.plural(deletedCount, "item")).\(goneNote)"
            }
            return RemoteBrowserDeleteResult(
                deletedPaths: deletedPaths,
                failedPaths: failedPaths,
                deletedCount: deletedCount,
                failedCount: failureCount
            )
        }
        if deletedCount > 0 {
            errorMessage = "Deleted \(TermexDesign.plural(deletedCount, "item")).\(goneNote) Failed to delete \(TermexDesign.plural(failureCount, "item")). First failure: \(firstFailure ?? "Unknown error.")"
        } else {
            errorMessage = "Failed to delete \(TermexDesign.plural(failureCount, "item")).\(goneNote) First failure: \(firstFailure ?? "Unknown error.")"
        }
        return RemoteBrowserDeleteResult(
            deletedPaths: deletedPaths,
            failedPaths: failedPaths,
            deletedCount: deletedCount,
            failedCount: failureCount,
            failureReasons: reasons
        )
    }

    func enqueueUpload(_ urls: [URL]) {
        guard let transferEngine = requireTransferEngine(action: "Upload") else { return }
        // The folder on screen now is captured with the batch; later navigation cannot redirect it.
        let result = uploadCoordinator.submit(
            urls: urls,
            engine: transferEngine,
            serverName: serverName,
            destination: .folder(currentPath)
        )
        switch result {
        case .enqueued(let plan):
            noteUploadQueued(plan)
        case .awaitingConfirmation:
            break
        case .rejected:
            if !urls.isEmpty {
                errorMessage = "Finish the upload that is waiting for confirmation first."
            }
        }
    }

    func confirmPendingUpload(dontShowAgain: Bool, folder: String?) {
        if let plan = uploadCoordinator.confirm(dontShowAgain: dontShowAgain, folder: folder) {
            noteUploadQueued(plan)
        }
    }

    private func noteUploadQueued(_ plan: UploadPlan) {
        transferNotice = plan.count == 1
            ? "Uploading \(RemoteNameDisplay.name(plan.items[0].url.lastPathComponent)). Track it in Transfers."
            : "Uploading \(plan.count) files. Track them in Transfers."
    }

    @discardableResult
    func enqueueDownload(_ entry: SFTPClient.DirectoryEntry) -> Bool {
        guard let transferEngine = requireTransferEngine(action: "Download") else { return false }
        let eligibility = RemoteBrowserDownloadEligibility(entry)
        guard eligibility.isEligible else {
            errorMessage = eligibility.reason
            return false
        }
        queue([entry], in: transferEngine)
        return true
    }

    /// Downloads the file of an editor that can't show it. A link will do here, because its target was just read as a file.
    func downloadInsteadOfEditing(_ editor: RemoteFileEditorViewModel) {
        defer { self.editor = nil }
        guard let transferEngine = requireTransferEngine(action: "Download") else { return }
        let path = editor.draft.remotePath
        let listed = entries.first { $0.path == path && $0.kind == .file }
        queue([SFTPClient.DirectoryEntry(
            filename: (path as NSString).lastPathComponent,
            path: path,
            longname: "",
            attrs: listed?.attrs ?? SFTPFileAttributes(),
            kind: .file
        )], in: transferEngine)
    }

    private func queue(_ downloads: [SFTPClient.DirectoryEntry], in transferEngine: TransferEngine) {
        let batchID = UUID()
        transferEngine.enqueueDownloads(
            downloads.map { (remotePath: $0.path, localFinal: defaultLocalDir.appendingPathComponent($0.filename)) },
            batchID: batchID
        )
        // The listing has the sizes already, so that progress counts the files that still wait. The size of a folder
        // entry says nothing about what is in it.
        var sizes: [String: Int64] = [:]
        for entry in downloads where !entry.isDirectory {
            sizes[entry.path] = entry.attrs.size.map { Int64(clamping: $0) }
        }
        for record in transferEngine.active where record.batchID == batchID {
            record.bytesTotal = sizes[record.remotePath] ?? 0
        }
        transferNotice = downloads.count == 1
            ? "Downloading \(RemoteNameDisplay.name(downloads[0].filename)). Track it in Transfers."
            : "Downloading \(downloads.count) items. Track them in Transfers."
    }

    /// Queues the eligible entries and reports the rest; ineligible entries are never submitted.
    @discardableResult
    func enqueueDownloads(_ entries: [SFTPClient.DirectoryEntry]) -> RemoteBrowserDownloadResult {
        guard let transferEngine = requireTransferEngine(action: "Download") else {
            let reason = "Download is available after SSH authentication is complete."
            return RemoteBrowserDownloadResult(
                queuedPaths: [],
                failedPaths: Set(entries.map(\.path)),
                failureReasons: Dictionary(entries.map { ($0.path, reason) }, uniquingKeysWith: { first, _ in first })
            )
        }
        var eligible: [SFTPClient.DirectoryEntry] = []
        var reasons: [String: String] = [:]
        for entry in entries {
            if let reason = RemoteBrowserDownloadEligibility(entry).reason {
                reasons[entry.path] = reason
            } else {
                eligible.append(entry)
            }
        }
        itemFailures = reasons
        if !eligible.isEmpty {
            queue(eligible, in: transferEngine)
        }
        return RemoteBrowserDownloadResult(
            queuedPaths: Set(eligible.map(\.path)),
            failedPaths: Set(reasons.keys),
            failureReasons: reasons
        )
    }

    /// Batch download from a selection: queued items are done, the rest stay selected with reasons.
    func downloadSelection(matching paths: Set<String>) -> RemoteBrowserDownloadResult {
        let selectedEntries = entries.filter { paths.contains($0.path) }
        var result = enqueueDownloads(selectedEntries)
        let known = Set(selectedEntries.map(\.path))
        for missing in paths.subtracting(known) {
            result.failedPaths.insert(missing)
            result.failureReasons[missing] = "No longer in this folder."
        }
        itemFailures = result.failureReasons
        if !result.failedPaths.isEmpty {
            let queued = result.queuedPaths.count
            let failed = result.failedPaths.count
            let noun = failed == 1 ? "item" : "items"
            errorMessage = queued > 0
                ? "Queued \(queued) of \(paths.count). \(failed) \(noun) could not be downloaded and stay selected."
                : "\(failed) selected \(noun) could not be downloaded."
        }
        return result
    }

    func handleUploadImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            enqueueUpload(urls)
        case .failure(let error):
            errorMessage = "Upload selection failed: \(error.localizedDescription)"
        }
    }

    /// The mode as `chmod` takes it. Setuid, setgid and sticky are part of it: the mode is sent as a whole, so
    /// leaving them out would clear them.
    nonisolated static func modeText(_ permissions: UInt32) -> String {
        let digits = String(permissions & 0o7777, radix: 8)
        return String(repeating: "0", count: max(0, 3 - digits.count)) + digits
    }

    nonisolated static func hasSpecialBits(_ permissions: UInt32) -> Bool {
        permissions & 0o7000 != 0
    }

    /// The mode that a batch starts with: the one all entries have, or nothing. One entry's mode must not be
    /// suggested for others that differ from it.
    nonisolated static func commonModeText(of entries: [SFTPClient.DirectoryEntry]) -> String {
        let modes = Set(entries.map { $0.attrs.permissions.map(modeText) })
        guard modes.count == 1, let mode = modes.first ?? nil else { return "" }
        return mode
    }

    func chmod(_ entry: SFTPClient.DirectoryEntry, permissionsText: String) async {
        let cleaned = permissionsText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let permissions = UInt32(cleaned, radix: 8) else {
            errorMessage = "Enter an octal mode like 644 or 755."
            return
        }
        guard await confirmedFolder(currentPath, action: "Changing the mode") != nil else { return }
        guard entries.contains(where: { $0.path == entry.path }) else {
            errorMessage = "\(RemoteNameDisplay.name(entry.filename)) is no longer in this folder."
            return
        }
        do {
            try await backend.chmod(path: entry.path, permissions: permissions)
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func chmodEntries(matching paths: Set<String>, permissionsText: String) async -> RemoteBrowserChmodResult {
        let cleaned = permissionsText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let permissions = UInt32(cleaned, radix: 8) else {
            errorMessage = "Enter an octal mode like 644 or 755."
            return RemoteBrowserChmodResult(
                updatedPaths: [],
                failedPaths: paths,
                updatedCount: 0,
                failedCount: paths.count
            )
        }

        guard await confirmedFolder(currentPath, action: "Changing the mode") != nil else {
            return RemoteBrowserChmodResult(
                updatedPaths: [],
                failedPaths: paths,
                updatedCount: 0,
                failedCount: paths.count,
                failureReasons: Dictionary(paths.map { ($0, "Could not refresh details from the server.") }, uniquingKeysWith: { first, _ in first })
            )
        }
        let selectedEntries = entries.filter { paths.contains($0.path) }
        guard !selectedEntries.isEmpty else {
            errorMessage = "Select one or more files or folders to update mode."
            return RemoteBrowserChmodResult(
                updatedPaths: [],
                failedPaths: [],
                updatedCount: 0,
                failedCount: 0
            )
        }

        var updatedCount = 0
        var firstFailure: String?
        var failureCount = 0
        var updatedPaths = Set<String>()
        var failedPaths = Set<String>()
        var reasons: [String: String] = [:]
        itemFailures = [:]

        for entry in selectedEntries {
            do {
                try await backend.chmod(path: entry.path, permissions: permissions)
                updatedCount += 1
                updatedPaths.insert(entry.path)
            } catch {
                failureCount += 1
                failedPaths.insert(entry.path)
                reasons[entry.path] = error.localizedDescription
                if firstFailure == nil {
                    firstFailure = "\(RemoteNameDisplay.name(entry.filename)): \(error.localizedDescription)"
                }
            }
        }

        await refresh()
        itemFailures = reasons

        guard failureCount > 0 else {
            return RemoteBrowserChmodResult(
                updatedPaths: updatedPaths,
                failedPaths: failedPaths,
                updatedCount: updatedCount,
                failedCount: failureCount
            )
        }
        if updatedCount > 0 {
            errorMessage = "Updated mode for \(TermexDesign.plural(updatedCount, "item")). Failed for \(TermexDesign.plural(failureCount, "item")). First failure: \(firstFailure ?? "Unknown error.")"
        } else {
            errorMessage = "Failed to update mode for \(TermexDesign.plural(failureCount, "item")). First failure: \(firstFailure ?? "Unknown error.")"
        }
        return RemoteBrowserChmodResult(
            updatedPaths: updatedPaths,
            failedPaths: failedPaths,
            updatedCount: updatedCount,
            failedCount: failureCount,
            failureReasons: reasons
        )
    }

    func editorViewModel(for entry: SFTPClient.DirectoryEntry) -> RemoteFileEditorViewModel? {
        guard !entry.isDirectory else { return nil }
        return editorViewModel(forPath: entry.path)
    }

    private func editorViewModel(forPath path: String) -> RemoteFileEditorViewModel {
        RemoteFileEditorViewModel(
            draft: RemoteEditDraft(
                serverID: serverID,
                remotePath: path,
                originalHash: nil,
                contents: Data()
            ),
            backend: backend
        )
    }

    /// Runs a write from `editor` to its end, even when its sheet is closed meanwhile. In that case the result is
    /// shown here: a notice if the text reached the server, otherwise the editor again, with the text still in it.
    func finishSave(
        in editor: RemoteFileEditorViewModel,
        closesEditor: Bool = true,
        _ write: @MainActor () async -> Bool
    ) async {
        savesInProgress += 1
        let saved = await write()
        savesInProgress -= 1
        // Removes the draft of what was saved. After a failure Files may be gone too, so the text is kept on the device.
        if saved || self.editor !== editor { updateDraft(of: editor) }
        if self.editor === editor {
            if saved && closesEditor { self.editor = nil }
        } else if saved {
            transferNotice = closesEditor ? "Saved \(RemoteNameDisplay.name(editor.title))." : editor.copyNotice
        } else {
            unsavedEditors.append(editor)
            showUnsavedEditor()
        }
    }

    /// Called when Termex leaves the foreground, because iOS can end it there without another word.
    func keepDrafts() {
        for open in [editor].compactMap({ $0 }) + unsavedEditors {
            updateDraft(of: open)
        }
    }

    /// Stores the text of an editor that has unsaved changes, and removes it once there are none. When two windows edit
    /// the same file, the text that was changed last is the one that stays.
    func updateDraft(of editor: RemoteFileEditorViewModel) {
        guard editor.hasUnsavedChanges, let originalHash = editor.draft.originalHash else {
            discardDraft(of: editor)
            return
        }
        if let stored = draftStore.load(serverID: serverID, remotePath: editor.draft.remotePath),
           stored.storedFile != keptDrafts[editor.id]?.storedFile, stored.lastEdit > editor.textEditedAt {
            return
        }
        let draft = RemoteEditorDraft(
            serverID: serverID,
            remotePath: editor.draft.remotePath,
            originalHash: originalHash,
            originalContents: editor.draft.contents,
            text: editor.text,
            savedAt: Date(),
            editedAt: editor.textEditedAt
        )
        do {
            keptDrafts[editor.id] = try draftStore.save(draft)
        } catch {
            Log.general.error("Failed to keep an editor draft: \(error.localizedDescription, privacy: .private)")
        }
    }

    func discardDraft(of editor: RemoteFileEditorViewModel) {
        guard let kept = keptDrafts.removeValue(forKey: editor.id) else { return }
        draftStore.remove(kept)
    }

    func removeExpiredDrafts() {
        draftStore.removeExpired()
    }

    /// Opens the file with the text of the draft. It counts as an edit of the version it was typed over.
    func restore(_ draft: RemoteEditorDraft) async {
        let restored = RemoteFileEditorViewModel(
            draft: RemoteEditDraft(
                serverID: serverID,
                remotePath: draft.remotePath,
                originalHash: nil,
                contents: Data()
            ),
            backend: RestoredDraftBackend(draft: draft, backend: backend)
        )
        await restored.load()
        guard editor == nil else { return }
        restored.text = draft.text
        // Showing the text again is not an edit.
        restored.textEditedAt = draft.lastEdit
        keptDrafts[restored.id] = draft
        editor = restored
    }

    /// Drops the draft and opens the file as it is on the server.
    func discard(_ draft: RemoteEditorDraft) {
        draftStore.remove(draft)
        guard editor == nil else { return }
        editor = editorViewModel(forPath: draft.remotePath)
    }

    /// Shows an editor whose save failed after it was closed, once no other editor is open.
    func showUnsavedEditor() {
        guard editor == nil, !unsavedEditors.isEmpty else { return }
        editor = unsavedEditors.removeFirst()
    }

    func close() async {
        // An open editor or a running save still needs the session, which then ends with the backend.
        guard editor == nil, savesInProgress == 0 else { return }
        await backend.close()
    }

    func load(path: String, quietly: Bool = false) async {
        // Only the most recently requested load may publish; earlier, slower ones are dropped.
        loadGeneration &+= 1
        let generation = loadGeneration
        requestedPath = path
        // After a change the list stays on screen while it is read again.
        if !quietly { isLoading = true }
        errorMessage = nil
        var resolvedPath = path
        do {
            if path == "~" { resolvedPath = try await backend.homeDirectory() }
            let listed = try await backend.listDirectory(resolvedPath)
            guard generation == loadGeneration else { return }
            if resolvedPath != currentPath { itemFailures = [:] }
            entries = listed
            currentPath = resolvedPath
            requestedPath = resolvedPath
            listingState = .live
            isLoading = false
            if path == "~" {
                homeFolder = resolvedPath
                saveOfflineHome(resolvedPath)
            }
            // A newer load can have started when this is done, so it is the last step.
            await saveOfflineSnapshot(path: resolvedPath, entries: listed)
            return
        } catch {
            guard generation == loadGeneration else { return }
            if error is CancellationError || Task.isCancelled {
                isLoading = false
                return
            }
            let reason = error.localizedDescription
            // The server names the home folder, so without it the name from last time is used.
            let cachedPath = resolvedPath == "~" ? offlineHome() ?? resolvedPath : resolvedPath
            if !loadOfflineSnapshot(path: cachedPath, reason: reason) {
                listingState = .unavailable(path: path, reason: reason)
            } else if path == "~" {
                homeFolder = currentPath
            }
        }
        isLoading = false
    }

    /// Encodes and writes away from the main actor, one after the other, so that an older listing cannot overwrite a
    /// newer one.
    private func saveOfflineSnapshot(path: String, entries: [SFTPClient.DirectoryEntry]) async {
        let previous = snapshotWrite
        let write = Task.detached(priority: .utility) { [serverID, offlineCache, capturedAt = Date()] in
            await previous?.value
            let snapshot = OfflineRemoteDirectorySnapshot(
                serverID: serverID,
                remotePath: path,
                capturedAt: capturedAt,
                entries: entries.map { entry in
                    OfflineRemoteDirectoryEntry(
                        filename: entry.filename,
                        path: entry.path,
                        kindRaw: Self.kindRawValue(for: entry.kind),
                        size: entry.attrs.size
                    )
                }
            )
            try? offlineCache.save(snapshot)
        }
        snapshotWrite = write
        await write.value
    }

    /// Notes where "~" leads, as a listing of "~" that holds nothing but the home folder.
    private func saveOfflineHome(_ path: String) {
        let home = OfflineRemoteDirectoryEntry(filename: "~", path: path, kindRaw: "directory", size: nil)
        try? offlineCache.save(OfflineRemoteDirectorySnapshot(
            serverID: serverID, remotePath: "~", capturedAt: Date(), entries: [home]
        ))
    }

    private func offlineHome() -> String? {
        (try? offlineCache.loadDirectory(serverID: serverID, remotePath: "~"))?.entries.first?.path
    }

    private func loadOfflineSnapshot(path: String, reason: String) -> Bool {
        guard let snapshot = try? offlineCache.loadDirectory(serverID: serverID, remotePath: path) else {
            return false
        }
        if snapshot.remotePath != currentPath { itemFailures = [:] }
        currentPath = snapshot.remotePath
        listingState = .cached(capturedAt: snapshot.capturedAt, reason: reason)
        // Snapshots saved before names were validated may hold unsafe entries.
        entries = snapshot.entries.filter { SFTPClient.isSafeEntryName($0.filename) }.map { cached in
            SFTPClient.DirectoryEntry(
                filename: cached.filename,
                path: cached.path,
                longname: cached.filename,
                // A name-only snapshot: size, permissions and dates are unknown, never inferred.
                attrs: SFTPFileAttributes(),
                kind: directoryEntryKind(rawValue: cached.kindRaw)
            )
        }
        return true
    }

    nonisolated private static func kindRawValue(for kind: SFTPClient.DirectoryEntry.Kind) -> String {
        switch kind {
        case .directory: return "directory"
        case .file: return "file"
        case .symlink: return "symlink"
        case .unknown: return "unknown"
        }
    }

    private func directoryEntryKind(rawValue: String) -> SFTPClient.DirectoryEntry.Kind {
        switch rawValue {
        case "directory": return .directory
        case "file": return .file
        case "symlink": return .symlink
        default: return .unknown
        }
    }

    private func validatedName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Scalar-based, like listings: a "/" fused into a grapheme cluster (ZWJ, combining mark) still counts.
        guard !trimmed.isEmpty, SFTPClient.isSafeEntryName(trimmed) else {
            errorMessage = "Enter a name that is not empty and contains no slash or NUL. Dot and dot-dot are not valid names."
            return nil
        }
        return trimmed
    }

    private func join(_ directory: String, _ name: String) -> String {
        if directory == "/" {
            return "/\(name)"
        }
        if directory.hasSuffix("/") {
            return directory + name
        }
        return "\(directory)/\(name)"
    }

    private func requireTransferEngine(action: String) -> TransferEngine? {
        guard let transferEngine else {
            errorMessage = "\(action) is available after SSH authentication is complete."
            return nil
        }
        return transferEngine
    }
}

final class LiveRemoteFileBrowserBackend: RemoteFileBrowserBackend, @unchecked Sendable {
    private let context: TransferConnectionContext
    private let client: SSHClient
    // Concurrent callers must share one session; see `SFTPSessionGate`.
    private let sessionGate = SFTPSessionGate()

    init(context: TransferConnectionContext, client: SSHClient = .shared) {
        self.context = context
        self.client = client
    }

    func homeDirectory() async throws -> String {
        try await withSFTP(repeatable: true) { try await $0.realpath(".") }
    }

    func listDirectory(_ path: String) async throws -> [SFTPClient.DirectoryEntry] {
        try await withSFTP(repeatable: true) { try await $0.listDirectory(path) }
    }

    func remoteIsDirectory(_ path: String) async throws -> Bool {
        let attrs = try await withSFTP(repeatable: true) { try await $0.stat(path: path) }
        guard let permissions = attrs.permissions else { return false }
        return (permissions & 0o170000) == 0o040000
    }

    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile {
        let file = try await withSFTP(repeatable: true) { try await $0.readFile(path: path) }
        return RemoteEditDraft.LoadedFile(contents: file.contents, hash: file.hash)
    }

    func saveFile(path: String, contents: Data) async throws -> String {
        try await withSFTP { try await $0.writeFile(path: path, contents: contents) }
    }

    func saveNewFile(path: String, contents: Data) async throws -> String {
        do {
            return try await withSFTP { try await $0.writeFile(path: path, contents: contents, replacing: false) }
        } catch is SFTPTargetExistsError {
            throw RemoteFileAlreadyExistsError(path: path)
        }
    }

    func createDirectory(path: String) async throws {
        try await withSFTP { try await $0.createDirectory(path: path) }
    }

    func rename(oldPath: String, newPath: String) async throws {
        try await withSFTP { try await $0.rename(oldPath: oldPath, newPath: newPath) }
    }

    func removeFile(path: String) async throws {
        try await withSFTP { try await $0.removeFile(path: path) }
    }

    func removeDirectory(path: String) async throws {
        try await withSFTP { try await $0.removeDirectory(path: path) }
    }

    func chmod(path: String, permissions: UInt32) async throws {
        try await withSFTP { try await $0.chmod(path: path, permissions: permissions) }
    }

    func close() async {
        await sessionGate.close()
    }

    /// Runs `operation` on the shared session. A session that has died with its connection is dropped, so that the
    /// next call opens a new one. A read is repeated once on it; a change is not, because its outcome is unknown.
    private func withSFTP<T: Sendable>(
        repeatable: Bool = false,
        _ operation: (SFTPClient) async throws -> T
    ) async throws -> T {
        var mayRepeat = repeatable
        while true {
            let session = try await sftpSession()
            do {
                return try await operation(SFTPClient(session: session))
            } catch where Self.isConnectionLoss(error) {
                await sessionGate.discard(session)
                guard mayRepeat, !Task.isCancelled else { throw SFTPError.connectionLost }
                mayRepeat = false
            }
        }
    }

    private static func isConnectionLoss(_ error: Error) -> Bool {
        if let sftpError = error as? SFTPError {
            switch sftpError {
            case .channelClosed, .noConnection, .connectionLost:
                return true
            default:
                return false
            }
        }
        // What a pending request, or a write to a closed channel, ends with when the transport goes away.
        return error is ChannelError || error is NIOSSHError || error is IOError
    }

    private func sftpSession() async throws -> SFTPSession {
        try await sessionGate.open(using: { [client, context] in
            try await client.openSFTP(
                on: context.host,
                auth: context.auth,
                proxyHops: context.proxyHops,
                forwardAgent: context.forwardAgent,
                agentProvider: context.agentProvider,
                keepAliveInterval: context.keepAliveInterval
            )
        })
    }
}

struct RemoteFileBrowserSheet: View {
    @State private var viewModel: RemoteFileBrowserViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var editMode: EditMode = .inactive
    @State private var showingUploadImporter = false
    @State private var showingNewFolder = false
    @State private var newFolderName = ""
    @State private var renameTarget: SFTPClient.DirectoryEntry?
    @State private var renameName = ""
    @State private var chmodTarget: SFTPClient.DirectoryEntry?
    @State private var chmodMode = ""
    @State private var showingBatchChmod = false
    @State private var batchChmodMode = ""
    @State private var infoEntry: SFTPClient.DirectoryEntry?
    @State private var selectedEntryPaths: Set<String> = []

    init(viewModel: RemoteFileBrowserViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        NavigationStack {
            List(selection: $selectedEntryPaths) {
                if viewModel.isDemo {
                    Section {
                        Label("Demo Mode: simulated files, nothing is sent over the network.", systemImage: "sparkles")
                            .font(TermexDesign.Typography.helper)
                            .accessibilityIdentifier("remoteFiles.demoNotice")
                    }
                }

                Section {
                    Button {
                        Task { await viewModel.goUp() }
                    } label: {
                        Label("Parent Folder", systemImage: "arrow.up")
                    }
                    .disabled(viewModel.currentPath == "/")
                }

                if let notice = viewModel.transferNotice {
                    Section {
                        Label(RemoteNameDisplay.message(notice), systemImage: "arrow.up.arrow.down.circle")
                            .font(TermexDesign.Typography.helper)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("remoteFiles.transferNotice")
                    }
                }

                Section {
                    locationSummary
                    listingBanner
                }

                Section {
                    if viewModel.isLoading || viewModel.listingState == .notLoaded {
                        ProgressView()
                            .accessibilityLabel("Loading folder")
                    } else if case .unavailable(_, _) = viewModel.listingState, viewModel.entries.isEmpty {
                        // Unavailable: nothing to show for this folder, and no earlier listing to fall back on.
                    } else if viewModel.entries.isEmpty {
                        Text("Folder is empty.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.entries) { entry in
                            entryControl(for: entry)
                            .tag(entry.path)
                            .swipeActions(edge: .leading) {
                                Button {
                                    viewModel.enqueueDownload(entry)
                                } label: {
                                    Label("Download", systemImage: "arrow.down.doc")
                                }
                                .disabled(!RemoteBrowserDownloadEligibility(entry).isEligible)
                                if !entry.isDirectory {
                                    Button {
                                        Task { await viewModel.open(entry) }
                                    } label: {
                                        Label("Edit", systemImage: "square.and.pencil")
                                    }
                                }
                                Button {
                                    infoEntry = entry
                                } label: {
                                    Label("Info", systemImage: "info.circle")
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    viewModel.pendingDeletion = .single(entry)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button {
                                    renameTarget = entry
                                    renameName = entry.filename
                                } label: {
                                    Label("Rename", systemImage: "pencil")
                                }
                                Button {
                                    chmodTarget = entry
                                    chmodMode = defaultMode(for: entry)
                                } label: {
                                    Label("Mode", systemImage: "lock")
                                }
                                .disabled(!viewModel.hasConfirmedMetadata)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Files")
            .screenTitleStyle()
            .sheet(item: Binding(
                get: { viewModel.uploadCoordinator.prompt },
                set: { if $0 == nil { viewModel.uploadCoordinator.cancel() } }
            )) { prompt in
                PreTransferWarningSheet(
                    prompt: prompt,
                    onConfirm: { dontShowAgain, folder in
                        viewModel.confirmPendingUpload(dontShowAgain: dontShowAgain, folder: folder)
                    },
                    onCancel: { viewModel.uploadCoordinator.cancel() }
                )
            }
            .onChange(of: viewModel.currentPath) { _, _ in
                selectedEntryPaths.removeAll()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .disabled(viewModel.isSavingAfterClose)
                }
                ToolbarItem(placement: .bottomBar) {
                    if isEditing {
                        Button {
                            let result = viewModel.downloadSelection(matching: selectedEntryPaths)
                            // Queued items are done; failed ones stay selected, with reasons beside them.
                            selectedEntryPaths = result.failedPaths
                        } label: {
                            Label("Download Selected", systemImage: "arrow.down.doc")
                        }
                        .disabled(selectedEntryPaths.isEmpty)
                        .accessibilityIdentifier("remoteFiles.downloadSelected")
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    if isEditing {
                        Button {
                            batchChmodMode = defaultBatchMode(for: selectedEntryPaths)
                            showingBatchChmod = true
                        } label: {
                            Label("Mode Selected", systemImage: "lock")
                        }
                        .disabled(selectedEntryPaths.isEmpty || !viewModel.hasConfirmedMetadata)
                        .accessibilityIdentifier("remoteFiles.modeSelected")
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    if isEditing {
                        Button(role: .destructive) {
                            viewModel.pendingDeletion = .selection(selectedEntryPaths)
                        } label: {
                            Label("Delete Selected", systemImage: "trash")
                        }
                        .disabled(selectedEntryPaths.isEmpty || !viewModel.hasConfirmedMetadata)
                        .accessibilityIdentifier("remoteFiles.deleteSelected")
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("New Folder", systemImage: "folder.badge.plus") {
                        showingNewFolder = true
                    }
                    .accessibilityIdentifier("remoteFiles.newFolder")
                    Button("Upload", systemImage: "arrow.up.doc") {
                        showingUploadImporter = true
                    }
                    .accessibilityIdentifier("remoteFiles.upload")
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        Task { await viewModel.load() }
                    }
                    .accessibilityIdentifier("remoteFiles.refresh")
                    EditButton()
                }
            }
            // Outside the toolbar, so that the Edit button, the list and `isEditing` share one value.
            .environment(\.editMode, $editMode)
            .task {
                viewModel.removeExpiredDrafts()
                await viewModel.load()
            }
            .confirmationDialog(
                viewModel.pendingDeletion?.title ?? "Delete",
                isPresented: Binding(
                    get: { viewModel.pendingDeletion != nil },
                    set: { if !$0 { viewModel.pendingDeletion = nil } }
                ),
                titleVisibility: .visible,
                presenting: viewModel.pendingDeletion
            ) { pending in
                Button("Delete", role: .destructive) {
                    switch pending {
                    case .single(let entry):
                        Task { await viewModel.delete(entry) }
                    case .selection(let paths):
                        let directory = viewModel.currentPath
                        Task {
                            let result = await viewModel.deleteEntries(matching: paths)
                            if viewModel.currentPath == directory && selectedEntryPaths == paths {
                                selectedEntryPaths = result.failedPaths
                            }
                        }
                    }
                }
                Button("Cancel", role: .cancel) { viewModel.pendingDeletion = nil }
            }
            .alert("Remote Files", isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(RemoteNameDisplay.message(viewModel.errorMessage ?? ""))
            }
            .alert("New Folder", isPresented: $showingNewFolder) {
                TextField("Name", text: $newFolderName)
                Button("Create") {
                    let name = newFolderName
                    let folder = viewModel.currentPath
                    newFolderName = ""
                    Task { await viewModel.createFolder(named: name, in: folder) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Rename", isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )) {
                TextField("Name", text: $renameName)
                Button("Rename") {
                    guard let target = renameTarget else { return }
                    let name = renameName
                    renameTarget = nil
                    Task { await viewModel.rename(target, to: name) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Mode", isPresented: Binding(
                get: { chmodTarget != nil },
                set: { if !$0 { chmodTarget = nil } }
            )) {
                TextField("644", text: $chmodMode)
                    .keyboardType(.numberPad)
                Button("Apply") {
                    guard let target = chmodTarget else { return }
                    let mode = chmodMode
                    chmodTarget = nil
                    Task { await viewModel.chmod(target, permissionsText: mode) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let permissions = chmodTarget?.attrs.permissions, RemoteFileBrowserViewModel.hasSpecialBits(permissions) {
                    Text("The first of the four digits sets the setuid, setgid and sticky bits. A mode without it removes them.")
                }
            }
            .alert("Batch Mode", isPresented: $showingBatchChmod) {
                TextField("644", text: $batchChmodMode)
                    .keyboardType(.numberPad)
                Button("Apply") {
                    let selectedPaths = selectedEntryPaths
                    let mode = batchChmodMode
                    Task {
                        let result = await viewModel.chmodEntries(matching: selectedPaths, permissionsText: mode)
                        if selectedEntryPaths == selectedPaths {
                            selectedEntryPaths = result.failedPaths
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(batchModeMessage)
            }
            .fileImporter(
                isPresented: $showingUploadImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                viewModel.handleUploadImportResult(result)
            }
            .sheet(item: $viewModel.editor, onDismiss: { viewModel.showUnsavedEditor() }) { editor in
                RemoteFileEditorSheet(viewModel: editor, browser: viewModel)
            }
            .sheet(item: $infoEntry) { entry in
                RemoteFileInfoSheet(entry: entry)
            }
            .modifier(EditorDraftKeeping(viewModel: viewModel))
        }
        .interactiveDismissDisabled(viewModel.isSavingAfterClose)
        // Covers every way of closing the sheet: Done, a swipe and the keyboard.
        .onDisappear {
            Task { await viewModel.close() }
        }
    }

    private func icon(for entry: SFTPClient.DirectoryEntry) -> String {
        switch entry.kind {
        case .directory: return "folder"
        case .symlink: return "link"
        case .file: return "doc"
        case .unknown: return "questionmark.square"
        }
    }

    @ViewBuilder
    private func entryControl(for entry: SFTPClient.DirectoryEntry) -> some View {
        if isEditing {
            entryLabel(for: entry)
        } else {
            Button {
                Task { await viewModel.open(entry) }
            } label: {
                entryLabel(for: entry)
            }
        }
    }

    private func entryLabel(for entry: SFTPClient.DirectoryEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon(for: entry))
                .foregroundStyle(.tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(RemoteNameDisplay.name(entry.filename))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(RemoteNameDisplay.message(detail(for: entry)))
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var cachedListing: Bool {
        if case .cached = viewModel.listingState { return true }
        return false
    }

    private var locationSummary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(RemoteNameDisplay.name(viewModel.currentPath))
                .font(TermexDesign.Typography.body)
                .lineLimit(2)
                .truncationMode(.head)
                .accessibilityIdentifier("remoteFiles.currentPath")
            if isEditing {
                Text(selectionSummary)
                    .font(TermexDesign.Typography.helper)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("remoteFiles.selectionSummary")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var selectionSummary: String {
        let count = selectedEntryPaths.count
        guard count > 0 else { return "Nothing selected" }
        let blocked = viewModel.entries.filter {
            selectedEntryPaths.contains($0.path) && !RemoteBrowserDownloadEligibility($0).isEligible
        }.count
        var text = "\(count) selected"
        if blocked > 0 {
            text += blocked == 1 ? ". 1 item can't be downloaded." : ". \(blocked) items can't be downloaded."
        }
        return text
    }

    @ViewBuilder
    private var listingBanner: some View {
        switch viewModel.listingState {
        case .cached(let capturedAt, let reason):
            VStack(alignment: .leading, spacing: 4) {
                Label {
                    Text("Cached \(capturedAt, style: .relative) ago")
                } icon: {
                    Image(systemName: "externaldrive.badge.icloud")
                }
                .font(TermexDesign.Typography.helper)
                Text("Names only. Sizes and permissions are unknown until the folder is refreshed. \(RemoteNameDisplay.message(reason))")
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
                Button("Refresh") { Task { await viewModel.retry() } }
            }
            .accessibilityIdentifier("remoteFiles.cachedBanner")
        case .unavailable(let path, let reason):
            VStack(alignment: .leading, spacing: 4) {
                Label("Can't open \(RemoteNameDisplay.name(path))", systemImage: "exclamationmark.triangle")
                    .font(TermexDesign.Typography.helper)
                Text(RemoteNameDisplay.message(reason))
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
                if !viewModel.entries.isEmpty {
                    Text("Showing the previous listing of \(RemoteNameDisplay.name(viewModel.currentPath)).")
                        .font(TermexDesign.Typography.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Retry") { Task { await viewModel.retry() } }
            }
            .accessibilityIdentifier("remoteFiles.unavailableBanner")
        case .notLoaded, .live:
            EmptyView()
        }
    }

    private func detail(for entry: SFTPClient.DirectoryEntry) -> String {
        if let failure = viewModel.itemFailures[entry.path] {
            return "Not done: \(failure)"
        }
        if entry.isDirectory {
            return cachedListing ? "Folder · cached" : "Folder"
        }
        guard let size = entry.attrs.size else {
            return cachedListing ? "File · size unknown (—)" : "File"
        }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file)
    }

    private func defaultMode(for entry: SFTPClient.DirectoryEntry) -> String {
        // Unknown permissions stay blank rather than guessed.
        entry.attrs.permissions.map(RemoteFileBrowserViewModel.modeText) ?? ""
    }

    private func defaultBatchMode(for paths: Set<String>) -> String {
        RemoteFileBrowserViewModel.commonModeText(of: viewModel.entries.filter { paths.contains($0.path) })
    }

    private var batchModeMessage: String {
        let losesBits = viewModel.entries.contains { entry in
            guard selectedEntryPaths.contains(entry.path), let permissions = entry.attrs.permissions else { return false }
            return RemoteFileBrowserViewModel.hasSpecialBits(permissions)
        }
        let message = "Apply one octal mode to all selected files or folders."
        return losesBits
            ? message + " Some of them have setuid, setgid or sticky bits. A mode of three digits removes those."
            : message
    }

    private var isEditing: Bool {
        editMode.isEditing
    }
}

/// Keeps unsaved text of the editor while Termex is in the background, and offers it when its file is opened again.
private struct EditorDraftKeeping: ViewModifier {
    let viewModel: RemoteFileBrowserViewModel

    func body(content: Content) -> some View {
        content
            // The notification reaches a covered sheet too. It also comes for other windows, which does no harm.
            .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { _ in
                viewModel.keepDrafts()
            }
            .confirmationDialog(
                "Restore your unsaved changes?",
                isPresented: Binding(
                    get: { viewModel.draftOffer != nil },
                    set: { if !$0 { viewModel.draftOffer = nil } }
                ),
                titleVisibility: .visible,
                presenting: viewModel.draftOffer
            ) { draft in
                Button("Restore Changes") { Task { await viewModel.restore(draft) } }
                Button("Discard Changes", role: .destructive) { viewModel.discard(draft) }
                Button("Cancel", role: .cancel) {}
            } message: { draft in
                Text(message(for: draft))
            }
    }

    private func message(for draft: RemoteEditorDraft) -> String {
        let path = RemoteNameDisplay.name(draft.remotePath)
        let date = draft.savedAt.formatted(date: .abbreviated, time: .shortened)
        return "Termex kept changes to \(path) from \(date). They have not been saved on the server."
    }
}

/// What a list row has to shorten: the full name and path, with the size, mode and date.
private struct RemoteFileInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    let entry: SFTPClient.DirectoryEntry

    var body: some View {
        NavigationStack {
            List {
                Section("Name") {
                    Text(RemoteNameDisplay.name(entry.filename))
                }
                Section("Path") {
                    Text(RemoteNameDisplay.name(entry.path))
                        .accessibilityIdentifier("remoteFiles.info.path")
                }
                Section {
                    LabeledContent("Kind", value: kind)
                    if !entry.isDirectory {
                        LabeledContent("Size", value: size)
                    }
                    LabeledContent("Mode", value: entry.attrs.permissions.map(RemoteFileBrowserViewModel.modeText) ?? "Unknown")
                    LabeledContent("Modified", value: modified)
                }
            }
            .textSelection(.enabled)
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var kind: String {
        switch entry.kind {
        case .file: return "File"
        case .directory: return "Folder"
        case .symlink: return "Link"
        case .unknown: return "Unknown"
        }
    }

    private var size: String {
        entry.attrs.size.map { ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .file) } ?? "Unknown"
    }

    private var modified: String {
        entry.attrs.mtime.map {
            Date(timeIntervalSince1970: TimeInterval($0)).formatted(date: .abbreviated, time: .shortened)
        } ?? "Unknown"
    }
}

private struct RemoteFileEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: RemoteFileEditorViewModel
    /// Sees each save to its end, and shows the result if this sheet has been closed by then.
    let browser: RemoteFileBrowserViewModel
    @State private var confirmingDiscard = false
    @State private var confirmingCloseDuringSave = false
    @State private var confirmingReload = false
    @State private var confirmingOverwrite = false
    /// The user gave the changes up, so closing the editor must not keep them.
    @State private var discardsChanges = false

    init(viewModel: RemoteFileEditorViewModel, browser: RemoteFileBrowserViewModel) {
        _viewModel = State(initialValue: viewModel)
        self.browser = browser
    }

    var body: some View {
        @Bindable var viewModel = viewModel
        NavigationStack {
            content(viewModel: viewModel)
                .navigationTitle(RemoteNameDisplay.name(viewModel.title))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") {
                            if viewModel.isSaving {
                                confirmingCloseDuringSave = true
                            } else if viewModel.hasUnsavedChanges {
                                confirmingDiscard = true
                            } else {
                                dismiss()
                            }
                        }
                    }
                    if viewModel.isEditable {
                        ToolbarItem(placement: .confirmationAction) {
                            Button {
                                Task {
                                    await browser.finishSave(in: viewModel) { await viewModel.save() }
                                }
                            } label: {
                                if viewModel.isSaving {
                                    ProgressView()
                                } else {
                                    Text("Save")
                                }
                            }
                            .disabled(!viewModel.canSave)
                        }
                    }
                }
                .task {
                    // An editor that comes back after a failed save keeps its text.
                    if viewModel.isLoading { await viewModel.load() }
                }
                .onDisappear {
                    // The browser still needs the result of a running save.
                    if !viewModel.isSaving { viewModel.invalidate() }
                    // The sheet can also go because its terminal was closed, and nobody was asked then.
                    if !discardsChanges { browser.updateDraft(of: viewModel) }
                }
        }
        .interactiveDismissDisabled(viewModel.hasUnsavedChanges)
        .confirmationDialog("Close while saving?", isPresented: $confirmingCloseDuringSave, titleVisibility: .visible) {
            Button("Close Editor") {
                if viewModel.isSaving { dismiss() }
            }
            Button("Keep Waiting", role: .cancel) {}
        } message: {
            Text("\(RemoteNameDisplay.name(viewModel.title)) is still being saved, and closing the editor does not stop that. Files shows the result.")
        }
        .onChange(of: viewModel.isSaving) { _, isSaving in
            // The question is out of date now, and would hide the result.
            if !isSaving { confirmingCloseDuringSave = false }
        }
        .confirmationDialog("Discard your changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) {
                discardsChanges = true
                browser.discardDraft(of: viewModel)
                dismiss()
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Your edits to \(RemoteNameDisplay.name(viewModel.title)) have not been saved.")
        }
        .confirmationDialog("Reload and discard your edits?", isPresented: $confirmingReload, titleVisibility: .visible) {
            Button("Reload and Discard Edits", role: .destructive) {
                browser.discardDraft(of: viewModel)
                Task { await viewModel.load() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your edits will be replaced with the current remote file.")
        }
        .confirmationDialog("Overwrite the remote file?", isPresented: $confirmingOverwrite, titleVisibility: .visible) {
            Button("Overwrite Anyway", role: .destructive) {
                Task {
                    await browser.finishSave(in: viewModel) { await viewModel.overwriteAnyway() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Whatever is on the server now will be replaced with your text.")
        }
        .alert("Remote Editor", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(RemoteNameDisplay.message(viewModel.errorMessage ?? ""))
        }
        .alert("Copy Saved", isPresented: Binding(
            get: { viewModel.copyNotice != nil },
            set: { if !$0 { viewModel.dismissCopyNotice() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(RemoteNameDisplay.message(viewModel.copyNotice ?? ""))
        }
    }

    @ViewBuilder
    private func content(viewModel: RemoteFileEditorViewModel) -> some View {
        @Bindable var viewModel = viewModel
        switch viewModel.state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unsupported:
            ContentUnavailableView {
                Label("Cannot Edit This File", systemImage: "doc.badge.ellipsis")
            } description: {
                Text(RemoteFileEditorViewModel.EditorError.nonUTF8.localizedDescription)
            } actions: {
                downloadButton(viewModel: viewModel)
            }
        case .failed(let reason):
            ContentUnavailableView {
                Label("Could Not Open File", systemImage: "exclamationmark.triangle")
            } description: {
                Text(RemoteNameDisplay.message(reason))
            } actions: {
                Button("Retry") { Task { await viewModel.load() } }
                // A file that is too large to edit fails every time, but it can still be downloaded.
                downloadButton(viewModel: viewModel)
            }
        case .loaded, .saving, .conflict:
            VStack(spacing: 0) {
                if case .conflict(let reason) = viewModel.state {
                    conflictBanner(reason: reason, viewModel: viewModel)
                }
                CodeTextEditor(text: $viewModel.text)
                    .padding(.horizontal, 10)
                    .disabled(viewModel.isSaving)
            }
        }
    }

    private func downloadButton(viewModel: RemoteFileEditorViewModel) -> some View {
        Button("Download") { browser.downloadInsteadOfEditing(viewModel) }
            .accessibilityIdentifier("remoteFiles.editor.download")
    }

    private func conflictBanner(reason: RemoteFileEditorViewModel.ConflictReason, viewModel: RemoteFileEditorViewModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(reason.message)
                .font(.subheadline.weight(.semibold))
            Text("Nothing has been written. Your text is still here.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                Button("Reload") { confirmingReload = true }
                Button("Keep a Copy") {
                    Task {
                        await browser.finishSave(in: viewModel, closesEditor: false) {
                            await viewModel.keepACopy() != nil
                        }
                    }
                }
                Button("Overwrite Anyway", role: .destructive) { confirmingOverwrite = true }
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }
}

/// A plain text view for code. `TextEditor` has no way to turn off smart punctuation, which replaces typed quotes
/// and hyphens with characters that break scripts and configuration files.
private struct CodeTextEditor: UIViewRepresentable {
    @Binding var text: String
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.textColor = .label
        // The size of `TermexDesign.Typography.body`, scaled with Dynamic Type.
        view.font = UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .monospacedSystemFont(ofSize: 15, weight: .regular))
        view.adjustsFontForContentSizeCategory = true
        view.keyboardDismissMode = .interactive
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.text = $text
        // Setting the same text again would move the cursor and clear undo.
        if view.text != text { view.text = text }
        view.isEditable = isEnabled
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func textViewDidChange(_ textView: UITextView) {
            text.wrappedValue = textView.text
        }
    }
}
