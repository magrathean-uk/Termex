import Crypto
import Foundation
@testable import SSHCore
import XCTest

final class SFTPFolderTransferTests: XCTestCase {
    func testDownloadGoesOnPastRefusedItemsAndNamesWhatIsMissing() async throws {
        let server = FolderServer(
            files: ["/data/a.txt": Data("one".utf8), "/data/b.log": Data("secret".utf8), "/data/sub/c.txt": Data("three".utf8)],
            folders: [
                "/data": [
                    .folder("closed"), .folder("sub"), .file("a.txt"), .file("b.log"), .link("current"),
                    .init(name: "odd", permissions: nil), .file("up/../out"), .init(name: ".", permissions: 0o040755)
                ],
                "/data/sub": [.file("c.txt")]
            ],
            refused: ["/data/b.log", "/data/closed"]
        )
        let sftp = await server.client()
        let destination = try scratchFolder().appendingPathComponent("data", isDirectory: true)

        let result = try await sftp.downloadFolder(remotePath: "/data", localURL: destination)

        XCTAssertEqual(result.failed.map(\.path), ["/data/b.log", "/data/closed"])
        XCTAssertEqual(result.failed.first?.message, "Permission denied: /data/b.log")
        XCTAssertEqual(result.skipped, [
            .init(path: "/data/current", reason: .symbolicLink),
            .init(path: "/data/odd", reason: .unknownType),
            .init(path: "/data/up/../out", reason: .unsafeName)
        ])
        XCTAssertFalse(result.isComplete)
        XCTAssertEqual(result.filesTransferred, 2)
        XCTAssertEqual(result.bytesTransferred, 8)
        XCTAssertEqual(try files(in: destination), ["a.txt": "one", "sub/c.txt": "three"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("closed").path))
        // Folders first, then names, whichever file arrived first.
        let manifest = "/data/sub/c.txt:5:\(hash("three"))\n/data/a.txt:3:\(hash("one"))\n"
        XCTAssertEqual(result.manifestHash, hash(manifest))
        let open = await server.openHandles
        XCTAssertEqual(open, 0)
    }

    func testSecondRunFetchesOnlyWhatIsMissingOrHasChanged() async throws {
        let server = FolderServer(
            files: ["/data/kept": Data("one".utf8), "/data/newer": Data("two".utf8), "/data/timeless": Data("abc".utf8)],
            folders: ["/data": [
                .file("kept", size: 3, mtime: 1_000), .file("newer", size: 3, mtime: 1_000), .file("timeless")
            ]]
        )
        let sftp = await server.client()
        let destination = try scratchFolder()
        let first = try await sftp.downloadFolder(remotePath: "/data", localURL: destination)

        await server.replace("/data/newer", with: Data("TWO".utf8), listing: "/data", as: [
            .file("kept", size: 3, mtime: 1_000), .file("newer", size: 3, mtime: 2_000), .file("timeless")
        ])
        let second = try await sftp.downloadFolder(remotePath: "/data", localURL: destination)

        let opened = await server.openedFiles
        XCTAssertEqual(opened.filter { $0 == "/data/kept" }.count, 1, "An unchanged file was fetched again")
        XCTAssertEqual(opened.filter { $0 == "/data/newer" }.count, 2)
        XCTAssertEqual(opened.filter { $0 == "/data/timeless" }.count, 2, "Without a time it can have changed")
        XCTAssertEqual(try files(in: destination), ["kept": "one", "newer": "TWO", "timeless": "abc"])
        XCTAssertEqual(second.filesTransferred, 3)
        XCTAssertEqual(second.bytesTransferred, first.bytesTransferred)
        let fresh = try await sftp.downloadFolder(remotePath: "/data", localURL: scratchFolder())
        XCTAssertEqual(second.manifestHash, fresh.manifestHash)
    }

    func testSecondRunDropsWhatIsGoneFromTheServer() async throws {
        let server = FolderServer(
            files: ["/data/kept": Data("one".utf8), "/data/old/gone": Data("two".utf8)],
            folders: ["/data": [.file("kept", size: 3, mtime: 1_000), .folder("old")], "/data/old": [.file("gone")]]
        )
        let sftp = await server.client()
        let destination = try scratchFolder()
        _ = try await sftp.downloadFolder(remotePath: "/data", localURL: destination, removesOtherItems: true)
        XCTAssertEqual(try files(in: destination), ["kept": "one", "old/gone": "two"])

        await server.replace("/data/kept", with: Data("one".utf8), listing: "/data", as: [.file("kept", size: 3, mtime: 1_000)])
        let second = try await sftp.downloadFolder(remotePath: "/data", localURL: destination, removesOtherItems: true)

        XCTAssertTrue(second.isComplete)
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: destination.path), ["kept"])
    }

    func testResumedFolderReplacesChangedTypesAndMatchesAFreshDownload() async throws {
        let keep: FolderServer.Entry = .file("kept", size: 3, mtime: 1_000)
        let original = FolderServer(
            files: ["/data/kept": Data("one".utf8),
                    "/data/becameFolder": Data("old file".utf8),
                    "/data/becameFile/stale": Data("old child".utf8)],
            folders: [
                "/data": [.folder("becameFile"), .file("becameFolder"), keep],
                "/data/becameFile": [.file("stale")],
            ]
        )
        let staging = try scratchFolder()
        let oldClient = await original.client()
        _ = try await oldClient.downloadFolder(remotePath: "/data", localURL: staging, removesOtherItems: true)

        let changed = FolderServer(
            files: ["/data/kept": Data("one".utf8), "/data/becameFile": Data("new file".utf8)],
            folders: ["/data": [.folder("becameFolder"), .file("becameFile"), keep], "/data/becameFolder": []]
        )
        let client = await changed.client()
        let resumed = try await client.downloadFolder(remotePath: "/data", localURL: staging, removesOtherItems: true)
        let reopened = await changed.openedFiles
        XCTAssertEqual(reopened, ["/data/becameFile"])

        let fresh = try scratchFolder()
        let expected = try await client.downloadFolder(remotePath: "/data", localURL: fresh, removesOtherItems: true)
        XCTAssertTrue(resumed.isComplete)
        XCTAssertEqual(resumed, expected)
        XCTAssertEqual(try files(in: staging), ["becameFile": "new file", "kept": "one"])
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: staging.path).sorted(),
                       ["becameFile", "becameFolder", "kept"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.appendingPathComponent("becameFolder").path), [])
    }

    func testStagedFolderCleanupFailureAbortsTheDownload() async throws {
        let server = FolderServer(files: ["/data/fresh": Data("new".utf8)], folders: ["/data": [.file("fresh")]])
        var client = await server.client()
        let staging = try scratchFolder()
        let stale = staging.appendingPathComponent("stale")
        try Data("obsolete".utf8).write(to: stale)
        client.removeStagedItem = { url in
            XCTAssertEqual(url, stale)
            throw CocoaError(.fileWriteNoPermission)
        }

        do {
            _ = try await client.downloadFolder(remotePath: "/data", localURL: staging, removesOtherItems: true)
            XCTFail("A staged folder with obsolete files must not be returned for publication")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
        }
        XCTAssertEqual(try Data(contentsOf: stale), Data("obsolete".utf8))
    }

    /// 20 files of 40 chunks each: several are open at a time, and together
    /// they never ask for more than one file may.
    func testDownloadFetchesSeveralFilesAtOnceWithinOneRequestLimit() async throws {
        let names = (10..<30).map { "f\($0)" }
        let content = Data(repeating: 7, count: 160)
        let server = FolderServer(
            files: Dictionary(uniqueKeysWithValues: names.map { ("/data/\($0)", content) }),
            folders: ["/data": names.map { .file($0) }],
            delay: 2_000_000
        )
        let sftp = await server.client()
        let progress = FolderProgressLog()

        let result = try await sftp.downloadFolder(remotePath: "/data", localURL: scratchFolder(), chunkSize: 4) {
            progress.append($0)
        }

        XCTAssertEqual(result.filesTransferred, 20)
        XCTAssertTrue(result.isComplete)
        let openAtOnce = await server.mostOpenHandles
        XCTAssertGreaterThan(openAtOnce, 1, "The files were fetched one after the other")
        XCTAssertLessThanOrEqual(openAtOnce, SFTPClient.folderItemsAtOnce)
        let requestsAtOnce = await server.mostDataRequests
        XCTAssertLessThanOrEqual(requestsAtOnce, SFTPClient.defaultInFlightWindow)

        let events = progress.events
        XCTAssertEqual(events.last, .init(bytesTransferred: 3200, bytesTotal: 3200, filesTransferred: 20))
        XCTAssertTrue(events.dropLast().allSatisfy { $0.bytesTotal == 0 }, "A total was reported before it was known")
        XCTAssertEqual(events.compactMap(\.filesTransferred), events.compactMap(\.filesTransferred).sorted())
    }

    func testDownloadEndsWhenTheConnectionIsLost() async throws {
        let server = FolderServer(
            files: ["/data/a": Data("1".utf8), "/data/b": Data("2".utf8)],
            folders: ["/data": [.file("a"), .file("b")]],
            losesConnectionAt: "/data/a"
        )
        let sftp = await server.client()
        do {
            _ = try await sftp.downloadFolder(remotePath: "/data", localURL: scratchFolder())
            XCTFail("Expected the lost connection to surface")
        } catch {
            XCTAssertEqual(error as? SFTPError, .connectionLost)
        }
    }

    func testDownloadThrowsWhenTheFolderItselfIsRefused() async throws {
        let server = FolderServer(files: [:], folders: ["/data": []], refused: ["/data"])
        let sftp = await server.client()
        do {
            _ = try await sftp.downloadFolder(remotePath: "/data", localURL: scratchFolder())
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? SFTPError, .permissionDenied(path: "/data"))
        }
    }

    func testCancelledDownloadClosesEveryHandle() async throws {
        let probe: FolderOwnershipProbe
        do {
            let names = (10..<20).map { "f\($0)" }
            let server = FolderServer(
                files: Dictionary(uniqueKeysWithValues: names.map { ("/data/\($0)", Data(repeating: 1, count: 40_000)) }),
                folders: ["/data": names.map { .file($0) }],
                delay: 1_000_000
            )
            let sftp = await server.client()
            probe = await FolderOwnershipProbe(server: server, session: server.session)
            let destination = try scratchFolder()
            let concurrentHandles = expectation(description: "two file handles are open at the same time")
            await server.holdReadReplies { concurrentHandles.fulfill() }
            let task = Task { try await sftp.downloadFolder(remotePath: "/data", localURL: destination, chunkSize: 4) }
            defer {
                task.cancel()
                Task { await server.releaseReadReplies() }
            }
            await fulfillment(of: [concurrentHandles], timeout: 2)
            let openBeforeCancellation = await server.openHandles
            XCTAssertGreaterThan(openBeforeCancellation, 1)

            task.cancel()
            let result = await task.result
            XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
            await server.releaseReadReplies()

            // An OPEN whose reply was already on its way also needs a CLOSE.
            for _ in 0..<500 {
                if await server.isDrained { break }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            let drained = await server.isDrained
            XCTAssertTrue(drained, "a handle or in-flight reply outlived the transfer")
            XCTAssertEqual(try files(in: destination), [:])
        }
        try await assertReleased(probe)
    }

    func testFolderServerAndSessionAreReleasedAfterASuccessfulDownload() async throws {
        let probe: FolderOwnershipProbe
        do {
            let server = FolderServer(
                files: ["/data/one": Data("one".utf8)], folders: ["/data": [.file("one")]],
                delay: 1_000_000
            )
            let sftp = await server.client()
            probe = await FolderOwnershipProbe(server: server, session: server.session)
            let result = try await sftp.downloadFolder(remotePath: "/data", localURL: scratchFolder())
            XCTAssertEqual(result.filesTransferred, 1)
        }
        try await assertReleased(probe)
    }

    private func assertReleased(_ probe: FolderOwnershipProbe) async throws {
        for _ in 0..<500 {
            if probe.server == nil && probe.session == nil { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertNil(probe.server)
        XCTAssertNil(probe.session)
    }

    func testUploadGoesOnPastRefusedItemsAndNamesWhatIsMissing() async throws {
        let source = try scratchFolder()
        for folder in ["sub", "closed"] {
            try FileManager.default.createDirectory(
                at: source.appendingPathComponent(folder), withIntermediateDirectories: true
            )
        }
        for (name, text) in ["a": "one", "taken": "new", "sub/c": "three", "closed/d": "four"] {
            try Data(text.utf8).write(to: source.appendingPathComponent(name))
        }
        try FileManager.default.createSymbolicLink(
            atPath: source.appendingPathComponent("link").path, withDestinationPath: "a"
        )
        let server = FolderServer(
            files: ["/up/taken": Data("old".utf8)], folders: ["/up": []], refused: ["/up/closed"]
        )
        let sftp = await server.client()

        let result = try await sftp.uploadFolder(localURL: source, remotePath: "/up")

        XCTAssertEqual(result.filesTransferred, 2)
        XCTAssertEqual(result.bytesTransferred, 8)
        XCTAssertEqual(result.failed, [
            .init(path: "closed", message: "Permission denied: /up/closed"),
            .init(path: "taken", message: SFTPTargetExistsError(path: "/up/taken").description)
        ])
        XCTAssertEqual(result.skipped, [.init(path: "link", reason: .symbolicLink)])
        let stored = await server.files
        XCTAssertEqual(stored, [
            "/up/a": Data("one".utf8), "/up/sub/c": Data("three".utf8), "/up/taken": Data("old".utf8)
        ])
    }

    func testFolderUploadSkipsPerFileDigestsAndKeepsManifestAndProgress() async throws {
        let source = try scratchFolder()
        let nested = source.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let payload = nested.appendingPathComponent("data")
        let bytes = Data("hello".utf8)
        try bytes.write(to: payload)
        let server = FolderServer(files: [:], folders: ["/up": []])
        let digestCount = ReadCounter()
        var client = await server.client()
        client.onUploadDigestFinalized = { digestCount.count() }
        let progress = FolderProgressLog()

        let result = try await client.uploadFolder(localURL: source, remotePath: "/up", chunkSize: 2) {
            progress.append($0)
        }

        XCTAssertEqual(digestCount.total, 0)
        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.manifestHash, hash("nested/data:5\n"))
        XCTAssertEqual(result.filesTransferred, 1)
        XCTAssertEqual(result.bytesTransferred, 5)
        XCTAssertEqual(progress.events.last, .init(bytesTransferred: 5, bytesTotal: 5, filesTransferred: 1))
        let saved = await server.files
        XCTAssertEqual(saved, ["/up/nested/data": bytes])

        let singleHash = try await client.upload(localURL: payload, remotePath: "/up/single", chunkSize: 2)
        XCTAssertEqual(singleHash, hash(bytes))
        XCTAssertEqual(digestCount.total, 1)
    }

    func testUploadOfAFolderThatIsGoneFailsBeforeAnyRemoteWork() async throws {
        let server = FolderServer(files: [:], folders: [:])
        let sftp = await server.client()
        let gone = try scratchFolder().appendingPathComponent("gone", isDirectory: true)
        do {
            let result = try await sftp.uploadFolder(localURL: gone, remotePath: "/up")
            XCTFail("A missing folder was reported as \(result)")
        } catch {
            XCTAssertTrue(error is CocoaError, "\(error)")
        }
        let created = await server.exists("/up")
        XCTAssertFalse(created)
    }

    func testUploadNamesAFolderThatCannotBeListed() async throws {
        let source = try scratchFolder()
        let locked = source.appendingPathComponent("open/locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        for name in ["a", "open/b", "open/locked/c"] {
            try Data("one".utf8).write(to: source.appendingPathComponent(name))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        try XCTSkipIf(FileManager.default.isReadableFile(atPath: locked.path), "This user, such as root, can read every folder.")
        let server = FolderServer(files: [:], folders: ["/up": []])
        let sftp = await server.client()
        let progress = FolderProgressLog()

        let result = try await sftp.uploadFolder(localURL: source, remotePath: "/up") { progress.append($0) }

        XCTAssertFalse(result.isComplete)
        XCTAssertEqual(result.failed.map(\.path), ["open/locked"])
        XCTAssertNotEqual(result.failed.first?.message, "")
        XCTAssertEqual(result.leftOutSummary?.hasPrefix("Could not copy 1 item: locked."), true)
        XCTAssertEqual(result.filesTransferred, 2)
        XCTAssertEqual(progress.events.last?.bytesTotal, 6)
        let stored = await server.files
        XCTAssertEqual(stored.keys.sorted(), ["/up/a", "/up/open/b"])
    }

    func testUploadOfAnEmptyFolderIsComplete() async throws {
        let source = try scratchFolder()
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("sub", isDirectory: true), withIntermediateDirectories: true
        )
        let server = FolderServer(files: [:], folders: [:])
        let sftp = await server.client()

        let result = try await sftp.uploadFolder(localURL: source, remotePath: "/up")

        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.filesTransferred, 0)
        let created = await server.exists("/up/sub")
        XCTAssertTrue(created)
    }

    /// At the last item no later item is left to notice it, so the first request has to.
    func testCancellingTheWalkOverALocalFolderStopsBeforeAnyRemoteWork() async throws {
        let source = try scratchFolder()
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("sub/deep", isDirectory: true), withIntermediateDirectories: true
        )
        for name in ["a", "sub/b", "sub/deep/c"] {
            try Data("one".utf8).write(to: source.appendingPathComponent(name))
        }
        for last in [1, 3, 5] {
            let server = FolderServer(files: [:], folders: [:])
            let listed = ReadCounter()
            var sftp = await server.client()
            sftp.onLocalFolderItem = { _ in listed.count(cancellingAt: last) }

            await assertCancelled { [sftp] in _ = try await sftp.uploadFolder(localURL: source, remotePath: "/up") }

            XCTAssertEqual(listed.total, last)
            let created = await server.exists("/up")
            XCTAssertFalse(created, "Cancelled at item \(last)")
        }
    }

    /// The total comes from the walk itself; what arrives is counted from the file as it is then.
    func testUploadTakesSizesDuringTheWalkAndCountsAChangedFileAsCopied() async throws {
        let source = try scratchFolder()
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("sub/empty", isDirectory: true), withIntermediateDirectories: true
        )
        for (name, text) in ["a": "one", "none": "", "sub/grows": "four"] {
            try Data(text.utf8).write(to: source.appendingPathComponent(name))
        }
        // Longer than every file together, so its size would show in the total.
        let outside = try scratchFolder().appendingPathComponent("outside")
        try Data(repeating: 1, count: 100).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: source.appendingPathComponent("link"), withDestinationURL: outside
        )
        let server = FolderServer(files: [:], folders: ["/up": []])
        var sftp = await server.client()
        sftp.onLocalFolderItem = { url in
            if url.lastPathComponent == "grows" { try? Data("four and more".utf8).write(to: url) }
        }
        let progress = FolderProgressLog()

        let result = try await sftp.uploadFolder(localURL: source, remotePath: "/up") { progress.append($0) }

        XCTAssertEqual(progress.events.last, .init(bytesTransferred: 16, bytesTotal: 7, filesTransferred: 3))
        XCTAssertEqual(result.bytesTransferred, 16)
        XCTAssertEqual(result.skipped, [.init(path: "link", reason: .symbolicLink)])
        XCTAssertEqual(result.failed, [])
        let stored = await server.files
        XCTAssertEqual(stored, [
            "/up/a": Data("one".utf8), "/up/none": Data(), "/up/sub/grows": Data("four and more".utf8)
        ])
        let created = await server.exists("/up/sub/empty")
        XCTAssertTrue(created)
    }

    // MARK: Checking a file on this device again

    /// Ten reads of the chunk size and a short one.
    private let large = Data((0..<(SFTPClient.defaultChunkSize * 10 + 5)).map { UInt8(truncatingIfNeeded: $0 / 7) })

    func testCancellingTheCheckOfADownloadStopsAtOnceAndKeepsThePartial() async throws {
        let server = FolderServer(files: ["/large": large], folders: [:])
        let partial = try scratchFolder().appendingPathComponent("partial")
        let reads = ReadCounter()

        var sftp = await server.client()
        sftp.onVerificationRead = { reads.count(cancellingAt: 3) }
        await assertCancelled { [sftp] in
            _ = try await sftp.stageResumableDownload(remotePath: "/large", temporaryLocalURL: partial, resumeOffset: 0)
        }
        XCTAssertEqual(reads.total, 3)
        let open = await server.openHandles
        XCTAssertEqual(open, 0)
        XCTAssertEqual(try Data(contentsOf: partial), large, "The next attempt needs what has arrived")

        reads.reset()
        sftp.onVerificationRead = { reads.count() }
        let staged = try await sftp.stageResumableDownload(
            remotePath: "/large", temporaryLocalURL: partial, resumeOffset: UInt64(large.count)
        )
        XCTAssertEqual(staged.sha256, hash(large))
        XCTAssertEqual(staged.resumedOffset, UInt64(large.count))
        XCTAssertEqual(reads.total, 11)
    }

    func testCancellingTheCheckOfAReusedFolderFileStopsAtOnce() async throws {
        let entry = FolderServer.Entry.file("large", size: UInt64(large.count), mtime: 1_000)
        let server = FolderServer(files: ["/data/large": large], folders: ["/data": [entry]])
        let destination = try scratchFolder()
        let reads = ReadCounter()
        var sftp = await server.client()
        let first = try await sftp.downloadFolder(remotePath: "/data", localURL: destination)

        sftp.onVerificationRead = { reads.count(cancellingAt: 3) }
        await assertCancelled { [sftp] in
            _ = try await sftp.downloadFolder(remotePath: "/data", localURL: destination)
        }
        XCTAssertEqual(reads.total, 3)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("large")), large)

        sftp.onVerificationRead = {}
        let second = try await sftp.downloadFolder(remotePath: "/data", localURL: destination)
        XCTAssertEqual(second.manifestHash, first.manifestHash)
        let opened = await server.openedFiles
        XCTAssertEqual(opened, ["/data/large"], "The reused file was fetched again")
    }

    func testCancellingTheCheckOfAnUploadLeavesTheTargetAloneAndCanBeRepeated() async throws {
        let source = try scratchFolder().appendingPathComponent("large")
        try large.write(to: source)
        let server = FolderServer(files: [:], folders: ["/up": []])
        let reads = ReadCounter()
        var sftp = await server.client()

        sftp.onVerificationRead = { reads.count(cancellingAt: 3) }
        await assertCancelled { [sftp] in
            _ = try await sftp.uploadResumable(
                localURL: source, remotePath: "/up/large", temporaryRemotePath: "/up/.part", resumeOffset: 0
            )
        }
        XCTAssertEqual(reads.total, 3)
        let open = await server.openHandles
        XCTAssertEqual(open, 0)
        let afterCancel = await server.files
        XCTAssertEqual(afterCancel, ["/up/.part": large], "A cancelled upload must not be in place already")

        reads.reset()
        sftp.onVerificationRead = { reads.count() }
        let result = try await sftp.uploadResumable(
            localURL: source, remotePath: "/up/large", temporaryRemotePath: "/up/.part", resumeOffset: 0
        )
        XCTAssertEqual(result, hash(large))
        XCTAssertEqual(reads.total, 11)
        let afterRetry = await server.files
        XCTAssertEqual(afterRetry, ["/up/large": large])
    }

    private func assertCancelled(
        line: UInt = #line,
        _ operation: @escaping @Sendable () async throws -> Void
    ) async {
        // A task of its own, because the operation cancels the task it runs in.
        let result = await Task { try await operation() }.result
        XCTAssertThrowsError(try result.get(), line: line) { XCTAssertTrue($0 is CancellationError, "\($0)", line: line) }
    }

    /// The STAT that looks for an existing folder must not replace the reason.
    func testUploadReportsWhyTheFolderCouldNotBeCreated() async throws {
        let server = FolderServer(files: [:], folders: [:], refused: ["/root/new"])
        let sftp = await server.client()
        do {
            _ = try await sftp.uploadFolder(localURL: scratchFolder(), remotePath: "/root/new")
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? SFTPError, .permissionDenied(path: "/root/new"))
        }
    }

    func testTemporaryNamesOfLongFileNamesFitTheFileSystem() async throws {
        let long = String(repeating: "漢", count: 85)
        XCTAssertEqual(long.utf8.count, 255)
        let id = UUID()
        let name = SFTPClient.temporaryFileName(for: long, id: id)
        XCTAssertEqual(name, ".termex-tmp-\(id.uuidString)-" + String(repeating: "漢", count: 33))
        XCTAssertEqual(SFTPClient.temporaryFileName(for: "a.txt", id: id), ".termex-tmp-\(id.uuidString)-a.txt")

        // The server refuses longer names, as real file systems do.
        let server = FolderServer(files: [:], folders: ["/d": []])
        let sftp = await server.client()
        _ = try await sftp.writeFile(path: "/d/\(long)", contents: Data("text".utf8))
        let stored = await server.files
        XCTAssertEqual(stored, ["/d/\(long)": Data("text".utf8)])
        let destination = try scratchFolder().appendingPathComponent(long)
        _ = try await sftp.download(remotePath: "/d/\(long)", localURL: destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data("text".utf8))
    }

    func testSummaryOfAnIncompleteCopyCountsAndNamesItems() {
        func result(
            skipped: [SFTPFolderTransferResult.SkippedItem] = [],
            failed: [SFTPFolderTransferResult.FailedItem] = []
        ) -> SFTPFolderTransferResult {
            .init(manifestHash: "", filesTransferred: 1, bytesTransferred: 1, skipped: skipped, failed: failed)
        }
        XCTAssertNil(result().leftOutSummary)
        XCTAssertEqual(
            result(skipped: ["/d/x", "/d/y"].map { .init(path: $0, reason: .symbolicLink) }).leftOutSummary,
            "Skipped 2 links: x, y."
        )
        XCTAssertEqual(
            result(failed: (1...7).map { .init(path: "/d/\($0)", message: "Permission denied: /d/\($0)") }).leftOutSummary,
            "Could not copy 7 items: 1, 2, 3, 4, 5 and 2 more. Permission denied: /d/1."
        )
        var skipped = (1...6).map { SFTPFolderTransferResult.SkippedItem(path: "/d/link\($0)", reason: .symbolicLink) }
        skipped.insert(.init(path: "/d/odd", reason: .unknownType), at: 1)
        skipped.append(.init(path: "/d/a/b", reason: .unsafeName))
        XCTAssertEqual(
            result(skipped: skipped).leftOutSummary,
            "Skipped 6 links: link1, link2, link3, link4, link5 and 1 more. "
                + "Skipped 1 item of unknown type: odd. Skipped 1 item with an unusable name."
        )
    }

    private func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// Every file below `folder`, by relative path.
    private func files(in folder: URL) throws -> [String: String] {
        var found: [String: String] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            let url = folder.appendingPathComponent(path)
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            found[path] = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        }
        return found
    }

    private func hash(_ text: String) -> String { hash(Data(text.utf8)) }

    private func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Counts the reads of a check and can cancel the task that makes them.
private final class ReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    var total: Int { lock.withLock { reads } }

    func count(cancellingAt last: Int? = nil) {
        let isLast = lock.withLock {
            reads += 1
            return reads == last
        }
        if isLast { withUnsafeCurrentTask { $0?.cancel() } }
    }

    func reset() { lock.withLock { reads = 0 } }
}

/// A small SFTP server in memory that answers each request by itself.
private actor FolderServer: SFTPWriter {
    struct Entry: Sendable {
        let name: String
        let permissions: UInt32?
        var size: UInt64?
        var mtime: UInt32?

        static func file(_ name: String, size: UInt64? = nil, mtime: UInt32? = nil) -> Entry {
            .init(name: name, permissions: 0o100644, size: size, mtime: mtime)
        }
        static func folder(_ name: String) -> Entry { .init(name: name, permissions: 0o040755) }
        static func link(_ name: String) -> Entry { .init(name: name, permissions: 0o120777) }
    }

    private(set) var files: [String: Data]
    private var folders: [String: [Entry]]
    private let refused: Set<String>
    private let lostPath: String?
    private let delay: UInt64
    private(set) weak var session: SFTPSession?
    private var handles: [Data: (path: String, listed: Bool)] = [:]
    private var nextHandle: UInt32 = 0
    private var dataRequests = 0
    private var activeWrites = 0
    private var holdsReadReplies = false
    private var heldReadReplies: [CheckedContinuation<Void, Never>] = []
    private var reportConcurrentHandles: (@Sendable () -> Void)?
    private(set) var mostOpenHandles = 0
    private(set) var openedFiles: [String] = []
    private(set) var mostDataRequests = 0

    var openHandles: Int { handles.count }
    var isDrained: Bool { handles.isEmpty && activeWrites == 0 }

    func exists(_ path: String) -> Bool { folders[path] != nil || files[path] != nil }

    init(
        files: [String: Data],
        folders: [String: [Entry]],
        refused: Set<String> = [],
        losesConnectionAt lostPath: String? = nil,
        delay: UInt64 = 0
    ) {
        self.files = files
        self.folders = folders
        self.refused = refused
        self.lostPath = lostPath
        self.delay = delay
    }

    func client() -> SFTPClient {
        let session = SFTPSession(writer: self)
        self.session = session
        return SFTPClient(session: session)
    }

    func replace(_ path: String, with data: Data, listing folder: String, as entries: [Entry]) {
        files[path] = data
        folders[folder] = entries
    }

    func holdReadReplies(reportConcurrentHandles: @escaping @Sendable () -> Void) {
        holdsReadReplies = true
        self.reportConcurrentHandles = reportConcurrentHandles
    }

    func releaseReadReplies() {
        holdsReadReplies = false
        reportConcurrentHandles = nil
        for waiter in heldReadReplies {
            waiter.resume()
        }
        heldReadReplies.removeAll()
    }

    func write(_ packet: SFTPPacket) async throws {
        activeWrites += 1
        defer { activeWrites -= 1 }
        let isData = switch packet {
        case .read, .write: true
        default: false
        }
        if isData {
            dataRequests += 1
            mostDataRequests = max(mostDataRequests, dataRequests)
        }
        if delay > 0 {
            // A request that was sent is answered, even when it is given up.
            let delay = delay
            await Task.detached { try? await Task.sleep(nanoseconds: delay) }.value
        }
        if case .read = packet, holdsReadReplies {
            await withCheckedContinuation { heldReadReplies.append($0) }
        }
        if isData { dataRequests -= 1 }
        let reply = answer(packet)
        await session?.receive(reply)
    }

    private func answer(_ packet: SFTPPacket) -> SFTPPacket {
        func status(_ id: UInt32, _ code: SFTPStatusCode) -> SFTPPacket {
            .status(requestID: id, code: code, message: "", language: "")
        }
        func open(_ id: UInt32, _ path: String) -> SFTPPacket {
            nextHandle += 1
            let handle = withUnsafeBytes(of: nextHandle) { Data($0) }
            handles[handle] = (path, false)
            mostOpenHandles = max(mostOpenHandles, handles.count)
            return .handle(requestID: id, handle: handle)
        }

        switch packet {
        case .realpath(let id, let path):
            return .name(requestID: id, items: [SFTPNameItem(filename: path, longname: "", attrs: .empty)])
        case .opendir(let id, let path):
            guard !refused.contains(path) else { return status(id, .permissionDenied) }
            guard folders[path] != nil else { return status(id, .noSuchFile) }
            return open(id, path)
        case .readdir(let id, let handle):
            guard let (path, listed) = handles[handle] else { return status(id, .failure) }
            guard !listed, let entries = folders[path] else { return status(id, .eof) }
            handles[handle] = (path, true)
            return .name(requestID: id, items: entries.map {
                SFTPNameItem(filename: $0.name, longname: "", attrs: .init(size: $0.size, permissions: $0.permissions, mtime: $0.mtime))
            })
        case .open(let id, let path, let flags, _):
            guard path != lostPath else { return status(id, .connectionLost) }
            guard !refused.contains(path) else { return status(id, .permissionDenied) }
            guard (path.split(separator: "/").last?.utf8.count ?? 0) <= 255 else { return status(id, .failure) }
            if flags.contains(.create) {
                files[path] = Data()
            } else if files[path] == nil {
                return status(id, .noSuchFile)
            }
            openedFiles.append(path)
            let reply = open(id, path)
            if handles.count > 1 {
                reportConcurrentHandles?()
                reportConcurrentHandles = nil
            }
            return reply
        case .fstat(let id, let handle):
            guard let path = handles[handle]?.path, let data = files[path] else { return status(id, .failure) }
            return .attrs(requestID: id, attrs: .init(size: UInt64(data.count), permissions: 0o100644))
        case .read(let id, let handle, let offset, let length):
            guard let path = handles[handle]?.path, let data = files[path] else { return status(id, .failure) }
            guard offset < UInt64(data.count) else { return status(id, .eof) }
            return .data(requestID: id, data: Data(data.dropFirst(Int(offset)).prefix(Int(length))))
        case .write(let id, let handle, let offset, let data):
            guard let path = handles[handle]?.path, let stored = files[path] else { return status(id, .failure) }
            // Writes of one file overtake each other, so each keeps what is there after it.
            var contents = stored
            if contents.count < Int(offset) + data.count {
                contents.append(Data(count: Int(offset) + data.count - contents.count))
            }
            contents.replaceSubrange(Int(offset)..<(Int(offset) + data.count), with: data)
            files[path] = contents
            return status(id, .ok)
        case .close(let id, let handle):
            return status(id, handles.removeValue(forKey: handle) == nil ? .failure : .ok)
        case .stat(let id, let path), .lstat(let id, let path):
            if folders[path] != nil { return .attrs(requestID: id, attrs: .init(permissions: 0o040755)) }
            guard let data = files[path] else { return status(id, .noSuchFile) }
            return .attrs(requestID: id, attrs: .init(size: UInt64(data.count), permissions: 0o100644))
        case .mkdir(let id, let path, _):
            guard !refused.contains(path) else { return status(id, .permissionDenied) }
            guard folders[path] == nil else { return status(id, .failure) }
            folders[path] = []
            return status(id, .ok)
        case .rename(let id, let oldPath, let newPath):
            guard let data = files.removeValue(forKey: oldPath) else { return status(id, .noSuchFile) }
            files[newPath] = data
            return status(id, .ok)
        case .remove(let id, let path):
            return status(id, files.removeValue(forKey: path) == nil ? .noSuchFile : .ok)
        case .setstat(let id, _, _), .rmdir(let id, _), .extended(let id, _, _):
            return status(id, .operationUnsupported)
        case .initialize, .version, .status, .handle, .data, .name, .attrs:
            return .version(version: 3)
        }
    }
}

private struct FolderOwnershipProbe {
    weak var server: FolderServer?
    weak var session: SFTPSession?
}

private final class FolderProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [SFTPClient.Progress] = []
    var events: [SFTPClient.Progress] { lock.withLock { stored } }
    func append(_ event: SFTPClient.Progress) { lock.withLock { stored.append(event) } }
}
