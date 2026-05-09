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

@MainActor @Observable
final class RemoteFileBrowserViewModel {
    private let backend: any RemoteFileBrowserBackend
    private let transferEngine: TransferEngine?
    private let defaultLocalDir: URL
    private let serverID: UUID
    private let offlineCache: OfflineRemoteFileCache

    private(set) var currentPath: String
    private(set) var entries: [SFTPClient.DirectoryEntry] = []
    private(set) var isLoading = false
    var errorMessage: String?

    init(
        serverID: UUID,
        initialPath: String,
        backend: any RemoteFileBrowserBackend,
        transferEngine: TransferEngine? = nil,
        defaultLocalDir: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory,
        offlineCache: OfflineRemoteFileCache = .live
    ) {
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
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try await backend.createDirectory(path: join(currentPath, trimmed))
            await load()
        } catch {
            errorMessage = String(describing: error)
        }
    }

    func rename(_ entry: SFTPClient.DirectoryEntry, to name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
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

    func enqueueUpload(_ urls: [URL]) {
        transferEngine?.enqueueUpload(localFiles: urls, to: currentPath)
    }

    func enqueueDownload(_ entry: SFTPClient.DirectoryEntry) {
        let destination = defaultLocalDir.appendingPathComponent(entry.filename)
        transferEngine?.enqueueDownload(remotePath: entry.path, to: destination)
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
        entries = snapshot.entries.map { cached in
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

    private func join(_ directory: String, _ name: String) -> String {
        if directory == "/" {
            return "/\(name)"
        }
        if directory.hasSuffix("/") {
            return directory + name
        }
        return "\(directory)/\(name)"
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
    @State private var showingUploadImporter = false
    @State private var showingNewFolder = false
    @State private var newFolderName = ""
    @State private var renameTarget: SFTPClient.DirectoryEntry?
    @State private var renameName = ""
    @State private var chmodTarget: SFTPClient.DirectoryEntry?
    @State private var chmodMode = ""
    @State private var editorViewModel: RemoteFileEditorViewModel?

    init(viewModel: RemoteFileBrowserViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        Task { await viewModel.goUp() }
                    } label: {
                        Label("Parent Folder", systemImage: "arrow.up")
                    }
                    .disabled(viewModel.currentPath == "/")
                }

                Section(viewModel.currentPath) {
                    if viewModel.isLoading {
                        ProgressView()
                    } else if viewModel.entries.isEmpty {
                        Text("Folder is empty.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.entries) { entry in
                            Button {
                                if entry.isDirectory {
                                    Task { await viewModel.enter(entry) }
                                } else {
                                    editorViewModel = viewModel.editorViewModel(for: entry)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: icon(for: entry))
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.filename)
                                            .lineLimit(1)
                                        Text(detail(for: entry))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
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
                                    Task { await viewModel.delete(entry) }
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
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        Task { await viewModel.close() }
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        showingNewFolder = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    Button {
                        showingUploadImporter = true
                    } label: {
                        Image(systemName: "arrow.up.doc")
                    }
                    Button {
                        Task { await viewModel.load() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .task {
                await viewModel.load()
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
            .fileImporter(
                isPresented: $showingUploadImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                if case let .success(urls) = result {
                    viewModel.enqueueUpload(urls)
                }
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
}

private struct RemoteFileEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: RemoteFileEditorViewModel

    init(viewModel: RemoteFileEditorViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        @Bindable var viewModel = viewModel
        NavigationStack {
            Group {
                if viewModel.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TextEditor(text: $viewModel.text)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(.horizontal, 10)
                }
            }
            .navigationTitle(viewModel.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task {
                            await viewModel.save()
                            if viewModel.errorMessage == nil {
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
                    .disabled(viewModel.isLoading || viewModel.isSaving || !viewModel.hasUnsavedChanges)
                }
            }
            .task {
                await viewModel.load()
            }
            .alert("Remote Editor", isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
    }
}
