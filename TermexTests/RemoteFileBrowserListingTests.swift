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

    init(listings: [String: [SFTPClient.DirectoryEntry]], failing: Set<String> = []) {
        self.listings = listings
        self.failing = failing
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

    func listDirectory(_ path: String) async throws -> [SFTPClient.DirectoryEntry] {
        requested.insert(path)
        for w in requestWaiters.removeValue(forKey: path) ?? [] { w.resume() }
        if held.contains(path) {
            await withCheckedContinuation { waiters[path, default: []].append($0) }
        }
        if failing.contains(path), listings[path] == nil { throw Failure() }
        return listings[path] ?? []
    }

    func createDirectory(path: String) async throws { mutations.append("mkdir \(path)") }
    func rename(oldPath: String, newPath: String) async throws { mutations.append("mv \(oldPath) \(newPath)") }
    func removeFile(path: String) async throws { mutations.append("rm \(path)") }
    func removeDirectory(path: String) async throws { mutations.append("rmdir \(path)") }
    func chmod(path: String, permissions: UInt32) async throws { chmodCalls.append(path) }
    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile { .init(contents: Data(), hash: "") }
    func saveFile(path: String, contents: Data) async throws -> String { "" }
    func saveNewFile(path: String, contents: Data) async throws -> String { "" }
    func close() async {}
}
