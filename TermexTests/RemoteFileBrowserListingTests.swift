import XCTest
import Foundation
import SSHCore
import SwiftData
@testable import Termex

@MainActor
final class RemoteFileBrowserListingTests: XCTestCase {
    private let serverID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!

    private func entry(_ name: String, in dir: String, kind: SFTPClient.DirectoryEntry.Kind = .file) -> SFTPClient.DirectoryEntry {
        .init(filename: name, path: "\(dir)/\(name)", longname: name, attrs: .init(size: 1, permissions: 0o100600), kind: kind)
    }

    private func tempCache() -> (OfflineRemoteFileCache, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TermexListing-\(UUID().uuidString)", isDirectory: true)
        return (OfflineRemoteFileCache(rootURL: root), root)
    }

    func testRapidNavigationEndsAtLastRequestedFolder() async throws {
        let (cache, root) = tempCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = GatedListingBackend(listings: [
            "/a": [entry("a.txt", in: "/a")],
            "/b": [entry("b.txt", in: "/b")],
        ])
        let model = RemoteFileBrowserViewModel(serverID: serverID, initialPath: "/", backend: backend, offlineCache: cache)

        await backend.hold("/a")
        let first = Task { await model.load(path: "/a") }
        await backend.waitUntilRequested("/a")
        await model.load(path: "/b")
        XCTAssertEqual(model.currentPath, "/b")
        await backend.release("/a")
        await first.value

        XCTAssertEqual(model.currentPath, "/b")
        XCTAssertEqual(model.entries.map(\.filename), ["b.txt"])
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.listingState, .live)
    }

    func testStaleFailureDoesNotReplaceNewerListing() async throws {
        let (cache, root) = tempCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = GatedListingBackend(listings: ["/b": [entry("b.txt", in: "/b")]], failing: ["/a"])
        let model = RemoteFileBrowserViewModel(serverID: serverID, initialPath: "/", backend: backend, offlineCache: cache)

        await backend.hold("/a")
        let first = Task { await model.load(path: "/a") }
        await backend.waitUntilRequested("/a")
        await model.load(path: "/b")
        await backend.release("/a")
        await first.value

        XCTAssertEqual(model.listingState, .live)
        XCTAssertEqual(model.currentPath, "/b")
    }

    func testUnavailableFolderIsDistinctAndKeepsPreviousListing() async throws {
        let (cache, root) = tempCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = GatedListingBackend(listings: ["/a": [entry("a.txt", in: "/a")]], failing: ["/bad"])
        let model = RemoteFileBrowserViewModel(serverID: serverID, initialPath: "/a", backend: backend, offlineCache: cache)
        await model.load()
        await model.load(path: "/bad")

        guard case .unavailable(let path, _) = model.listingState else {
            return XCTFail("Expected unavailable, got \(model.listingState)")
        }
        XCTAssertEqual(path, "/bad")
        XCTAssertEqual(model.currentPath, "/a")
        XCTAssertEqual(model.requestedPath, "/bad")
        XCTAssertEqual(model.entries.map(\.filename), ["a.txt"])
        XCTAssertFalse(model.isLoading)
    }

    func testChmodOnCachedListingRefreshesFirstAndRefusesWhenOffline() async throws {
        let (cache, root) = tempCache()
        defer { try? FileManager.default.removeItem(at: root) }
        try cache.save(OfflineRemoteDirectorySnapshot(
            serverID: serverID, remotePath: "/srv", capturedAt: Date(timeIntervalSince1970: 5),
            entries: [OfflineRemoteDirectoryEntry(filename: "f", path: "/srv/f", kindRaw: "file", size: 3)]
        ))
        let backend = GatedListingBackend(listings: [:], failing: ["/srv"])
        let model = RemoteFileBrowserViewModel(serverID: serverID, initialPath: "/srv", backend: backend, offlineCache: cache)
        await model.load()
        XCTAssertFalse(model.hasConfirmedMetadata)

        await model.chmod(model.entries[0], permissionsText: "600")
        var calls = await backend.chmodCalls
        XCTAssertEqual(calls, [])
        XCTAssertNotNil(model.errorMessage)

        let batch = await model.chmodEntries(matching: ["/srv/f"], permissionsText: "600")
        XCTAssertEqual(batch.failedPaths, ["/srv/f"])
        calls = await backend.chmodCalls
        XCTAssertEqual(calls, [])

        // Server back: the refresh supplies real metadata, then the operation proceeds.
        await backend.setListing("/srv", [entry("f", in: "/srv")])
        await model.chmod(model.entries[0], permissionsText: "600")
        calls = await backend.chmodCalls
        XCTAssertEqual(calls, ["/srv/f"])
        XCTAssertTrue(model.hasConfirmedMetadata)
    }

    private func makeEngine() throws -> (TransferEngine, ModelContainer) {
        let container = try ModelContainer(
            for: TransferRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let engine = TransferEngine(
            serverID: "browser-download-test",
            host: SSHHost(hostname: "example.invalid", username: "tester"),
            auth: .none,
            modelContext: container.mainContext,
            backendFactory: { _ in DemoTransferBackend() },
            livenessGuard: LivenessGuard(),
            autoStart: false
        )
        return (engine, container)
    }

    func testSingleAndBatchDownloadQueueFoldersAndFiles() async throws {
        let (cache, root) = tempCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = entry("d", in: "/srv", kind: .directory)
        let file = entry("f", in: "/srv")
        let link = entry("l", in: "/srv", kind: .symlink)
        let odd = entry("o", in: "/srv", kind: .unknown)
        let backend = GatedListingBackend(listings: ["/srv": [folder, file, link, odd]])
        let (engine, container) = try makeEngine()
        defer { engine.testTearDown(); _ = container }
        let model = RemoteFileBrowserViewModel(
            serverID: serverID, initialPath: "/srv", backend: backend,
            transferEngine: engine, defaultLocalDir: root, offlineCache: cache
        )
        await model.load()

        XCTAssertTrue(RemoteBrowserDownloadEligibility(folder).isEligible)
        XCTAssertTrue(RemoteBrowserDownloadEligibility(file).isEligible)
        XCTAssertNotNil(RemoteBrowserDownloadEligibility(link).reason)
        XCTAssertNotNil(RemoteBrowserDownloadEligibility(odd).reason)

        // Single path.
        XCTAssertTrue(model.enqueueDownload(folder))
        XCTAssertFalse(model.enqueueDownload(link))
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(engine.active.map(\.remotePath), ["/srv/d"])

        // Batch path agrees: folder and file queued, link and unknown refused with reasons.
        let result = model.downloadSelection(matching: ["/srv/d", "/srv/f", "/srv/l", "/srv/o"])
        XCTAssertEqual(result.queuedPaths, ["/srv/d", "/srv/f"])
        XCTAssertEqual(result.failedPaths, ["/srv/l", "/srv/o"])
        XCTAssertNotNil(result.failureReasons["/srv/l"])
        XCTAssertEqual(Set(engine.active.map(\.remotePath)), ["/srv/d", "/srv/f"])
    }

    func testRenameDeleteAndCreateFolderOnCachedListingRefreshOrRefuse() async throws {
        let (cache, root) = tempCache()
        defer { try? FileManager.default.removeItem(at: root) }
        try cache.save(OfflineRemoteDirectorySnapshot(
            serverID: serverID, remotePath: "/srv", capturedAt: Date(timeIntervalSince1970: 5),
            entries: [OfflineRemoteDirectoryEntry(filename: "f", path: "/srv/f", kindRaw: "file", size: 3)]
        ))
        let backend = GatedListingBackend(listings: [:], failing: ["/srv"])
        let model = RemoteFileBrowserViewModel(serverID: serverID, initialPath: "/srv", backend: backend, offlineCache: cache)
        await model.load()
        let cached = model.entries[0]

        // Offline: each refuses with a reason and nothing reaches the server.
        for action in 0..<3 {
            model.errorMessage = nil
            switch action {
            case 0: await model.rename(cached, to: "g")
            case 1: await model.delete(cached)
            default: await model.createFolder(named: "new")
            }
            XCTAssertNotNil(model.errorMessage, "action \(action) should explain the refusal")
        }
        var calls = await backend.mutations
        XCTAssertEqual(calls, [])

        // Back online: the refresh happens first, then the operations run.
        await backend.setListing("/srv", [entry("f", in: "/srv", kind: .directory)])
        await model.delete(cached)
        await model.rename(model.entries[0], to: "g")
        await model.createFolder(named: "new")
        calls = await backend.mutations
        // The refreshed kind (folder) decides the delete, not the cached one (file).
        XCTAssertEqual(calls, ["rmdir /srv/f", "mv /srv/f /srv/g", "mkdir /srv/new"])
    }

    func testBatchDeleteOnCachedListingRefreshesFirstAndSparesWhatChanged() async throws {
        let (cache, root) = tempCache()
        defer { try? FileManager.default.removeItem(at: root) }
        try cache.save(OfflineRemoteDirectorySnapshot(
            serverID: serverID, remotePath: "/srv", capturedAt: Date(timeIntervalSince1970: 5),
            entries: [
                OfflineRemoteDirectoryEntry(filename: "same", path: "/srv/same", kindRaw: "file", size: 3),
                OfflineRemoteDirectoryEntry(filename: "changed", path: "/srv/changed", kindRaw: "directory", size: nil),
                OfflineRemoteDirectoryEntry(filename: "gone", path: "/srv/gone", kindRaw: "file", size: 3),
            ]
        ))
        let backend = GatedListingBackend(listings: [:], failing: ["/srv"])
        let model = RemoteFileBrowserViewModel(serverID: serverID, initialPath: "/srv", backend: backend, offlineCache: cache)
        await model.load()
        let selection: Set<String> = ["/srv/same", "/srv/changed", "/srv/gone"]

        let offline = await model.deleteEntries(matching: selection)
        XCTAssertEqual(offline.failedPaths, selection)
        XCTAssertNotNil(model.errorMessage)
        var calls = await backend.mutations
        XCTAssertEqual(calls, [])

        // Server back: a folder has become a file that the user never saw.
        await backend.setListing("/srv", [entry("same", in: "/srv"), entry("changed", in: "/srv")])
        let online = await model.deleteEntries(matching: selection)
        XCTAssertEqual(online.deletedPaths, ["/srv/same"])
        XCTAssertEqual(online.failedPaths, ["/srv/changed"])
        XCTAssertTrue(try XCTUnwrap(model.errorMessage).contains("no longer in this folder"))
        calls = await backend.mutations
        XCTAssertEqual(calls, ["rm /srv/same"])
    }

    func testLinkOpensTheFolderOrTheFileItLeadsTo() async throws {
        let (cache, root) = tempCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = GatedListingBackend(
            listings: [
                "/srv": [
                    entry("current", in: "/srv", kind: .symlink),
                    entry("notes", in: "/srv", kind: .symlink),
                    entry("broken", in: "/srv", kind: .symlink),
                ],
                "/srv/current": [entry("a.txt", in: "/srv/current")],
            ],
            linkTargets: ["/srv/current": true, "/srv/notes": false]
        )
        let model = RemoteFileBrowserViewModel(serverID: serverID, initialPath: "/srv", backend: backend, offlineCache: cache)
        await model.load()
        let links = model.entries

        await model.open(links[1])
        XCTAssertEqual(model.editor?.draft.remotePath, "/srv/notes")
        model.editor = nil

        // A link that can't be looked up is explained, not opened as a file.
        await model.open(links[2])
        XCTAssertNil(model.editor)
        XCTAssertNotNil(model.errorMessage)

        await model.open(links[0])
        XCTAssertNil(model.editor)
        XCTAssertEqual(model.currentPath, "/srv/current")
        XCTAssertEqual(model.entries.map(\.filename), ["a.txt"])
    }

    func testSaveThatEndsAfterItsEditorWasClosedIsReported() async throws {
        let (cache, root) = tempCache()
        defer { try? FileManager.default.removeItem(at: root) }
        for fails in [false, true] {
            let backend = GatedListingBackend(listings: ["/srv": [entry("f", in: "/srv")]], savesFail: fails)
            let model = RemoteFileBrowserViewModel(serverID: serverID, initialPath: "/srv", backend: backend, offlineCache: cache)
            await model.load()
            await model.open(model.entries[0])
            let editor = try XCTUnwrap(model.editor)
            await editor.load()
            editor.text = "edited"

            await backend.hold("save /srv/f")
            let save = Task { await model.finishSave(in: editor) { await editor.save() } }
            await backend.waitUntilRequested("save /srv/f")
            model.editor = nil
            await model.close()
            let closes = await backend.closeCount
            XCTAssertEqual(closes, 0, "The running save still needs the session")
            await backend.release("save /srv/f")
            await save.value

            if fails {
                XCTAssertTrue(model.editor === editor)
                XCTAssertEqual(editor.text, "edited")
                XCTAssertNotNil(editor.errorMessage)
                XCTAssertNil(model.transferNotice)
            } else {
                XCTAssertNil(model.editor)
                XCTAssertEqual(model.transferNotice, "Saved f.")
            }
        }
    }
}

private actor GatedListingBackend: RemoteFileBrowserBackend {
    private struct Failure: Error {}
    private var listings: [String: [SFTPClient.DirectoryEntry]]
    private let failing: Set<String>
    private var held: Set<String> = []
    private var requested: Set<String> = []
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var requestWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private(set) var chmodCalls: [String] = []
    private(set) var mutations: [String] = []
    private(set) var closeCount = 0
    /// Whether each link leads to a folder; a link that is missing here is broken.
    private let linkTargets: [String: Bool]
    private let savesFail: Bool

    init(
        listings: [String: [SFTPClient.DirectoryEntry]],
        failing: Set<String> = [],
        linkTargets: [String: Bool] = [:],
        savesFail: Bool = false
    ) {
        self.listings = listings
        self.failing = failing
        self.linkTargets = linkTargets
        self.savesFail = savesFail
    }

    func hold(_ path: String) { held.insert(path) }
    func setListing(_ path: String, _ entries: [SFTPClient.DirectoryEntry]) { listings[path] = entries; }

    func release(_ path: String) {
        held.remove(path)
        for w in waiters.removeValue(forKey: path) ?? [] { w.resume() }
    }

    func waitUntilRequested(_ path: String) async {
        if requested.contains(path) { return }
        await withCheckedContinuation { requestWaiters[path, default: []].append($0) }
    }

    func homeDirectory() async throws -> String { "/" }

    private func pauseIfHeld(_ path: String) async {
        requested.insert(path)
        for w in requestWaiters.removeValue(forKey: path) ?? [] { w.resume() }
        if held.contains(path) {
            await withCheckedContinuation { waiters[path, default: []].append($0) }
        }
    }

    func remoteIsDirectory(_ path: String) async throws -> Bool {
        guard let isDirectory = linkTargets[path] else { throw Failure() }
        return isDirectory
    }

    func listDirectory(_ path: String) async throws -> [SFTPClient.DirectoryEntry] {
        await pauseIfHeld(path)
        if failing.contains(path), listings[path] == nil { throw Failure() }
        return listings[path] ?? []
    }

    func createDirectory(path: String) async throws { mutations.append("mkdir \(path)") }
    func rename(oldPath: String, newPath: String) async throws { mutations.append("mv \(oldPath) \(newPath)") }
    func removeFile(path: String) async throws { mutations.append("rm \(path)") }
    func removeDirectory(path: String) async throws { mutations.append("rmdir \(path)") }
    func chmod(path: String, permissions: UInt32) async throws { chmodCalls.append(path) }
    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile { .init(contents: Data("text".utf8), hash: "v1") }
    func saveFile(path: String, contents: Data) async throws -> String {
        await pauseIfHeld("save \(path)")
        if savesFail { throw Failure() }
        return "v2"
    }
    func saveNewFile(path: String, contents: Data) async throws -> String { "" }
    func close() async { closeCount += 1 }
}
