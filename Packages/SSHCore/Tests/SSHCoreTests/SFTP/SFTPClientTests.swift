import Crypto
import Foundation
@testable import SSHCore
import XCTest

final class SFTPClientTests: XCTestCase {
    func testStagedDownloadPreservesDestinationUntilPublication() async throws {
        let (sftp, session, writer, destination, temporary) = try makeResumableDownloadFixture()
        let original = Data("original".utf8)
        try original.write(to: destination)
        endWithTest(session)
        let task = Task {
            try await sftp.stageResumableDownload(
                remotePath: "/remote/source.bin", temporaryLocalURL: temporary,
                resumeOffset: 3, resumeFingerprint: SFTPResumeFingerprint(size: 4, modifiedTime: 100)
            )
        }
        try await answerOpen(session, writer: writer, fstat: .init(size: 4, mtime: 100))
        guard case .read(let readID, _, let offset, _) = try await writer.nextPacket() else {
            return XCTFail("Expected READ")
        }
        XCTAssertEqual(offset, 3)
        await session.receive(.data(requestID: readID, data: Data([3])))
        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
        let staged = try await task.value
        XCTAssertEqual(staged.sha256, "054edec1d0211f624fed0cbca9d4f9400b0e491c43742af2c5b0abebf0c990d8")
        XCTAssertEqual(staged.resumedOffset, 3)
        XCTAssertEqual(try Data(contentsOf: destination), original)
        try SFTPClient.publishStagedDownload(temporaryLocalURL: temporary, localURL: destination, overwrite: true)
        XCTAssertEqual(try Data(contentsOf: destination), Data([0, 1, 2, 3]))
    }

    func testStagedPublicationPreservesLateDestinationWithoutOverwrite() async throws {
        let (_, _, _, destination, temporary) = try makeResumableDownloadFixture()
        let original = Data("late arrival".utf8)
        try original.write(to: destination)
        XCTAssertThrowsError(try SFTPClient.publishStagedDownload(
            temporaryLocalURL: temporary, localURL: destination, overwrite: false
        ))
        XCTAssertEqual(try Data(contentsOf: destination), original)
        XCTAssertEqual(try Data(contentsOf: temporary), Data([0, 1, 2]))
    }

    func testStagedDownloadReportsRestartAfterFingerprintChange() async throws {
        let (sftp, session, writer, _, temporary) = try makeResumableDownloadFixture()
        endWithTest(session)
        let task = Task {
            try await sftp.stageResumableDownload(
                remotePath: "/remote/source.bin", temporaryLocalURL: temporary,
                resumeOffset: 3, resumeFingerprint: SFTPResumeFingerprint(size: 4, modifiedTime: 100)
            )
        }
        try await answerOpen(session, writer: writer, fstat: .init(size: 1, mtime: 200))
        guard case .read(let readID, _, let offset, _) = try await writer.nextPacket() else {
            return XCTFail("Expected READ")
        }
        XCTAssertEqual(offset, 0)
        await session.receive(.data(requestID: readID, data: Data([9])))
        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
        let staged = try await task.value
        XCTAssertEqual(staged.resumedOffset, 0)
        XCTAssertEqual(try Data(contentsOf: temporary), Data([9]))
    }

    func testStagedPublicationInstallsNewDestinationWithoutOverwrite() async throws {
        let (_, _, _, destination, temporary) = try makeResumableDownloadFixture()
        try SFTPClient.publishStagedDownload(temporaryLocalURL: temporary, localURL: destination, overwrite: false)
        XCTAssertEqual(try Data(contentsOf: destination), Data([0, 1, 2]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    }

    func testFailedStagedPublicationPreservesDestination() async throws {
        let (_, _, _, destination, temporary) = try makeResumableDownloadFixture()
        let original = Data("original".utf8)
        try original.write(to: destination)
        try FileManager.default.removeItem(at: temporary)
        XCTAssertThrowsError(try SFTPClient.publishStagedDownload(
            temporaryLocalURL: temporary, localURL: destination, overwrite: true
        ))
        XCTAssertEqual(try Data(contentsOf: destination), original)
    }

    func testFailedResumablePromotionPreservesExistingDestination() async throws {
        let (sftp, session, writer, destination, temporary) = try makeResumableDownloadFixture()
        let original = Data("original".utf8)
        try original.write(to: destination)

        endWithTest(session)
        let task = Task {
            try await sftp.stageAndPublish(
                remotePath: "/remote/source.bin", localURL: destination,
                temporaryLocalURL: temporary, resumeOffset: 0
            )
        }
        try await answerOpen(session, writer: writer, fstat: .init(size: 1))
        guard case .read(let readID, _, _, _) = try await writer.nextPacket() else {
            return XCTFail("Expected READ")
        }
        await session.receive(.data(requestID: readID, data: Data([1])))
        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        try FileManager.default.removeItem(at: temporary)
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
        do {
            _ = try await task.value
            XCTFail("Expected promotion failure")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: destination), original)
    }

    func testUploadPipelinesWritesAndReportsProgress() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)
        let chunkSize = 32 * 1024
        let source = try makePayload(size: 3 * chunkSize)
        let sourceData = try Data(contentsOf: source)
        let progress = ProgressRecorder()

        endWithTest(session)
        let task = Task {
            try await sftp.upload(
                localURL: source,
                remotePath: "/remote/file.bin",
                chunkSize: chunkSize,
                inFlightWindow: 2
            ) { event in
                progress.append(event)
            }
        }

        let open = try await writer.nextPacket()
        guard case .open(let openID, let path, _, _) = open else {
            return XCTFail("Expected OPEN")
        }
        XCTAssertTrue(path.hasPrefix("/remote/.termex-tmp-"))
        await session.receive(.handle(requestID: openID, handle: Data([7])))

        var inFlight: [UInt64: UInt32] = [:]
        for _ in 0..<2 {
            guard case .write(let id, _, let offset, let bytes) = try await writer.nextPacket() else {
                return XCTFail("Expected two pipelined WRITEs")
            }
            XCTAssertNil(inFlight.updateValue(id, forKey: offset), "Duplicate write offset")
            XCTAssertEqual(bytes, Data(sourceData.dropFirst(Int(clamping: offset)).prefix(chunkSize)))
        }
        XCTAssertEqual(inFlight.keys.sorted(), [0, UInt64(chunkSize)])
        for id in inFlight.values {
            await session.receive(.status(requestID: id, code: .ok, message: "", language: ""))
        }

        let thirdWrite = try await writer.nextPacket()
        guard case .write(let thirdID, _, let thirdOffset, let lastBytes) = thirdWrite else {
            return XCTFail("Expected third WRITE")
        }
        XCTAssertEqual(thirdOffset, UInt64(2 * chunkSize))
        XCTAssertEqual(lastBytes, Data(sourceData.suffix(chunkSize)))
        await session.receive(.status(requestID: thirdID, code: .ok, message: "", language: ""))

        let close = try await writer.nextPacket()
        guard case .close(let closeID, _) = close else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        guard case .lstat(let lstatID, "/remote/file.bin") = try await writer.nextPacket() else {
            return XCTFail("Expected LSTAT of the target")
        }
        await session.receive(.status(requestID: lstatID, code: .noSuchFile, message: "", language: ""))

        let rename = try await writer.nextPacket()
        guard case .rename(let renameID, let oldPath, let newPath) = rename else {
            return XCTFail("Expected RENAME")
        }
        XCTAssertTrue(oldPath.hasPrefix("/remote/.termex-tmp-"))
        XCTAssertEqual(newPath, "/remote/file.bin")
        await session.receive(.status(requestID: renameID, code: .ok, message: "", language: ""))

        let hash = try await task.value
        XCTAssertEqual(hash, SHA256.hash(data: sourceData).hexString)
        let events = progress.events
        let transferred = events.map(\.bytesTransferred)
        let totals = events.map(\.bytesTotal)
        XCTAssertEqual(transferred, [32 * 1024, 64 * 1024, 96 * 1024])
        XCTAssertEqual(totals, [96 * 1024, 96 * 1024, 96 * 1024])
    }

    func testCancelledUploadClosesHandleAndRemovesRemoteTemp() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)
        let source = try makePayload(size: 64 * 1024)

        endWithTest(session)
        let task = Task {
            try await sftp.upload(
                localURL: source,
                remotePath: "/remote/cancel.bin",
                chunkSize: 32 * 1024,
                inFlightWindow: 1
            )
        }

        let open = try await writer.nextPacket()
        guard case .open(let openID, _, _, _) = open else {
            return XCTFail("Expected OPEN")
        }
        await session.receive(.handle(requestID: openID, handle: Data([9])))

        let write = try await writer.nextPacket()
        guard case .write = write else {
            return XCTFail("Expected WRITE")
        }

        task.cancel()

        let close = try await writer.nextPacket()
        guard case .close(let closeID, let handle) = close else {
            return XCTFail("Expected cleanup CLOSE")
        }
        XCTAssertEqual(handle, Data([9]))
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        let remove = try await writer.nextPacket()
        guard case .remove(let removeID, let tmpPath) = remove else {
            return XCTFail("Expected cleanup REMOVE")
        }
        XCTAssertTrue(tmpPath.hasPrefix("/remote/.termex-tmp-"))
        await session.receive(.status(requestID: removeID, code: .ok, message: "", language: ""))

        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // expected
        }

        let sawRename = await writer.didSeeRename()
        XCTAssertFalse(sawRename)
    }

    /// The server may have created the file although its reply came too late.
    func testUploadCancelledWhileOpeningRemovesTheTemporaryFile() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)
        let source = try makePayload(size: 4)

        for save in [false, true] {
            endWithTest(session)
        let task = Task {
                if save {
                    _ = try await sftp.writeFile(path: "/remote/new.txt", contents: Data([1]), replacing: false)
                } else {
                    _ = try await sftp.upload(localURL: source, remotePath: "/remote/new.txt")
                }
            }
            guard case .open(let openID, let opened, _, _) = try await writer.nextPacket() else {
                return XCTFail("Expected OPEN")
            }
            task.cancel()
            guard case .remove(let removeID, let removed) = try await writer.nextPacket() else {
                return XCTFail("Expected REMOVE of the temporary file")
            }
            XCTAssertEqual(removed, opened)
            await session.receive(.handle(requestID: openID, handle: Data([3])))
            guard case .close(let closeID, let handle) = try await writer.nextPacket() else {
                return XCTFail("Expected CLOSE of the late handle")
            }
            XCTAssertEqual(handle, Data([3]))
            await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
            await session.receive(.status(requestID: removeID, code: .ok, message: "", language: ""))
            do {
                try await task.value
                XCTFail("Expected cancellation")
            } catch is CancellationError {}
        }
    }

    func testCancelledDownloadClosesHandleAndRemovesLocalTemp() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)
        let directory = try makeScratchDirectory()
        let destination = directory.appendingPathComponent("download.bin")

        // Single-chunk window so exactly one READ is outstanding when we cancel.
        endWithTest(session)
        let task = Task {
            try await sftp.download(
                remotePath: "/remote/source.bin",
                localURL: destination,
                chunkSize: 64 * 1024
            )
        }

        let open = try await writer.nextPacket()
        guard case .open(let openID, let openPath, _, _) = open else {
            return XCTFail("Expected OPEN")
        }
        XCTAssertEqual(openPath, "/remote/source.bin")
        await session.receive(.handle(requestID: openID, handle: Data([10])))

        let fstat = try await writer.nextPacket()
        guard case .fstat(let fstatID, _) = fstat else {
            return XCTFail("Expected FSTAT")
        }
        await session.receive(.attrs(requestID: fstatID, attrs: .init(size: 64 * 1024)))

        let read = try await writer.nextPacket()
        guard case .read = read else {
            return XCTFail("Expected READ")
        }

        task.cancel()

        // The in-flight READ is abandoned on cancellation; cleanup still
        // issues a best-effort CLOSE of the handle.
        let close = try await writer.nextPacket()
        guard case .close(let closeID, let handle) = close else {
            return XCTFail("Expected cleanup CLOSE")
        }
        XCTAssertEqual(handle, Data([10]))
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // expected
        }

        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testResumableUploadStartsAtProvidedOffset() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)
        let source = try makePayload(size: 12)

        endWithTest(session)
        let task = Task {
            try await sftp.uploadResumable(
                localURL: source,
                remotePath: "/remote/file.bin",
                temporaryRemotePath: "/remote/.tmp-file.bin",
                resumeOffset: 5,
                chunkSize: 4
            )
        }

        guard case .open(let openID, let path, let flags, _) = try await writer.nextPacket() else {
            return XCTFail("Expected OPEN")
        }
        XCTAssertEqual(path, "/remote/.tmp-file.bin")
        XCTAssertFalse(flags.contains(.truncate))
        await session.receive(.handle(requestID: openID, handle: Data([1])))

        var writes: [(id: UInt32, offset: UInt64, data: Data)] = []
        for _ in 0..<2 {
            guard case .write(let id, _, let offset, let data) = try await writer.nextPacket() else {
                return XCTFail("Expected WRITE")
            }
            writes.append((id, offset, data))
        }

        XCTAssertEqual(Set(writes.map(\.offset)), [5, 9])
        XCTAssertEqual(writes.first { $0.offset == 5 }?.data, Data([5, 6, 7, 8]))
        XCTAssertEqual(writes.first { $0.offset == 9 }?.data, Data([9, 10, 11]))

        for write in writes {
            await session.receive(.status(requestID: write.id, code: .ok, message: "", language: ""))
        }

        while true {
            let packet = try await writer.nextPacket()
            switch packet {
            case .write(let id, _, _, _):
                await session.receive(.status(requestID: id, code: .ok, message: "", language: ""))
            case .close(let id, _):
                await session.receive(.status(requestID: id, code: .ok, message: "", language: ""))
            case .lstat(let id, _):
                await session.receive(.status(requestID: id, code: .noSuchFile, message: "", language: ""))
            case .rename(let id, let oldPath, let newPath):
                XCTAssertEqual(oldPath, "/remote/.tmp-file.bin")
                XCTAssertEqual(newPath, "/remote/file.bin")
                await session.receive(.status(requestID: id, code: .ok, message: "", language: ""))
                let hash = try await task.value
                XCTAssertEqual(hash, SHA256.hash(data: try Data(contentsOf: source)).hexString)
                return
            default:
                XCTFail("Unexpected packet \(packet)")
                return
            }
        }
    }

    func testResumableUploadBoundsWritesBehindAnUnacknowledgedOffset() async throws {
        let data = Data((0..<41).map(UInt8.init))
        let source = try makeScratchDirectory().appendingPathComponent("payload")
        try data.write(to: source)
        let chunkSize = 4
        let window = 4
        let resumeOffset: UInt64 = 4
        let offsets = stride(from: Int(resumeOffset), to: data.count, by: chunkSize).map(UInt64.init)

        for cancel in [false, true] {
            let writer = ManualSFTPWriter()
            let session = SFTPSession(writer: writer)
            endWithTest(session)
            let sftp = SFTPClient(session: session)
            let progress = ProgressRecorder()
            let pending = expectation(description: "later writes were acknowledged without advancing the resume offset")
            pending.expectedFulfillmentCount = window - 1
            let task = Task {
                try await sftp.uploadResumable(
                    localURL: source, remotePath: "/remote/file", temporaryRemotePath: "/remote/partial",
                    resumeOffset: resumeOffset, chunkSize: chunkSize, inFlightWindow: window, renameToFinal: false
                ) { event in
                    progress.append(event)
                    if event.bytesTransferred == resumeOffset {
                        pending.fulfill()
                    }
                }
            }
            guard case .open(let openID, "/remote/partial", _, _) = try await writer.nextPacket() else {
                return XCTFail("Expected OPEN of the partial upload")
            }
            await session.receive(.handle(requestID: openID, handle: Data([1])))

            var writes: [UInt64: UInt32] = [:]
            for _ in 0..<window {
                guard case .write(let id, _, let offset, let chunk) = try await writer.nextPacket() else {
                    return XCTFail("Expected a window of concurrent writes")
                }
                XCTAssertNil(writes.updateValue(id, forKey: offset))
                XCTAssertEqual(chunk, Data(data.dropFirst(Int(offset)).prefix(chunkSize)))
            }
            XCTAssertEqual(writes.keys.sorted(), Array(offsets.prefix(window)))
            let frontier = try XCTUnwrap(writes.removeValue(forKey: resumeOffset))
            for id in writes.values {
                await session.receive(.status(requestID: id, code: .ok, message: "", language: ""))
            }
            await fulfillment(of: [pending], timeout: 2)
            XCTAssertEqual(progress.events.map(\.bytesTransferred), Array(repeating: resumeOffset, count: window - 1))
            if let extra = try await writer.nextPacketIfAny() {
                task.cancel()
                return XCTFail("A writer crossed the unacknowledged window: \(extra)")
            }

            if cancel {
                task.cancel()
            } else {
                await session.receive(.status(requestID: frontier, code: .ok, message: "", language: ""))
                var remaining = Set(offsets.dropFirst(window))
                for _ in offsets.dropFirst(window) {
                    guard case .write(let id, _, let offset, let chunk) = try await writer.nextPacket() else {
                        return XCTFail("Expected remaining writes after acknowledging the frontier")
                    }
                    XCTAssertNotNil(remaining.remove(offset))
                    XCTAssertEqual(chunk, Data(data.dropFirst(Int(offset)).prefix(chunkSize)))
                    await session.receive(.status(requestID: id, code: .ok, message: "", language: ""))
                }
                XCTAssertTrue(remaining.isEmpty)
            }
            guard case .close(let closeID, Data([1])) = try await writer.nextPacket() else {
                return XCTFail("Expected CLOSE of the open upload handle")
            }
            await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

            let result = await task.result
            if cancel {
                XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
                XCTAssertEqual(progress.events.last?.bytesTransferred, resumeOffset)
            } else {
                XCTAssertEqual(try result.get(), SHA256.hash(data: data).hexString)
                XCTAssertEqual(progress.events.dropFirst(window - 1).first?.bytesTransferred, offsets[window])
                XCTAssertEqual(progress.events.last?.bytesTransferred, UInt64(data.count))
            }
        }
    }

    func testResumableDownloadReadsFromProvidedOffset() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)
        let directory = try makeScratchDirectory()
        let destination = directory.appendingPathComponent("download.bin")
        let temporary = directory.appendingPathComponent(".download.bin.tmp")
        try Data([0, 1, 2]).write(to: temporary)

        endWithTest(session)
        let task = Task {
            try await sftp.stageAndPublish(
                remotePath: "/remote/source.bin",
                localURL: destination,
                temporaryLocalURL: temporary,
                resumeOffset: 3,
                chunkSize: 4
            )
        }

        try await answerOpen(session, writer: writer, fstat: .init(size: 7))

        // size=7, resumeOffset=3 → the windowed reader requests exactly the
        // remaining 4 bytes in one READ and trusts the FSTAT size (no trailing
        // EOF probe, unlike the old serial loop).
        guard case .read(let readID, _, let offset, let length) = try await writer.nextPacket() else {
            return XCTFail("Expected READ")
        }
        XCTAssertEqual(offset, 3)
        XCTAssertEqual(length, 4)
        await session.receive(.data(requestID: readID, data: Data([3, 4, 5, 6])))

        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        let hash = try await task.value
        XCTAssertEqual(try Data(contentsOf: destination), Data([0, 1, 2, 3, 4, 5, 6]))
        XCTAssertEqual(hash, SHA256.hash(data: try Data(contentsOf: destination)).hexString)
    }

    /// The caller validated the offset with an earlier STAT; the remote file
    /// shrank and changed before OPEN. FSTAT of the opened handle must catch
    /// it, so the stale partial is truncated instead of appended to.
    func testResumableDownloadRestartsWhenOpenedFileDiffersFromFingerprint() async throws {
        let (sftp, session, writer, destination, temporary) = try makeResumableDownloadFixture()

        endWithTest(session)
        let task = Task {
            try await sftp.stageAndPublish(
                remotePath: "/remote/source.bin",
                localURL: destination,
                temporaryLocalURL: temporary,
                resumeOffset: 3,
                resumeFingerprint: SFTPResumeFingerprint(size: 7, modifiedTime: 100),
                chunkSize: 4
            )
        }
        try await answerOpen(session, writer: writer, fstat: .init(size: 2, mtime: 200))
        guard case .read(let readID, _, let offset, let length) = try await writer.nextPacket() else {
            return XCTFail("Expected READ")
        }
        XCTAssertEqual(offset, 0)
        XCTAssertEqual(length, 2)
        await session.receive(.data(requestID: readID, data: Data([8, 9])))
        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        _ = try await task.value
        XCTAssertEqual(try Data(contentsOf: destination), Data([8, 9]))
    }

    func testResumableDownloadRestartsWhenOpenedFileHasNoModificationTime() async throws {
        let (sftp, session, writer, destination, temporary) = try makeResumableDownloadFixture()

        endWithTest(session)
        let task = Task {
            try await sftp.stageAndPublish(
                remotePath: "/remote/source.bin",
                localURL: destination,
                temporaryLocalURL: temporary,
                resumeOffset: 3,
                resumeFingerprint: SFTPResumeFingerprint(size: 7, modifiedTime: 100),
                chunkSize: 8
            )
        }
        try await answerOpen(session, writer: writer, fstat: .init(size: 7))
        guard case .read(let readID, _, let offset, _) = try await writer.nextPacket() else {
            return XCTFail("Expected READ")
        }
        XCTAssertEqual(offset, 0)
        await session.receive(.data(requestID: readID, data: Data([1, 1, 1, 1, 1, 1, 1])))
        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
        _ = try await task.value
        XCTAssertEqual(try Data(contentsOf: destination), Data([1, 1, 1, 1, 1, 1, 1]))
    }

    func testResumableDownloadContinuesWhenOpenedFileMatchesFingerprint() async throws {
        let (sftp, session, writer, destination, temporary) = try makeResumableDownloadFixture()

        endWithTest(session)
        let task = Task {
            try await sftp.stageAndPublish(
                remotePath: "/remote/source.bin",
                localURL: destination,
                temporaryLocalURL: temporary,
                resumeOffset: 3,
                resumeFingerprint: SFTPResumeFingerprint(size: 7, modifiedTime: 100),
                chunkSize: 4
            )
        }
        try await answerOpen(session, writer: writer, fstat: .init(size: 7, mtime: 100))
        guard case .read(let readID, _, let offset, let length) = try await writer.nextPacket() else {
            return XCTFail("Expected READ")
        }
        XCTAssertEqual(offset, 3)
        XCTAssertEqual(length, 4)
        await session.receive(.data(requestID: readID, data: Data([3, 4, 5, 6])))
        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        _ = try await task.value
        XCTAssertEqual(try Data(contentsOf: destination), Data([0, 1, 2, 3, 4, 5, 6]))
    }

    /// The partial's tag describes the file whose bytes it holds: OPEN gets
    /// B (whatever an earlier STAT said), so B is reported before any byte is
    /// written. After B bytes are interrupted and the path rolls back to A,
    /// resuming with B's tag must restart from 0, and A is reported.
    func testResumableDownloadTagsOpenedFileAndRestartsAfterRollback() async throws {
        let (sftp, session, writer, destination, temporary) = try makeResumableDownloadFixture()
        let fileB = SFTPFileAttributes(size: 8, mtime: 200)
        let fileA = SFTPFileAttributes(size: 8, mtime: 100)
        let opened = OpenedLog()

        let first = Task {
            try await sftp.stageAndPublish(
                remotePath: "/remote/source.bin",
                localURL: destination,
                temporaryLocalURL: temporary,
                resumeOffset: 0,
                chunkSize: 4,
                inFlightWindow: 1,
                onOpened: { opened.append($0) }
            )
        }
        try await answerOpen(session, writer: writer, fstat: fileB)
        guard case .read(let readID, _, let offset, _) = try await writer.nextPacket() else {
            return XCTFail("Expected READ")
        }
        XCTAssertEqual(offset, 0)
        XCTAssertEqual(opened.values, [fileB], "B must be tagged before any byte is written")
        await session.receive(.data(requestID: readID, data: Data([2, 2, 2, 2])))
        guard case .read(let failedReadID, _, _, _) = try await writer.nextPacket() else {
            return XCTFail("Expected second READ")
        }
        await session.receive(.status(requestID: failedReadID, code: .failure, message: "drop", language: ""))
        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected cleanup CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
        do {
            _ = try await first.value
            XCTFail("Expected the interrupted download to throw")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: temporary), Data([2, 2, 2, 2]))

        let second = Task {
            try await sftp.stageAndPublish(
                remotePath: "/remote/source.bin",
                localURL: destination,
                temporaryLocalURL: temporary,
                resumeOffset: 4,
                resumeFingerprint: SFTPResumeFingerprint(size: 8, modifiedTime: 200),
                chunkSize: 8,
                onOpened: { opened.append($0) }
            )
        }
        try await answerOpen(session, writer: writer, fstat: fileA)
        guard case .read(let readA, _, let offsetA, _) = try await writer.nextPacket() else {
            return XCTFail("Expected READ")
        }
        XCTAssertEqual(offsetA, 0, "appended A bytes to a B prefix")
        XCTAssertEqual(opened.values, [fileB, fileA])
        await session.receive(.data(requestID: readA, data: Data([1, 1, 1, 1, 1, 1, 1, 1])))
        guard case .close(let closeA, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeA, code: .ok, message: "", language: ""))
        _ = try await second.value
        XCTAssertEqual(try Data(contentsOf: destination), Data([1, 1, 1, 1, 1, 1, 1, 1]))
    }

    /// An earlier STAT saw 4 MiB; the path was replaced by 8 MiB before OPEN
    /// and FSTAT gives no size. Every byte up to EOF must arrive.
    func testResumableDownloadWithoutOpenedSizeReadsToEOF() async throws {
        let (sftp, session, writer, destination, temporary) = try makeResumableDownloadFixture()
        let mebibytes4 = 4 * 1024 * 1024
        let opened = OpenedLog()
        let attributes = SFTPFileAttributes(mtime: 300)

        endWithTest(session)
        let task = Task {
            try await sftp.stageAndPublish(
                remotePath: "/remote/source.bin",
                localURL: destination,
                temporaryLocalURL: temporary,
                resumeOffset: 0,
                chunkSize: mebibytes4,
                onOpened: { opened.append($0) }
            )
        }
        try await answerOpen(session, writer: writer, fstat: attributes)
        for (index, byte) in [UInt8(7), UInt8(8)].enumerated() {
            guard case .read(let readID, _, let offset, _) = try await writer.nextPacket() else {
                return XCTFail("Expected READ \(index)")
            }
            XCTAssertEqual(offset, UInt64(index * mebibytes4))
            XCTAssertEqual(opened.values, [attributes])
            await session.receive(.data(requestID: readID, data: Data(repeating: byte, count: mebibytes4)))
        }
        guard case .read(let eofID, _, let eofOffset, _) = try await writer.nextPacket() else {
            return XCTFail("Expected READ up to EOF")
        }
        XCTAssertEqual(eofOffset, UInt64(2 * mebibytes4))
        await session.receive(.status(requestID: eofID, code: .eof, message: "", language: ""))
        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        _ = try await task.value
        let downloaded = try Data(contentsOf: destination)
        XCTAssertEqual(downloaded.count, 2 * mebibytes4)
        XCTAssertEqual(downloaded.prefix(mebibytes4), Data(repeating: 7, count: mebibytes4))
        XCTAssertEqual(downloaded.suffix(mebibytes4), Data(repeating: 8, count: mebibytes4))
        XCTAssertEqual(opened.values, [attributes])
    }

    /// A partial longer than the opened file (left by an older build, or
    /// damaged) cannot be a prefix of it, even when the tag matches.
    func testResumableDownloadRestartsWhenPartialIsLongerThanOpenedFile() async throws {
        let (sftp, session, writer, destination, temporary) = try makeResumableDownloadFixture()

        endWithTest(session)
        let task = Task {
            try await sftp.stageAndPublish(
                remotePath: "/remote/source.bin",
                localURL: destination,
                temporaryLocalURL: temporary,
                resumeOffset: 3,
                resumeFingerprint: SFTPResumeFingerprint(size: 2, modifiedTime: 100),
                chunkSize: 4
            )
        }
        try await answerOpen(session, writer: writer, fstat: .init(size: 2, mtime: 100))
        guard case .read(let readID, _, let offset, let length) = try await writer.nextPacket() else {
            return XCTFail("Expected READ from 0")
        }
        XCTAssertEqual(offset, 0)
        XCTAssertEqual(length, 2)
        await session.receive(.data(requestID: readID, data: Data([5, 6])))
        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
        _ = try await task.value
        XCTAssertEqual(try Data(contentsOf: destination), Data([5, 6]))
    }

    /// The opened file shrank mid-transfer: EOF before its FSTAT size must
    /// fail the download, not install a truncated copy.
    func testResumableDownloadFailsWhenOpenedFileEndsEarly() async throws {
        let (sftp, session, writer, destination, temporary) = try makeResumableDownloadFixture()

        endWithTest(session)
        let task = Task {
            try await sftp.stageAndPublish(
                remotePath: "/remote/source.bin",
                localURL: destination,
                temporaryLocalURL: temporary,
                resumeOffset: 0,
                chunkSize: 4,
                inFlightWindow: 1
            )
        }
        try await answerOpen(session, writer: writer, fstat: .init(size: 8, mtime: 100))
        guard case .read(let firstID, _, _, _) = try await writer.nextPacket() else {
            return XCTFail("Expected READ")
        }
        await session.receive(.data(requestID: firstID, data: Data([1, 2, 3, 4])))
        guard case .read(let eofID, _, _, _) = try await writer.nextPacket() else {
            return XCTFail("Expected second READ")
        }
        await session.receive(.status(requestID: eofID, code: .eof, message: "", language: ""))
        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
        do {
            _ = try await task.value
            XCTFail("A truncated copy was installed")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    /// A stalled SFTP subsystem must not hold a cancelled transfer forever:
    /// the cleanup CLOSE is sent, but waiting for its reply is bounded.
    func testCancelledDownloadDoesNotWaitForUnansweredClose() async throws {
        let (baseClient, session, writer, destination, temporary) = try makeResumableDownloadFixture()
        var sftp = baseClient
        sftp.cleanupTimeoutNanoseconds = 200_000_000

        endWithTest(session)
        let task = Task {
            try await sftp.stageAndPublish(
                remotePath: "/remote/source.bin",
                localURL: destination,
                temporaryLocalURL: temporary,
                resumeOffset: 0,
                chunkSize: 64 * 1024
            )
        }
        try await answerOpen(session, writer: writer, fstat: .init(size: 64 * 1024))
        guard case .read = try await writer.nextPacket() else {
            return XCTFail("Expected READ")
        }
        task.cancel()
        guard case .close = try await writer.nextPacket() else {
            return XCTFail("Expected cleanup CLOSE")
        }
        // Never answer the CLOSE. The wait has its own end, or a regression would hold the whole run.
        let ended = expectation(description: "the cancelled download ends without the reply")
        Task {
            if case .success = await task.result { XCTFail("Expected the cancelled download to throw") }
            ended.fulfill()
        }
        await fulfillment(of: [ended], timeout: 2)
    }

    private func makeResumableDownloadFixture() throws -> (SFTPClient, SFTPSession, ManualSFTPWriter, URL, URL) {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let directory = try makeScratchDirectory()
        let temporary = directory.appendingPathComponent(".download.bin.tmp")
        try Data([0, 1, 2]).write(to: temporary)
        return (SFTPClient(session: session), session, writer, directory.appendingPathComponent("download.bin"), temporary)
    }

    private func answerOpen(_ session: SFTPSession, writer: ManualSFTPWriter, fstat attrs: SFTPFileAttributes) async throws {
        // Throw rather than return, so a wrong sequence ends the test instead
        // of leaving it waiting for a packet that never comes.
        let open = try await writer.nextPacket()
        guard case .open(let openID, _, _, _) = open else {
            XCTFail("Expected OPEN, got \(open)")
            throw CancellationError()
        }
        await session.receive(.handle(requestID: openID, handle: Data([4])))
        let fstat = try await writer.nextPacket()
        guard case .fstat(let fstatID, _) = fstat else {
            XCTFail("Expected FSTAT of the opened file, got \(fstat)")
            throw CancellationError()
        }
        await session.receive(.attrs(requestID: fstatID, attrs: attrs))
    }

    func testDownloadFromOffsetZeroReplacesStaleTemporaryFile() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)
        let directory = try makeScratchDirectory()
        let destination = directory.appendingPathComponent("download.bin")
        let temporary = directory.appendingPathComponent(".download.bin.tmp")
        // Partial bytes left behind by a cancelled earlier attempt.
        try Data([9, 9, 9]).write(to: temporary)

        endWithTest(session)
        let task = Task {
            try await sftp.stageAndPublish(
                remotePath: "/remote/source.bin",
                localURL: destination,
                temporaryLocalURL: temporary,
                resumeOffset: 0,
                chunkSize: 4
            )
        }

        try await answerOpen(session, writer: writer, fstat: .init(size: 4))
        guard case .read(let readID, _, let offset, _) = try await writer.nextPacket() else {
            return XCTFail("Expected READ")
        }
        XCTAssertEqual(offset, 0)
        await session.receive(.data(requestID: readID, data: Data([0, 1, 2, 3])))
        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        _ = try await task.value
        XCTAssertEqual(try Data(contentsOf: destination), Data([0, 1, 2, 3]))
    }

    func testDownloadRestartsFromZeroWhenTemporaryFileIsShorterThanResumeOffset() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)
        let directory = try makeScratchDirectory()
        let destination = directory.appendingPathComponent("download.bin")
        // No temporary file exists, but the caller asks to resume at offset 4.
        let temporary = directory.appendingPathComponent(".download.bin.tmp")

        endWithTest(session)
        let task = Task {
            try await sftp.stageAndPublish(
                remotePath: "/remote/source.bin",
                localURL: destination,
                temporaryLocalURL: temporary,
                resumeOffset: 4,
                chunkSize: 4
            )
        }

        try await answerOpen(session, writer: writer, fstat: .init(size: 4))
        guard case .read(let readID, _, let offset, _) = try await writer.nextPacket() else {
            return XCTFail("Expected READ")
        }
        XCTAssertEqual(offset, 0)
        await session.receive(.data(requestID: readID, data: Data([0, 1, 2, 3])))
        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        _ = try await task.value
        XCTAssertEqual(try Data(contentsOf: destination), Data([0, 1, 2, 3]))
    }

    func testListDirectoryDropsServerNamesThatCouldEscapeLocalFolder() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)

        endWithTest(session)
        let task = Task { try await sftp.listDirectory("/remote") }

        guard case .realpath(let realpathID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected REALPATH")
        }
        await session.receive(.name(requestID: realpathID, items: [
            SFTPNameItem(filename: "/remote", longname: "", attrs: .empty)
        ]))
        guard case .opendir(let opendirID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected OPENDIR")
        }
        await session.receive(.handle(requestID: opendirID, handle: Data([9])))
        guard case .readdir(let readdirID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected READDIR")
        }
        let names = [
            ".", "..", "", "../../Library/x", "a/b", "nul\u{0}name",
            "..\u{0}\u{301}x", "../\u{301}x", "a/\u{301}b", "ok.txt", "..hidden"
        ]
        await session.receive(.name(requestID: readdirID, items: names.map {
            SFTPNameItem(filename: $0, longname: $0, attrs: .empty)
        }))
        guard case .readdir(let eofID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected second READDIR")
        }
        await session.receive(.status(requestID: eofID, code: .eof, message: "", language: ""))
        guard case .close(let closeID, _) = try await writer.nextPacket() else {
            return XCTFail("Expected CLOSE")
        }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        let entries = try await task.value
        XCTAssertEqual(Set(entries.map(\.filename)), ["ok.txt", "..hidden"])
    }

    // MARK: Early EOF and local-open failures

    private func makeScratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testDownloadFailsOnEarlyEOFAndKeepsExistingDestination() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)
        let directory = try makeScratchDirectory()
        let destination = directory.appendingPathComponent("download.bin")
        try Data("OLD".utf8).write(to: destination)

        endWithTest(session)
        let task = Task {
            try await sftp.download(remotePath: "/remote/source.bin", localURL: destination, chunkSize: 4, inFlightWindow: 1)
        }
        try await answerOpen(session, writer: writer, fstat: .init(size: 8))
        guard case .read(let firstID, _, _, _) = try await writer.nextPacket() else { return XCTFail("Expected READ") }
        await session.receive(.data(requestID: firstID, data: Data([1, 2, 3, 4])))
        guard case .read(let eofID, _, _, _) = try await writer.nextPacket() else { return XCTFail("Expected READ") }
        await session.receive(.status(requestID: eofID, code: .eof, message: "", language: ""))
        guard case .close(let closeID, _) = try await writer.nextPacket() else { return XCTFail("Expected CLOSE") }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        do {
            _ = try await task.value
            XCTFail("A truncated download was reported as success")
        } catch {
            XCTAssertEqual(error as? SFTPError, .unexpectedEndOfFile(expected: 8, received: 4))
        }
        XCTAssertEqual(try Data(contentsOf: destination), Data("OLD".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["download.bin"])
    }

    func testResumableDownloadEarlyEOFKeepsPartialAndPublishesNothing() async throws {
        let (sftp, session, writer, destination, temporary) = try makeResumableDownloadFixture()
        endWithTest(session)
        let task = Task {
            try await sftp.stageAndPublish(
                remotePath: "/remote/source.bin",
                localURL: destination,
                temporaryLocalURL: temporary,
                resumeOffset: 0,
                chunkSize: 4,
                inFlightWindow: 1
            )
        }
        try await answerOpen(session, writer: writer, fstat: .init(size: 8, mtime: 100))
        guard case .read(let firstID, _, _, _) = try await writer.nextPacket() else { return XCTFail("Expected READ") }
        await session.receive(.data(requestID: firstID, data: Data([1, 2, 3, 4])))
        guard case .read(let eofID, _, _, _) = try await writer.nextPacket() else { return XCTFail("Expected READ") }
        await session.receive(.status(requestID: eofID, code: .eof, message: "", language: ""))
        guard case .close(let closeID, _) = try await writer.nextPacket() else { return XCTFail("Expected CLOSE") }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))

        do {
            _ = try await task.value
            XCTFail("A truncated download was reported as success")
        } catch {
            XCTAssertEqual(error as? SFTPError, .unexpectedEndOfFile(expected: 8, received: 4))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try Data(contentsOf: temporary), Data([1, 2, 3, 4]))
    }

    func testDownloadLocalOpenFailureNeverOpensRemoteHandle() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)
        let directory = try makeScratchDirectory()
        // The parent folder does not exist, so the temp file cannot be opened.
        let destination = directory.appendingPathComponent("missing", isDirectory: true).appendingPathComponent("x.bin")

        do {
            _ = try await sftp.download(remotePath: "/remote/source.bin", localURL: destination)
            XCTFail("Expected local open failure")
        } catch {}
        let queued = await writer.queuedPacketCount()
        XCTAssertEqual(queued, 0, "No remote handle may be opened (or leaked) when the local open fails")
    }

    func testUploadLocalOpenFailureNeverOpensRemoteHandle() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)
        let missing = try makeScratchDirectory().appendingPathComponent("absent.bin")

        do {
            _ = try await sftp.upload(localURL: missing, remotePath: "/remote/x.bin")
            XCTFail("Expected local open failure")
        } catch {}
        do {
            _ = try await sftp.uploadResumable(
                localURL: missing, remotePath: "/remote/x.bin", temporaryRemotePath: "/remote/.x.part", resumeOffset: 0
            )
            XCTFail("Expected local open failure")
        } catch {}
        let queued = await writer.queuedPacketCount()
        XCTAssertEqual(queued, 0)
    }

    func testStageDownloadLocalOpenFailureNeverOpensRemoteHandle() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)
        // A file stands where the destination folder should be.
        let blocker = try makeScratchDirectory().appendingPathComponent("blocker")
        try Data([1]).write(to: blocker)
        let temporary = blocker.appendingPathComponent("p.part")
        do {
            _ = try await sftp.stageResumableDownload(
                remotePath: "/remote/source.bin", temporaryLocalURL: temporary, resumeOffset: 0
            )
            XCTFail("Expected local open failure")
        } catch {}
        let queued = await writer.queuedPacketCount()
        XCTAssertEqual(queued, 0)
    }

    func testStageDownloadCreatesMissingDestinationFolder() async throws {
        let folder = try makeScratchDirectory().appendingPathComponent("Downloads", isDirectory: true)
        let sftp = SFTPClient(session: SFTPSession(writer: DisconnectedSFTPWriter()))
        do {
            _ = try await sftp.stageResumableDownload(
                remotePath: "/remote/source.bin",
                temporaryLocalURL: folder.appendingPathComponent("p.part"),
                resumeOffset: 0
            )
            XCTFail("Expected failure")
        } catch {
            // It got as far as asking the server, so the local side was ready.
            XCTAssertEqual(error as? SFTPError, .noConnection)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    /// The connection drops while FSTAT is pending. Nothing is known about the
    /// opened file, so the partial must stay as it was for the next attempt.
    func testConnectionLossDuringFSTATKeepsPartial() async throws {
        let (sftp, session, writer, _, temporary) = try makeResumableDownloadFixture()
        let opened = OpenedLog()
        endWithTest(session)
        let task = Task {
            try await sftp.stageResumableDownload(
                remotePath: "/remote/source.bin", temporaryLocalURL: temporary,
                resumeOffset: 3, resumeFingerprint: SFTPResumeFingerprint(size: 7, modifiedTime: 100),
                onOpened: { opened.append($0) }
            )
        }
        guard case .open(let openID, _, _, _) = try await writer.nextPacket() else { return XCTFail("Expected OPEN") }
        await session.receive(.handle(requestID: openID, handle: Data([4])))
        guard case .fstat = try await writer.nextPacket() else { return XCTFail("Expected FSTAT") }
        await session.fail(SFTPError.channelClosed)
        guard case .close(let closeID, _) = try await writer.nextPacket() else { return XCTFail("Expected CLOSE") }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
        do {
            _ = try await task.value
            XCTFail("Expected the lost connection to surface")
        } catch {
            XCTAssertEqual(error as? SFTPError, .channelClosed)
        }
        XCTAssertEqual(try Data(contentsOf: temporary), Data([0, 1, 2]))
        XCTAssertTrue(opened.values.isEmpty)
    }

    /// Files under /proc report a size of 0 although they have contents.
    func testDownloadReadsFileThatReportsSizeZero() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)
        let destination = try makeScratchDirectory().appendingPathComponent("version")

        endWithTest(session)
        let task = Task { try await sftp.download(remotePath: "/proc/version", localURL: destination) }
        try await answerOpen(session, writer: writer, fstat: .init(size: 0))
        guard case .read(let readID, _, 0, _) = try await writer.nextPacket() else {
            return XCTFail("Expected READ despite the reported size")
        }
        await session.receive(.data(requestID: readID, data: Data([1, 2, 3])))
        guard case .read(let eofID, _, 3, _) = try await writer.nextPacket() else {
            return XCTFail("Expected READ up to EOF")
        }
        await session.receive(.status(requestID: eofID, code: .eof, message: "", language: ""))
        guard case .close(let closeID, _) = try await writer.nextPacket() else { return XCTFail("Expected CLOSE") }
        await session.receive(.status(requestID: closeID, code: .ok, message: "", language: ""))
        _ = try await task.value
        XCTAssertEqual(try Data(contentsOf: destination), Data([1, 2, 3]))
    }

    func testStageDownloadRemoteOpenFailureRemovesNewlyCreatedPartial() async throws {
        let writer = ManualSFTPWriter()
        let session = SFTPSession(writer: writer)
        let sftp = SFTPClient(session: session)
        let temporary = try makeScratchDirectory().appendingPathComponent("p.part")
        endWithTest(session)
        let task = Task {
            try await sftp.stageResumableDownload(
                remotePath: "/remote/source.bin", temporaryLocalURL: temporary, resumeOffset: 0
            )
        }
        guard case .open(let openID, _, _, _) = try await writer.nextPacket() else { return XCTFail("Expected OPEN") }
        await session.receive(.status(requestID: openID, code: .noSuchFile, message: "", language: ""))
        do {
            _ = try await task.value
            XCTFail("Expected failure")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    }

    private func makePayload(size: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-sftp-test-\(UUID().uuidString).bin")
        let bytes = Data((0..<size).map { index in
            UInt8(truncatingIfNeeded: index ^ (index >> 8) ^ (index >> 16) ^ (index >> 24))
        })
        try bytes.write(to: url)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }
}

private actor ManualSFTPWriter: SFTPWriter {
    private let queue = SFTPPacketQueue()
    private(set) var sawRename = false

    func write(_ packet: SFTPPacket) async throws {
        if case .rename = packet {
            sawRename = true
        }
        await queue.append(packet)
    }

    func nextPacket() async throws -> SFTPPacket {
        try await queue.next()
    }

    func nextPacketIfAny() async throws -> SFTPPacket? {
        try await queue.nextIfAny(within: 0.1)
    }

    func didSeeRename() -> Bool {
        sawRename
    }

    func queuedPacketCount() async -> Int {
        await queue.count
    }
}

private struct DisconnectedSFTPWriter: SFTPWriter {
    func write(_ packet: SFTPPacket) async throws { throw SFTPError.noConnection }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedEvents: [SFTPClient.Progress] = []

    var events: [SFTPClient.Progress] {
        lock.lock()
        defer { lock.unlock() }
        return recordedEvents
    }

    func append(_ event: SFTPClient.Progress) {
        lock.lock()
        recordedEvents.append(event)
        lock.unlock()
    }
}

private extension SFTPClient {
    /// The two steps of the transfer engine, without the check in between.
    func stageAndPublish(
        remotePath: String,
        localURL: URL,
        temporaryLocalURL: URL,
        resumeOffset: UInt64,
        resumeFingerprint: SFTPResumeFingerprint? = nil,
        chunkSize: Int = SFTPClient.defaultChunkSize,
        inFlightWindow: Int = SFTPClient.defaultInFlightWindow,
        onOpened: (SFTPFileAttributes) -> Void = { _ in }
    ) async throws -> String {
        let staged = try await stageResumableDownload(
            remotePath: remotePath,
            temporaryLocalURL: temporaryLocalURL,
            resumeOffset: resumeOffset,
            resumeFingerprint: resumeFingerprint,
            chunkSize: chunkSize,
            inFlightWindow: inFlightWindow,
            onOpened: onOpened
        )
        try Task.checkCancellation()
        try Self.publishStagedDownload(temporaryLocalURL: temporaryLocalURL, localURL: localURL, overwrite: true)
        return staged.sha256
    }
}

private extension Digest {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

private final class OpenedLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [SFTPFileAttributes] = []
    var values: [SFTPFileAttributes] { lock.withLock { stored } }
    func append(_ attrs: SFTPFileAttributes) { lock.withLock { stored.append(attrs) } }
}
