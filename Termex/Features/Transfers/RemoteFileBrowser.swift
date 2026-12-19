import AgentKit
import Foundation
import Observation
import SSHCore
import SwiftUI
import UniformTypeIdentifiers

protocol RemoteFileBrowserBackend: RemoteFileEditorBackend, Sendable {
    func homeDirectory() async throws -> String
    func listDirectory(_ path: String) async throws -> [SFTPClient.DirectoryEntry]
    func createDirectory(path: String) async throws
    func rename(oldPath: String, newPath: String) async throws
    func removeFile(path: String) async throws
    func removeDirectory(path: String) async throws
    func chmod(path: String, permissions: UInt32) async throws
    func close() async
}

struct RemoteBrowserDownloadSelectionPlan: Equatable {
    var entries: [SFTPClient.DirectoryEntry]
    var skippedDirectoryCount: Int
    var selectedEntryCount: Int
    var skippedPaths: Set<String>

    var isEmpty: Bool {
        entries.isEmpty
    }

    var skippedDirectoriesMessage: String? {
        guard skippedDirectoryCount > 0 else { return nil }
        let noun = skippedDirectoryCount == 1 ? "folder" : "folders"
        return "Skipped \(skippedDirectoryCount) \(noun). Multi-select download currently transfers files only."
    }
}

struct RemoteBrowserDeleteResult: Equatable {
    var deletedPaths: Set<String>
    var failedPaths: Set<String>
    var deletedCount: Int
    var failedCount: Int
}

struct RemoteBrowserChmodResult: Equatable {
    var updatedPaths: Set<String>
    var failedPaths: Set<String>
    var updatedCount: Int
    var failedCount: Int
}

enum RemoteBrowserPendingDeletion {
    case single(SFTPClient.DirectoryEntry)
    case selection(Set<String>)

    var title: String {
        switch self {
        case .single(let entry): return "Delete \(entry.filename)?"
        case .selection(let paths): return "Delete \(paths.count) selected item(s)?"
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
    var errorMessage: String?
    var pendingDeletion: RemoteBrowserPendingDeletion?
    /// Confirms queued uploads and downloads; progress lives in Transfers.
    private(set) var transferNotice: String?
    /// Files in the demo sandbox are simulated; the browser says so.
    var isDemo: Bool { backend is DemoRemoteFileBrowserBackend }

    init(
        serverID: UUID,
        initialPath: String,
        backend: any RemoteFileBrowserBackend,
        transferEngine: TransferEngine? = nil,
        defaultLocalDir: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory,
        offlineCache: OfflineRemoteFileCache = .live,
        serverName: String? = nil,
        uploadCoordinator: UploadPickerCoordinator = UploadPickerCoordinator()
    ) {
        self.serverName = serverName
        self.uploadCoordinator = uploadCoordinator
        self.serverID = serverID
        self.currentPath = initialPath
        self.backend = backend
        self.transferEngine = transferEngine
        self.defaultLocalDir = defaultLocalDir
        self.offlineCache = offlineCache
    }

    func load() async {
        await load(path: currentPath)
    }

    func enter(_ entry: SFTPClient.DirectoryEntry) async {
        guard entry.isDirectory else { return }
        await load(path: entry.path)
    }

    func goUp() async {
        guard currentPath != "/" else { return }
        let parent = URL(fileURLWithPath: currentPath).deletingLastPathComponent().path
        await load(path: parent.isEmpty ? "/" : parent)
    }

    func createFolder(named name: String) async {
        guard let trimmed = validatedName(name) else { return }
        do {
            try await backend.createDirectory(path: join(currentPath, trimmed))
            await load()
        } catch {
            errorMessage = String(describing: error)
        }
    }

    func rename(_ entry: SFTPClient.DirectoryEntry, to name: String) async {
        guard let trimmed = validatedName(name) else { return }
        do {
            try await backend.rename(oldPath: entry.path, newPath: join(currentPath, trimmed))
            await load()
        } catch {
            errorMessage = String(describing: error)
        }
    }

    func delete(_ entry: SFTPClient.DirectoryEntry) async {
        do {
            if entry.isDirectory {
                try await backend.removeDirectory(path: entry.path)
            } else {
                try await backend.removeFile(path: entry.path)
            }
            await load()
        } catch {
            errorMessage = String(describing: error)
        }
    }

    func deleteEntries(matching paths: Set<String>) async -> RemoteBrowserDeleteResult {
        let selectedEntries = entries.filter { paths.contains($0.path) }
        guard !selectedEntries.isEmpty else {
            errorMessage = "Select one or more files or folders to delete."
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

        for entry in selectedEntries {
            do {
                if entry.isDirectory {
                    try await backend.removeDirectory(path: entry.path)
                } else {
                    try await backend.removeFile(path: entry.path)
                }
                deletedCount += 1
                deletedPaths.insert(entry.path)
            } catch {
                failureCount += 1
                failedPaths.insert(entry.path)
                if firstFailure == nil {
                    firstFailure = "\(entry.filename): \(String(describing: error))"
                }
            }
        }

        await load()

        guard failureCount > 0 else {
            return RemoteBrowserDeleteResult(
                deletedPaths: deletedPaths,
                failedPaths: failedPaths,
                deletedCount: deletedCount,
                failedCount: failureCount
            )
        }
        if deletedCount > 0 {
            errorMessage = "Deleted \(deletedCount) item(s). Failed to delete \(failureCount) item(s). First failure: \(firstFailure ?? "Unknown error.")"
        } else {
            errorMessage = "Failed to delete \(failureCount) item(s). First failure: \(firstFailure ?? "Unknown error.")"
        }
        return RemoteBrowserDeleteResult(
            deletedPaths: deletedPaths,
            failedPaths: failedPaths,
            deletedCount: deletedCount,
            failedCount: failureCount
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
            ? "Uploading \(plan.items[0].url.lastPathComponent). Track it in Transfers."
            : "Uploading \(plan.count) files. Track them in Transfers."
    }

    func enqueueDownload(_ entry: SFTPClient.DirectoryEntry) {
        guard let transferEngine = requireTransferEngine(action: "Download") else { return }
        let destination = defaultLocalDir.appendingPathComponent(entry.filename)
        transferEngine.enqueueDownload(remotePath: entry.path, to: destination)
        transferNotice = "Downloading \(entry.filename). Track it in Transfers."
    }

    func enqueueDownloads(_ entries: [SFTPClient.DirectoryEntry]) {
        guard let transferEngine = requireTransferEngine(action: "Download") else { return }
        let downloads = entries.map { entry in
            (
                remotePath: entry.path,
                localFinal: defaultLocalDir.appendingPathComponent(entry.filename)
            )
        }
        transferEngine.enqueueDownloads(downloads)
        transferNotice = "Downloading \(downloads.count) files. Track them in Transfers."
    }

    func downloadableEntries(matching paths: Set<String>) -> [SFTPClient.DirectoryEntry] {
        entries.filter { paths.contains($0.path) && !$0.isDirectory }
    }

    func downloadSelectionPlan(matching paths: Set<String>) -> RemoteBrowserDownloadSelectionPlan {
        let selectedEntries = entries.filter { paths.contains($0.path) }
        let files = selectedEntries.filter { !$0.isDirectory }
        let skippedPaths = Set(selectedEntries.filter(\.isDirectory).map(\.path))
        let skippedDirectoryCount = selectedEntries.count - files.count
        return RemoteBrowserDownloadSelectionPlan(
            entries: files,
            skippedDirectoryCount: skippedDirectoryCount,
            selectedEntryCount: selectedEntries.count,
            skippedPaths: skippedPaths
        )
    }

    func handleUploadImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            enqueueUpload(urls)
        case .failure(let error):
            errorMessage = "Upload selection failed: \(error.localizedDescription)"
        }
    }

    func chmod(_ entry: SFTPClient.DirectoryEntry, permissionsText: String) async {
        let cleaned = permissionsText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let permissions = UInt32(cleaned, radix: 8) else {
            errorMessage = "Enter an octal mode like 644 or 755."
            return
        }
        do {
            try await backend.chmod(path: entry.path, permissions: permissions)
            await load()
        } catch {
            errorMessage = String(describing: error)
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

        for entry in selectedEntries {
            do {
                try await backend.chmod(path: entry.path, permissions: permissions)
                updatedCount += 1
                updatedPaths.insert(entry.path)
            } catch {
                failureCount += 1
                failedPaths.insert(entry.path)
                if firstFailure == nil {
                    firstFailure = "\(entry.filename): \(String(describing: error))"
                }
            }
        }

        await load()

        guard failureCount > 0 else {
            return RemoteBrowserChmodResult(
                updatedPaths: updatedPaths,
                failedPaths: failedPaths,
                updatedCount: updatedCount,
                failedCount: failureCount
            )
        }
        if updatedCount > 0 {
            errorMessage = "Updated mode for \(updatedCount) item(s). Failed for \(failureCount) item(s). First failure: \(firstFailure ?? "Unknown error.")"
        } else {
            errorMessage = "Failed to update mode for \(failureCount) item(s). First failure: \(firstFailure ?? "Unknown error.")"
        }
        return RemoteBrowserChmodResult(
            updatedPaths: updatedPaths,
            failedPaths: failedPaths,
            updatedCount: updatedCount,
            failedCount: failureCount
        )
    }

    func editorViewModel(for entry: SFTPClient.DirectoryEntry) -> RemoteFileEditorViewModel? {
        guard !entry.isDirectory else { return nil }
        return RemoteFileEditorViewModel(
            draft: RemoteEditDraft(
                serverID: serverID,
                remotePath: entry.path,
                originalHash: nil,
                contents: Data()
            ),
            backend: backend
        )
    }

    func close() async {
        await backend.close()
    }

    private func load(path: String) async {
        isLoading = true
        errorMessage = nil
        do {
            let resolvedPath = path == "~" ? try await backend.homeDirectory() : path
            entries = try await backend.listDirectory(resolvedPath)
            currentPath = resolvedPath
            saveOfflineSnapshot(path: resolvedPath, entries: entries)
        } catch {
            if loadOfflineSnapshot(path: path) {
                errorMessage = "Showing cached folder. \(String(describing: error))"
            } else {
                errorMessage = String(describing: error)
            }
        }
        isLoading = false
    }

    private func saveOfflineSnapshot(path: String, entries: [SFTPClient.DirectoryEntry]) {
        let snapshot = OfflineRemoteDirectorySnapshot(
            serverID: serverID,
            remotePath: path,
            capturedAt: Date(),
            entries: entries.map { entry in
                OfflineRemoteDirectoryEntry(
                    filename: entry.filename,
                    path: entry.path,
                    kindRaw: kindRawValue(for: entry.kind),
                    size: entry.attrs.size
                )
            }
        )
        try? offlineCache.save(snapshot)
    }

    private func loadOfflineSnapshot(path: String) -> Bool {
        guard let snapshot = try? offlineCache.loadDirectory(serverID: serverID, remotePath: path) else {
            return false
        }
        currentPath = snapshot.remotePath
        // Snapshots saved before names were validated may hold unsafe entries.
        entries = snapshot.entries.filter { SFTPClient.isSafeEntryName($0.filename) }.map { cached in
            SFTPClient.DirectoryEntry(
                filename: cached.filename,
                path: cached.path,
                longname: cached.filename,
                attrs: SFTPFileAttributes(
                    size: cached.size,
                    permissions: cached.kindRaw == "directory" ? 0o040755 : 0o100644
                ),
                kind: directoryEntryKind(rawValue: cached.kindRaw)
            )
        }
        return true
    }

    private func kindRawValue(for kind: SFTPClient.DirectoryEntry.Kind) -> String {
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
    // A3b: previously `private var session: SFTPSession?` lazy-init'd in
    // `sftpSession()` without synchronization — concurrent SwiftUI surfaces
    // (Files browser tabs, drag-drop) racing on the same SSHClient could
    // both observe nil, both open SFTP, leak one of the sessions. Same
    // hazard as A3a in TransferEngine; same fix via `SFTPSessionGate`.
    private let sessionGate = SFTPSessionGate()

    init(context: TransferConnectionContext, client: SSHClient = .shared) {
        self.context = context
        self.client = client
    }

    func homeDirectory() async throws -> String {
        try await sftp().realpath(".")
    }

    func listDirectory(_ path: String) async throws -> [SFTPClient.DirectoryEntry] {
        try await sftp().listDirectory(path)
    }

    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile {
        let file = try await sftp().readFile(path: path)
        return RemoteEditDraft.LoadedFile(contents: file.contents, hash: file.hash)
    }

    func saveFile(path: String, contents: Data) async throws -> String {
        try await sftp().writeFile(path: path, contents: contents)
    }

    func saveNewFile(path: String, contents: Data) async throws -> String {
        do {
            return try await sftp().writeFile(path: path, contents: contents, replacing: false)
        } catch is SFTPTargetExistsError {
            throw RemoteFileAlreadyExistsError(path: path)
        }
    }

    func createDirectory(path: String) async throws {
        try await sftp().createDirectory(path: path)
    }

    func rename(oldPath: String, newPath: String) async throws {
        try await sftp().rename(oldPath: oldPath, newPath: newPath)
    }

    func removeFile(path: String) async throws {
        try await sftp().removeFile(path: path)
    }

    func removeDirectory(path: String) async throws {
        try await sftp().removeDirectory(path: path)
    }

    func chmod(path: String, permissions: UInt32) async throws {
        try await sftp().chmod(path: path, permissions: permissions)
    }

    func close() async {
        await sessionGate.close()
    }

    private func sftp() async throws -> SFTPClient {
        SFTPClient(session: try await sftpSession())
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
    @Environment(\.editMode) private var editMode
    @State private var showingUploadImporter = false
    @State private var showingNewFolder = false
    @State private var newFolderName = ""
    @State private var renameTarget: SFTPClient.DirectoryEntry?
    @State private var renameName = ""
    @State private var chmodTarget: SFTPClient.DirectoryEntry?
    @State private var chmodMode = ""
    @State private var showingBatchChmod = false
    @State private var batchChmodMode = ""
    @State private var editorViewModel: RemoteFileEditorViewModel?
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
                        Label(notice, systemImage: "arrow.up.arrow.down.circle")
                            .font(TermexDesign.Typography.helper)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("remoteFiles.transferNotice")
                    }
                }

                Section(viewModel.currentPath) {
                    if viewModel.isLoading {
                        ProgressView()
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
                                if !entry.isDirectory {
                                    Button {
                                        editorViewModel = viewModel.editorViewModel(for: entry)
                                    } label: {
                                        Label("Edit", systemImage: "square.and.pencil")
                                    }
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
                            }
                        }
                    }
                }
            }
            .navigationTitle("Files")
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
                        Task { await viewModel.close() }
                        dismiss()
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    if isEditing {
                        Button {
                            let plan = viewModel.downloadSelectionPlan(matching: selectedEntryPaths)
                            if plan.isEmpty {
                                viewModel.errorMessage = plan.selectedEntryCount > 0
                                    ? "Select one or more files to download. Multi-select download currently skips folders."
                                    : "Select one or more files to download."
                                return
                            }
                            viewModel.enqueueDownloads(plan.entries)
                            if let message = plan.skippedDirectoriesMessage {
                                viewModel.errorMessage = message
                            }
                            selectedEntryPaths = plan.skippedPaths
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
                        .disabled(selectedEntryPaths.isEmpty)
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
                        .disabled(selectedEntryPaths.isEmpty)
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
            .task {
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
                Text(viewModel.errorMessage ?? "")
            }
            .alert("New Folder", isPresented: $showingNewFolder) {
                TextField("Name", text: $newFolderName)
                Button("Create") {
                    let name = newFolderName
                    newFolderName = ""
                    Task { await viewModel.createFolder(named: name) }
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
            }
            .alert("Batch Mode", isPresented: $showingBatchChmod) {
                TextField("644", text: $batchChmodMode)
                    .keyboardType(.numberPad)
                Button("Apply") {
                    let selectedPaths = selectedEntryPaths
                    let mode = batchChmodMode
                    Task {
                        let result = await viewModel.chmodEntries(matching: selectedPaths, permissionsText: mode)
                        selectedEntryPaths = result.failedPaths
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Apply one octal mode to all selected files or folders.")
            }
            .fileImporter(
                isPresented: $showingUploadImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                viewModel.handleUploadImportResult(result)
            }
            .sheet(item: $editorViewModel) { viewModel in
                RemoteFileEditorSheet(viewModel: viewModel)
            }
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
                open(entry)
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
                Text(entry.filename)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(detail(for: entry))
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func open(_ entry: SFTPClient.DirectoryEntry) {
        if entry.isDirectory {
            Task { await viewModel.enter(entry) }
        } else {
            editorViewModel = viewModel.editorViewModel(for: entry)
        }
    }

    private func detail(for entry: SFTPClient.DirectoryEntry) -> String {
        if entry.isDirectory {
            return "Folder"
        }
        guard let size = entry.attrs.size else {
            return "File"
        }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    private func defaultMode(for entry: SFTPClient.DirectoryEntry) -> String {
        let permissions = entry.attrs.permissions ?? (entry.isDirectory ? 0o755 : 0o644)
        return String(permissions & 0o777, radix: 8)
    }

    private func defaultBatchMode(for paths: Set<String>) -> String {
        guard let first = viewModel.entries.first(where: { paths.contains($0.path) }) else {
            return "644"
        }
        return defaultMode(for: first)
    }

    private var isEditing: Bool {
        editMode?.wrappedValue.isEditing == true
    }
}

private struct RemoteFileEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: RemoteFileEditorViewModel
    @State private var confirmingDiscard = false
    @State private var confirmingReload = false
    @State private var confirmingOverwrite = false

    init(viewModel: RemoteFileEditorViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        @Bindable var viewModel = viewModel
        NavigationStack {
            content(viewModel: viewModel)
                .navigationTitle(viewModel.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") {
                            if viewModel.hasUnsavedChanges {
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
                                    if await viewModel.save() {
                                        dismiss()
                                    }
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
                    await viewModel.load()
                }
                .onDisappear {
                    viewModel.invalidate()
                }
        }
        .interactiveDismissDisabled(viewModel.hasUnsavedChanges)
        .confirmationDialog("Discard your changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Your edits to \(viewModel.title) have not been saved.")
        }
        .confirmationDialog("Reload and discard your edits?", isPresented: $confirmingReload, titleVisibility: .visible) {
            Button("Reload and Discard Edits", role: .destructive) {
                Task { await viewModel.load() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your edits will be replaced with the current remote file.")
        }
        .confirmationDialog("Overwrite the remote file?", isPresented: $confirmingOverwrite, titleVisibility: .visible) {
            Button("Overwrite Anyway", role: .destructive) {
                Task {
                    if await viewModel.overwriteAnyway() {
                        dismiss()
                    }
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
            Text(viewModel.errorMessage ?? "")
        }
        .alert("Copy Saved", isPresented: Binding(
            get: { viewModel.copyNotice != nil },
            set: { if !$0 { viewModel.dismissCopyNotice() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.copyNotice ?? "")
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
                Button("Retry") { Task { await viewModel.load() } }
            }
        case .failed(let reason):
            ContentUnavailableView {
                Label("Could Not Open File", systemImage: "exclamationmark.triangle")
            } description: {
                Text(reason)
            } actions: {
                Button("Retry") { Task { await viewModel.load() } }
            }
        case .loaded, .saving, .conflict:
            VStack(spacing: 0) {
                if case .conflict(let reason) = viewModel.state {
                    conflictBanner(reason: reason, viewModel: viewModel)
                }
                TextEditor(text: $viewModel.text)
                    .font(TermexDesign.Typography.body.monospaced())
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 10)
                    .disabled(viewModel.isSaving)
            }
        }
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
                Button("Keep a Copy") { Task { await viewModel.keepACopy() } }
                Button("Overwrite Anyway", role: .destructive) { confirmingOverwrite = true }
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }
}
