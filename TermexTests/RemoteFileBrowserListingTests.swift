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
            let model = RemoteFileBrowserViewModel(
                serverID: serverID, initialPath: "/srv", backend: backend, offlineCache: cache,
                draftStore: RemoteEditorDraftStore(rootURL: root.appendingPathComponent("drafts"))
            )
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

    func testHomeFolderIsShownFromTheCacheWhenTheServerCannotNameIt() async throws {
        let (cache, root) = tempCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let online = GatedListingBackend(
            listings: ["/home/demo": [entry("a.txt", in: "/home/demo")]], home: "/home/demo"
        )
        await RemoteFileBrowserViewModel(serverID: serverID, initialPath: "~", backend: online, offlineCache: cache).load()

        let offline = GatedListingBackend(listings: [:], home: nil)
        let model = RemoteFileBrowserViewModel(serverID: serverID, initialPath: "~", backend: offline, offlineCache: cache)
        await model.load()

        XCTAssertEqual(model.entries.map(\.filename), ["a.txt"])
        // The real folder, so that Parent Folder leads somewhere.
        XCTAssertEqual(model.currentPath, "/home/demo")
        guard case .cached = model.listingState else {
            return XCTFail("Expected a cached listing, got \(model.listingState)")
        }
    }

    func testDraftSurvivesTheAppAndStillMeetsTheConflictCheck() async throws {
        let (cache, root) = tempCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RemoteEditorDraftStore(rootURL: root.appendingPathComponent("drafts"))
        let backend = GatedListingBackend(listings: ["/srv": [entry("f", in: "/srv")]])
        func makeModel() -> RemoteFileBrowserViewModel {
            RemoteFileBrowserViewModel(
                serverID: serverID, initialPath: "/srv", backend: backend, offlineCache: cache, draftStore: drafts
            )
        }

        let first = makeModel()
        await first.load()
        await first.open(first.entries[0])
        let edited = try XCTUnwrap(first.editor)
        await edited.load()
        first.keepDrafts()
        XCTAssertNil(drafts.load(serverID: serverID, remotePath: "/srv/f"), "Nothing was typed yet")
        edited.text = "typed"
        first.keepDrafts()

        // The app was ended, and someone else changed the file meanwhile.
        await backend.setFileHash("other")
        let second = makeModel()
        await second.load()
        await second.open(second.entries[0])
        XCTAssertNil(second.editor)
        await second.restore(try XCTUnwrap(second.draftOffer))
        let restored = try XCTUnwrap(second.editor)
        XCTAssertEqual(restored.text, "typed")
        XCTAssertTrue(restored.canSave)

        await second.finishSave(in: restored) { await restored.save() }
        XCTAssertEqual(restored.state, .conflict(.changedRemotely))
        XCTAssertNotNil(drafts.load(serverID: serverID, remotePath: "/srv/f"))

        await second.finishSave(in: restored) { await restored.overwriteAnyway() }
        XCTAssertNil(second.editor)
        XCTAssertNil(drafts.load(serverID: serverID, remotePath: "/srv/f"), "A saved draft must not stay on the device")
    }

    func testDiscardedAndExpiredDraftsAreRemoved() async throws {
        let (cache, root) = tempCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RemoteEditorDraftStore(rootURL: root.appendingPathComponent("drafts"))
        let backend = GatedListingBackend(listings: ["/srv": [entry("f", in: "/srv")]])
        let model = RemoteFileBrowserViewModel(
            serverID: serverID, initialPath: "/srv", backend: backend, offlineCache: cache, draftStore: drafts
        )
        await model.load()
        await model.open(model.entries[0])
        let editor = try XCTUnwrap(model.editor)
        await editor.load()
        editor.text = "typed"

        model.keepDrafts()
        XCTAssertNotNil(drafts.load(serverID: serverID, remotePath: "/srv/f"))
        XCTAssertEqual(try drafts.rootURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        model.discardDraft(of: editor)
        XCTAssertNil(drafts.load(serverID: serverID, remotePath: "/srv/f"))

        model.keepDrafts()
        drafts.removeExpired()
        XCTAssertNotNil(drafts.load(serverID: serverID, remotePath: "/srv/f"))
        drafts.removeExpired(now: Date().addingTimeInterval(RemoteEditorDraftStore.maximumAge + 60))
        XCTAssertNil(drafts.load(serverID: serverID, remotePath: "/srv/f"))

        model.keepDrafts()
        drafts.removeAll(serverID: serverID)
        XCTAssertNil(drafts.load(serverID: serverID, remotePath: "/srv/f"))
    }

    private struct TwoWindows {
        let root: URL
        let backend: GatedListingBackend
        let drafts: RemoteEditorDraftStore
        let older: RemoteFileBrowserViewModel
        let newer: RemoteFileBrowserViewModel
        let olderEditor: RemoteFileEditorViewModel
        let newerEditor: RemoteFileEditorViewModel
    }

    private func makeWindow(_ backend: GatedListingBackend, _ drafts: RemoteEditorDraftStore) async -> RemoteFileBrowserViewModel {
        let model = RemoteFileBrowserViewModel(
            serverID: serverID, initialPath: "/srv", backend: backend,
            offlineCache: OfflineRemoteFileCache(rootURL: drafts.rootURL.deletingLastPathComponent().appendingPathComponent("cache")),
            draftStore: drafts
        )
        await model.load()
        return model
    }

    /// Two windows with the same file open and different unsaved text. Nothing is stored yet.
    private func makeTwoWindows() async throws -> TwoWindows {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TermexDrafts-\(UUID().uuidString)", isDirectory: true)
        let drafts = RemoteEditorDraftStore(rootURL: root.appendingPathComponent("drafts"))
        let backend = GatedListingBackend(listings: ["/srv": [entry("f", in: "/srv")]])
        let older = await makeWindow(backend, drafts)
        let newer = await makeWindow(backend, drafts)
        await older.open(older.entries[0])
        await newer.open(newer.entries[0])
        let olderEditor = try XCTUnwrap(older.editor)
        let newerEditor = try XCTUnwrap(newer.editor)
        await olderEditor.load()
        await newerEditor.load()
        olderEditor.text = "older text"
        olderEditor.textEditedAt = Date(timeIntervalSinceNow: -20)
        newerEditor.text = "newer text"
        newerEditor.textEditedAt = Date(timeIntervalSinceNow: -10)
        return TwoWindows(
            root: root, backend: backend, drafts: drafts,
            older: older, newer: newer, olderEditor: olderEditor, newerEditor: newerEditor
        )
    }

    /// What the next launch offers for the file.
    private func recoveredText(_ windows: TwoWindows) async throws -> String? {
        let model = await makeWindow(windows.backend, windows.drafts)
        await model.open(model.entries[0])
        guard let offer = model.draftOffer else { return nil }
        await model.restore(offer)
        return try XCTUnwrap(model.editor).text
    }

    func testNewestTextStaysWhenAnotherWindowIsDoneWithTheSameFile() async throws {
        for newerStoresFirst in [false, true] {
            for ending in ["discard", "save", "undo", "close"] {
                let windows = try await makeTwoWindows()
                defer { try? FileManager.default.removeItem(at: windows.root) }
                let (older, editor) = (windows.older, windows.olderEditor)
                if newerStoresFirst {
                    windows.newer.keepDrafts()
                    older.keepDrafts()
                } else {
                    older.keepDrafts()
                    windows.newer.keepDrafts()
                }

                switch ending {
                case "discard":
                    older.discardDraft(of: editor)
                case "save":
                    await older.finishSave(in: editor) { await editor.save() }
                    XCTAssertNil(older.editor)
                case "undo":
                    editor.text = "text"
                    older.updateDraft(of: editor)
                default:
                    older.editor = nil
                    older.updateDraft(of: editor)
                }

                let recovered = try await recoveredText(windows)
                XCTAssertEqual(recovered, "newer text", "\(ending), newer window stored first: \(newerStoresFirst)")
            }
        }
    }

    func testLateSaveOfAClosedEditorKeepsTheDraftOfAnotherWindow() async throws {
        let windows = try await makeTwoWindows()
        defer { try? FileManager.default.removeItem(at: windows.root) }
        let (older, editor) = (windows.older, windows.olderEditor)
        older.keepDrafts()
        await windows.backend.hold("save /srv/f")
        let save = Task { await older.finishSave(in: editor) { await editor.save() } }
        await windows.backend.waitUntilRequested("save /srv/f")
        older.editor = nil
        windows.newer.keepDrafts()
        await windows.backend.release("save /srv/f")
        await save.value

        XCTAssertEqual(older.transferNotice, "Saved f.")
        let recovered = try await recoveredText(windows)
        XCTAssertEqual(recovered, "newer text")
    }

    func testTextIsKeptAgainOnceItIsTheNewestOrTheOnlyOne() async throws {
        let windows = try await makeTwoWindows()
        defer { try? FileManager.default.removeItem(at: windows.root) }
        func stored() -> String? { windows.drafts.load(serverID: serverID, remotePath: "/srv/f")?.text }
        windows.newer.keepDrafts()
        windows.older.keepDrafts()
        XCTAssertEqual(stored(), "newer text")

        // The other text was given up, so this one is all that is left.
        windows.newer.discardDraft(of: windows.newerEditor)
        XCTAssertNil(stored())
        windows.older.keepDrafts()
        XCTAssertEqual(stored(), "older text")

        // Typing makes a text the newest.
        windows.newer.keepDrafts()
        XCTAssertEqual(stored(), "newer text")
        windows.olderEditor.text = "typed last"
        windows.older.keepDrafts()
        windows.newer.keepDrafts()
        XCTAssertEqual(stored(), "typed last")
    }

    func testStaleOfferLeavesTheDraftThatReplacedIt() async throws {
        for restores in [false, true] {
            let windows = try await makeTwoWindows()
            defer { try? FileManager.default.removeItem(at: windows.root) }
            windows.older.keepDrafts()
            let third = await makeWindow(windows.backend, windows.drafts)
            await third.open(third.entries[0])
            let offer = try XCTUnwrap(third.draftOffer)
            XCTAssertEqual(offer.text, "older text")
            windows.newer.keepDrafts()

            if restores {
                await third.restore(offer)
                let restored = try XCTUnwrap(third.editor)
                XCTAssertEqual(restored.text, "older text")
                // Showing the old text again does not make it the newest.
                third.keepDrafts()
                third.discardDraft(of: restored)
            } else {
                third.discard(offer)
            }

            let recovered = try await recoveredText(windows)
            XCTAssertEqual(recovered, "newer text", "restored: \(restores)")
        }
    }

    func testSaveThatEndsWhileTheDeviceIsLockedLeavesNoDraftInTheWay() async throws {
        let windows = try await makeTwoWindows()
        defer { try? FileManager.default.removeItem(at: windows.root) }
        windows.newer.keepDrafts()
        // Stands in for the lock: the contents can't be read, the attributes can.
        let folder = windows.drafts.rootURL.appendingPathComponent(serverID.uuidString)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        XCTAssertNil(windows.drafts.load(serverID: serverID, remotePath: "/srv/f"))

        await windows.newer.finishSave(in: windows.newerEditor) { await windows.newerEditor.save() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "What was saved must not stay on the device")
        windows.older.keepDrafts()
        let recovered = try await recoveredText(windows)
        XCTAssertEqual(recovered, "older text")
    }

    func testDraftFileOfAnOlderVersionIsOfferedAndRemoved() async throws {
        let windows = try await makeTwoWindows()
        defer { try? FileManager.default.removeItem(at: windows.root) }
        windows.older.keepDrafts()
        // Older versions did not store when the text was changed.
        let folder = windows.drafts.rootURL.appendingPathComponent(serverID.uuidString)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertNotNil(json.removeValue(forKey: "editedAt"))
        try JSONSerialization.data(withJSONObject: json).write(to: file)

        let model = await makeWindow(windows.backend, windows.drafts)
        await model.open(model.entries[0])
        let offer = try XCTUnwrap(model.draftOffer)
        XCTAssertEqual(offer.text, "older text")
        XCTAssertEqual(offer.lastEdit, offer.savedAt)
        model.discard(offer)
        XCTAssertNil(windows.drafts.load(serverID: serverID, remotePath: "/srv/f"))
    }

    func testFileThatCannotBeEditedIsDownloadedWithItsKnownSize() async throws {
        let (cache, root) = tempCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = GatedListingBackend(
            listings: ["/srv": [entry("a.zip", in: "/srv"), entry("link", in: "/srv", kind: .symlink)]],
            linkTargets: ["/srv/link": false]
        )
        let (engine, container) = try makeEngine()
        defer { engine.testTearDown(); _ = container }
        let model = RemoteFileBrowserViewModel(
            serverID: serverID, initialPath: "/srv", backend: backend,
            transferEngine: engine, defaultLocalDir: root, offlineCache: cache
        )
        await model.load()

        for listed in model.entries {
            await model.open(listed)
            model.downloadInsteadOfEditing(try XCTUnwrap(model.editor))
            XCTAssertNil(model.editor)
            XCTAssertNil(model.errorMessage)
        }

        XCTAssertEqual(engine.active.map(\.remotePath), ["/srv/a.zip", "/srv/link"])
        XCTAssertEqual(engine.active.map(\.bytesTotal), [1, 0], "The listing has the size of the link, not of its target")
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
    private let home: String?
    private var fileHash = "v1"

    init(
        listings: [String: [SFTPClient.DirectoryEntry]],
        failing: Set<String> = [],
        linkTargets: [String: Bool] = [:],
        savesFail: Bool = false,
        home: String? = "/"
    ) {
        self.listings = listings
        self.failing = failing
        self.linkTargets = linkTargets
        self.savesFail = savesFail
        self.home = home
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

    func setFileHash(_ hash: String) { fileHash = hash }

    func homeDirectory() async throws -> String {
        guard let home else { throw Failure() }
        return home
    }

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
    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile { .init(contents: Data("text".utf8), hash: fileHash) }
    func saveFile(path: String, contents: Data) async throws -> String {
        await pauseIfHeld("save \(path)")
        if savesFail { throw Failure() }
        return "v2"
    }
    func saveNewFile(path: String, contents: Data) async throws -> String { "" }
    func close() async { closeCount += 1 }
}
