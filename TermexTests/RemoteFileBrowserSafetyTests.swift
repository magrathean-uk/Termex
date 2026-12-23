import XCTest
import SSHCore
@testable import Termex

final class RemoteFileBrowserSafetyTests: XCTestCase {
    func testFileBrowserPresentsDeleteConfirmation() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Termex/Features/Transfers/RemoteFileBrowser.swift"), encoding: .utf8)
        let view = try XCTUnwrap(source.range(of: "struct RemoteFileBrowserSheet: View"))
        XCTAssertTrue(source[view.lowerBound...].contains(".confirmationDialog("))
    }

    @MainActor
    func testPendingDeletionCanBeCancelledWithoutCallingBackend() async {
        let backend = BrowserSafetyBackend()
        let model = RemoteFileBrowserViewModel(serverID: UUID(), initialPath: "/srv", backend: backend)
        let entry = SFTPClient.DirectoryEntry(filename: "old", path: "/srv/old", longname: "old", attrs: .init(), kind: .file)
        model.pendingDeletion = .single(entry)
        XCTAssertEqual(model.pendingDeletion?.title, "Delete old?")
        model.pendingDeletion = nil
        var paths: Set<String> = ["/srv/old", "/srv/other"]
        model.pendingDeletion = .selection(paths)
        paths.removeAll()
        XCTAssertEqual(model.pendingDeletion?.title, "Delete 2 selected item(s)?")
        model.pendingDeletion = nil
        let calls = await backend.calls
        XCTAssertEqual(calls, [])
    }

    @MainActor
    func testRenameAndCreateFolderRejectUnsafeNamesAndAcceptValidNames() async {
        let backend = BrowserSafetyBackend()
        let model = RemoteFileBrowserViewModel(serverID: UUID(), initialPath: "/srv", backend: backend)
        let entry = SFTPClient.DirectoryEntry(filename: "old", path: "/srv/old", longname: "old", attrs: .init(), kind: .file)
        for name in ["", "  \n", ".", "..", "a/b", "a\0b", "../\u{200D}x", "a/\u{301}b"] {
            model.errorMessage = nil
            await model.createFolder(named: name)
            XCTAssertNotNil(model.errorMessage, "create should reject \(name.debugDescription)")
            model.errorMessage = nil
            await model.rename(entry, to: name)
            XCTAssertNotNil(model.errorMessage, "rename should reject \(name.debugDescription)")
        }
        let invalidCalls = await backend.calls
        XCTAssertEqual(invalidCalls, [])
        // Rename now refuses an item that is not in the current listing, so load it first.
        await backend.setListing([entry])
        await model.load()
        await model.createFolder(named: " new folder ")
        await model.rename(entry, to: " new name ")
        let validCalls = await backend.calls
        XCTAssertEqual(validCalls, ["mkdir:/srv/new folder", "rename:/srv/old:/srv/new name"])
    }

    @MainActor
    func testStoredTransferReasonsAreShownAsSentences() {
        for code in ["integrityMismatch", "recordNotSaved", "unsafeDestination", "appTerminated", "backgroundExpired"] {
            XCTAssertTrue(TransferRowView.failureText(for: code).hasSuffix("."), "\(code) is shown as it is stored")
        }
        XCTAssertEqual(TransferRowView.failureText(for: "Permission denied: /srv/a"), "Permission denied: /srv/a")
    }

    @MainActor
    func testRawErrorsOfEarlierRecordsAreShownAsSentences() {
        for error in [
            SFTPError.permissionDenied(path: "/srv/a \"b\""), .noSuchFile(path: nil), .serverFailure(message: "quota"),
            .connectionLost, .channelClosed,
        ] {
            let shown = TransferRowView.failureText(for: String(describing: error))
            XCTAssertFalse(shown.contains("Optional("), shown)
            XCTAssertTrue(shown.contains(" ") || shown == "quota", shown)
        }
        XCTAssertEqual(
            TransferRowView.failureText(for: String(describing: SFTPError.permissionDenied(path: "/srv/a"))),
            "Permission denied: /srv/a"
        )
    }

    func testNamesShowTheCharactersThatHideOrReorderText() {
        XCTAssertEqual(RemoteNameDisplay.name("invoice\u{202E}fdp.exe"), "invoice\\u{202E}fdp.exe")
        XCTAssertEqual(RemoteNameDisplay.name("a\nb\u{1B}[2Jc\u{200D}"), "a\\u{A}b\\u{1B}[2Jc\\u{200D}")
        XCTAssertEqual(RemoteNameDisplay.message("one\ntwo\u{2066}"), "one\ntwo\\u{2066}")
        for name in ["Größe übersicht.txt", "دستور\u{200C}ها.txt", "\u{1F469}\u{200D}\u{1F4BB}.png", "back\\slash"] {
            XCTAssertEqual(RemoteNameDisplay.name(name), name)
        }
    }

    func testModeKeepsTheSpecialBits() {
        func entry(_ name: String, _ mode: UInt32) -> SFTPClient.DirectoryEntry {
            .init(filename: name, path: "/srv/\(name)", longname: name, attrs: .init(permissions: mode), kind: .directory)
        }
        XCTAssertEqual(RemoteFileBrowserViewModel.modeText(0o042775), "2775")
        XCTAssertEqual(RemoteFileBrowserViewModel.modeText(0o041777), "1777")
        XCTAssertEqual(RemoteFileBrowserViewModel.modeText(0o100644), "644")
        XCTAssertEqual(RemoteFileBrowserViewModel.modeText(0o100040), "040")
        XCTAssertEqual(RemoteFileBrowserViewModel.commonModeText(of: [entry("a", 0o042775), entry("b", 0o042775)]), "2775")
        XCTAssertEqual(RemoteFileBrowserViewModel.commonModeText(of: [entry("a", 0o042775), entry("b", 0o040755)]), "")
    }

    @MainActor
    func testProgressCountsTheFinishedFilesOfARunningBatch() {
        let batchID = UUID()
        func record(_ state: TransferRecord.State, total: Int64, done: Int64 = 0, batch: UUID) -> TransferRecord {
            let record = TransferRecord(serverID: "s", kind: .download, localPath: "/l", remotePath: "/r", bytesTotal: total)
            record.state = state
            record.bytesTransferred = done
            record.batchID = batch
            return record
        }
        let finished = record(.completedVerified, total: 300, done: 300, batch: batchID)
        let waiting = record(.queued, total: 100, batch: batchID)
        let earlier = record(.completedVerified, total: 1000, done: 1000, batch: UUID())

        XCTAssertEqual(TransferProgressSummary.fraction(for: [waiting, finished, earlier]), 0.75)
        // Without a size the files count the same, instead of the waiting one not at all.
        waiting.bytesTotal = 0
        XCTAssertEqual(TransferProgressSummary.fraction(for: [waiting, finished, earlier]), 0.5)
        waiting.state = .completedVerified
        XCTAssertNil(TransferProgressSummary.fraction(for: [waiting, finished, earlier]))
    }

    func testWaitingAndPausedTransfersCanBeCancelledLikeRunningOnes() {
        for state: TransferRecord.State in [.queued, .running, .retrying, .paused, .resumable] {
            XCTAssertTrue(TransferClassification.canCancel(state), state.rawValue)
        }
        for state: TransferRecord.State in [.completedVerified, .completedUnverified, .failed, .cancelled] {
            XCTAssertFalse(TransferClassification.canCancel(state), state.rawValue)
        }
    }
}

/// How the shared session of the file browser ends and is replaced.
final class SFTPSessionGateLifetimeTests: XCTestCase {
    func testCloseDuringAnOpenEndsTheSessionThatArrivesLate() async throws {
        let ended = expectation(description: "late session closed")
        let (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)
        let gate = SFTPSessionGate()
        let opening = Task {
            try await gate.open(using: {
                startedContinuation.yield()
                // Lasts until `close()` gives the open up; the session arrives all the same.
                try? await Task.sleep(for: .seconds(60))
                return SFTPSession(writer: SilentSFTPWriter(), onClose: { ended.fulfill() })
            })
        }
        for await _ in started { break }

        await gate.close()

        await fulfillment(of: [ended], timeout: 5)
        do {
            _ = try await opening.value
            XCTFail("The caller must not get a session that was closed")
        } catch {
            XCTAssertEqual(error as? SFTPError, .channelClosed)
        }
    }

    func testGateThatIsReleasedEndsItsSession() async throws {
        let ended = expectation(description: "session closed")
        var gate: SFTPSessionGate? = SFTPSessionGate()
        _ = try await gate?.open(using: {
            SFTPSession(writer: SilentSFTPWriter(), onClose: { ended.fulfill() })
        })

        gate = nil

        await fulfillment(of: [ended], timeout: 5)
    }

    func testCallersThatFindTheSameDeadSessionShareOneReopen() async throws {
        let gate = SFTPSessionGate()
        let dead = SFTPSession(writer: SilentSFTPWriter())
        let fresh = SFTPSession(writer: SilentSFTPWriter())
        _ = try await gate.open(using: { dead })

        await gate.discard(dead)
        let reopened = try await gate.open(using: { fresh })
        XCTAssertTrue(reopened === fresh)

        // The second caller reports the old session after the first has reopened.
        await gate.discard(dead)
        let current = try await gate.open(using: { SFTPSession(writer: SilentSFTPWriter()) })
        XCTAssertTrue(current === fresh)
    }
}

private struct SilentSFTPWriter: SFTPWriter {
    func write(_ packet: SFTPPacket) async throws {}
}

private actor BrowserSafetyBackend: RemoteFileBrowserBackend {
    var calls: [String] = []
    var listing: [SFTPClient.DirectoryEntry] = []
    func setListing(_ entries: [SFTPClient.DirectoryEntry]) { listing = entries }
    func homeDirectory() async throws -> String { "/srv" }
    func listDirectory(_ path: String) async throws -> [SFTPClient.DirectoryEntry] { listing }
    func createDirectory(path: String) async throws { calls.append("mkdir:\(path)") }
    func rename(oldPath: String, newPath: String) async throws { calls.append("rename:\(oldPath):\(newPath)") }
    func removeFile(path: String) async throws { calls.append("remove:\(path)") }
    func removeDirectory(path: String) async throws { calls.append("rmdir:\(path)") }
    func chmod(path: String, permissions: UInt32) async throws {}
    func loadFile(path: String) async throws -> RemoteEditDraft.LoadedFile { .init(contents: Data(), hash: "") }
    func saveFile(path: String, contents: Data) async throws -> String { "" }
    func saveNewFile(path: String, contents: Data) async throws -> String { "" }
    func close() async {}
}
