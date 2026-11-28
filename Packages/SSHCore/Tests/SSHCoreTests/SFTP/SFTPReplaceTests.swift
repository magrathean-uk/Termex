import Foundation
import NIOCore
@testable import SSHCore
import XCTest

/// #29: overwrite and editor save must succeed when the target exists.
final class SFTPReplaceTests: XCTestCase {
    private static let posixRename = "posix-rename@openssh.com"

    func testVersionPacketDecodesAdvertisedExtensions() throws {
        var buffer = ByteBufferAllocator().buffer(capacity: 64)
        buffer.writeInteger(UInt8(2))
        buffer.writeInteger(UInt32(3))
        SFTPPacket.writeString(Self.posixRename, into: &buffer)
        SFTPPacket.writeString("1", into: &buffer)
        SFTPPacket.writeString("hardlink@openssh.com", into: &buffer)
        SFTPPacket.writeString("1", into: &buffer)

        let packet = try SFTPPacket.decode(typeAndPayload: &buffer)
        guard case .version(let version, let extensions) = packet else {
            return XCTFail("Expected VERSION")
        }
        XCTAssertEqual(version, 3)
        XCTAssertEqual(extensions, [Self.posixRename: "1", "hardlink@openssh.com": "1"])
    }

    func testExtendedRequestEncodesNameAndPayload() {
        var buffer = ByteBufferAllocator().buffer(capacity: 64)
        SFTPPacket.extended(requestID: 7, name: Self.posixRename, payload: Data([1, 2])).encode(into: &buffer)
        _ = buffer.readInteger(as: UInt32.self)
        XCTAssertEqual(buffer.readInteger(as: UInt8.self), 200)
        XCTAssertEqual(buffer.readInteger(as: UInt32.self), 7)
        XCTAssertEqual(try? SFTPPacket.readString(from: &buffer), Self.posixRename)
        XCTAssertEqual(buffer.readBytes(length: buffer.readableBytes), [1, 2])
    }

    func testReplaceUsesPosixRenameWhenServerAdvertisesIt() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [Self.posixRename: "1"])

        let done = Task { try await session.replace(oldPath: "/d/.tmp", newPath: "/d/file") }
        defer { done.cancel() }
        guard case .extended(let id, let name, let payload) = try await writer.nextPacket() else {
            return XCTFail("Expected posix-rename EXTENDED request")
        }
        XCTAssertEqual(name, Self.posixRename)
        var buffer = ByteBufferAllocator().buffer(capacity: payload.count)
        buffer.writeBytes(payload)
        XCTAssertEqual(try SFTPPacket.readString(from: &buffer), "/d/.tmp")
        XCTAssertEqual(try SFTPPacket.readString(from: &buffer), "/d/file")
        await session.receive(.status(requestID: id, code: .ok, message: "", language: ""))
        try await done.value
    }

    func testReplaceFallsBackToBackupSequenceWhenTargetExists() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [:])

        let done = Task { try await session.replace(oldPath: "/d/.tmp", newPath: "/d/file") }
        defer { done.cancel() }
        // 1. plain rename refused because the target exists
        guard case .rename(let r1, "/d/.tmp", "/d/file") = try await writer.nextPacket() else {
            return XCTFail("Expected plain RENAME first")
        }
        await session.receive(.status(requestID: r1, code: .failure, message: "exists", language: ""))
        // 2. target confirmed present
        guard case .lstat(let l1, "/d/file") = try await writer.nextPacket() else {
            return XCTFail("Expected LSTAT of target")
        }
        await session.receive(.attrs(requestID: l1, attrs: .init(size: 1, permissions: 0o100644)))
        // 3. original moved aside (never deleted up front)
        guard case .rename(let r2, "/d/file", let backup) = try await writer.nextPacket() else {
            return XCTFail("Expected target moved to backup")
        }
        await session.receive(.status(requestID: r2, code: .ok, message: "", language: ""))
        // 4. temp renamed into place
        guard case .rename(let r3, "/d/.tmp", "/d/file") = try await writer.nextPacket() else {
            return XCTFail("Expected temp renamed to target")
        }
        await session.receive(.status(requestID: r3, code: .ok, message: "", language: ""))
        // 5. backup removed
        guard case .remove(let rm, let removed) = try await writer.nextPacket() else {
            return XCTFail("Expected backup REMOVE")
        }
        XCTAssertEqual(removed, backup)
        await session.receive(.status(requestID: rm, code: .ok, message: "", language: ""))
        try await done.value
    }

    func testReplaceRestoresOriginalWhenFinalRenameFails() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [:])

        let task = Task { try await session.replace(oldPath: "/d/.tmp", newPath: "/d/file") }
        guard case .rename(let r1, _, _) = try await writer.nextPacket() else { return XCTFail("rename") }
        await session.receive(.status(requestID: r1, code: .failure, message: "exists", language: ""))
        guard case .lstat(let l1, _) = try await writer.nextPacket() else { return XCTFail("lstat") }
        await session.receive(.attrs(requestID: l1, attrs: .init(size: 1, permissions: 0o100644)))
        guard case .rename(let r2, "/d/file", let backup) = try await writer.nextPacket() else { return XCTFail("backup") }
        await session.receive(.status(requestID: r2, code: .ok, message: "", language: ""))
        guard case .rename(let r3, "/d/.tmp", "/d/file") = try await writer.nextPacket() else { return XCTFail("final") }
        await session.receive(.status(requestID: r3, code: .failure, message: "boom", language: ""))
        // original must be put back
        guard case .rename(let r4, let from, "/d/file") = try await writer.nextPacket() else {
            return XCTFail("Expected restore of original")
        }
        XCTAssertEqual(from, backup)
        await session.receive(.status(requestID: r4, code: .ok, message: "", language: ""))
        do {
            try await task.value
            XCTFail("Expected the final rename error to surface")
        } catch SFTPError.serverFailure(let message) {
            XCTAssertEqual(message, "boom")
        }
    }

    func testReplaceDoesNotTouchTargetWhenRenameFailsForOtherReason() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [:])

        let task = Task { try await session.replace(oldPath: "/d/.tmp", newPath: "/d/file") }
        guard case .rename(let r1, _, _) = try await writer.nextPacket() else { return XCTFail("rename") }
        await session.receive(.status(requestID: r1, code: .permissionDenied, message: "", language: ""))
        do {
            try await task.value
            XCTFail("Expected permission error")
        } catch SFTPError.permissionDenied {}
    }

    func testReplaceRethrowsWhenTargetIsMissing() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [:])

        let task = Task { try await session.replace(oldPath: "/d/.tmp", newPath: "/d/file") }
        guard case .rename(let r1, _, _) = try await writer.nextPacket() else { return XCTFail("rename") }
        await session.receive(.status(requestID: r1, code: .failure, message: "no dir", language: ""))
        guard case .lstat(let l1, "/d/file") = try await writer.nextPacket() else { return XCTFail("lstat") }
        await session.receive(.status(requestID: l1, code: .noSuchFile, message: "", language: ""))
        await XCTAssertThrowsServerFailure(task, message: "no dir")
        let extra = await writer.pendingCount
        XCTAssertEqual(extra, 0, "nothing may be moved when the target does not exist")
    }

    func testReplaceRethrowsUnlessTargetIsRegularFile() async throws {
        // A directory, or attributes without a file type, is never moved aside.
        // Only a regular file is moved aside: a directory, a symlink, permission
        // bits without a type, or no permissions at all all leave the target alone.
        let candidates = [
            SFTPFileAttributes(permissions: 0o040755),
            SFTPFileAttributes(permissions: 0o120777),
            SFTPFileAttributes(permissions: 0o755),
            SFTPFileAttributes(size: 1)
        ]
        for attrs in candidates {
            let writer = ReplaceWriter()
            let session = SFTPSession(writer: writer)
            try await initialize(session, writer: writer, extensions: [:])

            let task = Task { try await session.replace(oldPath: "/d/.tmp", newPath: "/d/dir") }
            guard case .rename(let r1, _, _) = try await writer.nextPacket() else { return XCTFail("rename") }
            await session.receive(.status(requestID: r1, code: .failure, message: "is dir", language: ""))
            guard case .lstat(let l1, _) = try await writer.nextPacket() else { return XCTFail("lstat") }
            await session.receive(.attrs(requestID: l1, attrs: attrs))
            if let moved = try? await writer.nextPacket(timeout: 300_000_000) {
                XCTFail("target \(String(describing: attrs.permissions)) must not be touched, got \(moved)")
                continue
            }
            await XCTAssertThrowsServerFailure(task, message: "is dir")
        }
    }

    func testReplaceFinishesSwapWhenCallerIsCancelledMidway() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [:])

        let task = Task { try await session.replace(oldPath: "/d/.tmp", newPath: "/d/file") }
        guard case .rename(let r1, _, _) = try await writer.nextPacket() else { return XCTFail("rename") }
        await session.receive(.status(requestID: r1, code: .failure, message: "exists", language: ""))
        guard case .lstat(let l1, _) = try await writer.nextPacket() else { return XCTFail("lstat") }
        await session.receive(.attrs(requestID: l1, attrs: .init(size: 1, permissions: 0o100644)))
        guard case .rename(let r2, "/d/file", let backup) = try await writer.nextPacket() else { return XCTFail("backup") }
        // The caller gives up while the original is being moved aside.
        task.cancel()
        await session.receive(.status(requestID: r2, code: .ok, message: "", language: ""))
        // The swap must still complete instead of stranding the original at `backup`.
        guard case .rename(let r3, "/d/.tmp", "/d/file") = try await writer.nextPacket() else {
            return XCTFail("Expected temp renamed to target despite cancellation")
        }
        await session.receive(.status(requestID: r3, code: .ok, message: "", language: ""))
        guard case .remove(let rm, backup) = try await writer.nextPacket() else { return XCTFail("remove backup") }
        await session.receive(.status(requestID: rm, code: .ok, message: "", language: ""))
        try await task.value
    }

    func testReplaceReportsBackupPathWhenRestoreFails() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [:])

        let task = Task { try await session.replace(oldPath: "/d/.tmp", newPath: "/d/file") }
        guard case .rename(let r1, _, _) = try await writer.nextPacket() else { return XCTFail("rename") }
        await session.receive(.status(requestID: r1, code: .failure, message: "exists", language: ""))
        guard case .lstat(let l1, _) = try await writer.nextPacket() else { return XCTFail("lstat") }
        await session.receive(.attrs(requestID: l1, attrs: .init(size: 1, permissions: 0o100644)))
        guard case .rename(let r2, _, let backup) = try await writer.nextPacket() else { return XCTFail("backup") }
        await session.receive(.status(requestID: r2, code: .ok, message: "", language: ""))
        guard case .rename(let r3, _, _) = try await writer.nextPacket() else { return XCTFail("final") }
        await session.receive(.status(requestID: r3, code: .failure, message: "boom", language: ""))
        guard case .rename(let r4, _, _) = try await writer.nextPacket() else { return XCTFail("restore") }
        await session.receive(.status(requestID: r4, code: .failure, message: "restore failed", language: ""))
        do {
            try await task.value
            XCTFail("Expected an error")
        } catch SFTPError.serverFailure(let message) {
            XCTAssertTrue(message.contains(backup), "error must say where the original is: \(message)")
        }
    }

    func testReplaceFallsBackWhenAdvertisedPosixRenameIsUnsupported() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [Self.posixRename: "1"])

        let task = Task { try await session.replace(oldPath: "/d/.tmp", newPath: "/d/file") }
        guard case .extended(let e, _, _) = try await writer.nextPacket() else { return XCTFail("extended") }
        await session.receive(.status(requestID: e, code: .operationUnsupported, message: "", language: ""))
        guard case .rename(let r1, "/d/.tmp", "/d/file") = try await writer.nextPacket() else {
            return XCTFail("Expected v3 RENAME fallback")
        }
        await session.receive(.status(requestID: r1, code: .ok, message: "", language: ""))
        try await task.value
    }

    func testWriteFileUsesPosixRenameWhenAdvertised() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [Self.posixRename: "1"])
        let sftp = SFTPClient(session: session)

        let task = Task { try await sftp.writeFile(path: "/d/file", contents: Data([1, 2, 3])) }
        guard case .open(let o, _, _, _) = try await writer.nextPacket() else { return XCTFail("open") }
        await session.receive(.handle(requestID: o, handle: Data([1])))
        guard case .write(let w, _, _, _) = try await writer.nextPacket() else { return XCTFail("write") }
        await session.receive(.status(requestID: w, code: .ok, message: "", language: ""))
        guard case .close(let c, _) = try await writer.nextPacket() else { return XCTFail("close") }
        await session.receive(.status(requestID: c, code: .ok, message: "", language: ""))
        guard case .extended(let e, let name, _) = try await writer.nextPacket() else {
            return XCTFail("Expected posix-rename, not a v3 RENAME")
        }
        XCTAssertEqual(name, Self.posixRename)
        await session.receive(.status(requestID: e, code: .ok, message: "", language: ""))
        _ = try await task.value
    }

    func testLostBackupRenameReplyNamesPossibleBackup() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [:])

        let task = Task { try await session.replace(oldPath: "/d/.tmp", newPath: "/d/file") }
        guard case .rename(let r1, _, _) = try await writer.nextPacket() else { return XCTFail("rename") }
        await session.receive(.status(requestID: r1, code: .failure, message: "exists", language: ""))
        guard case .lstat(let l1, _) = try await writer.nextPacket() else { return XCTFail("lstat") }
        await session.receive(.attrs(requestID: l1, attrs: .init(size: 1, permissions: 0o100644)))
        guard case .rename(_, "/d/file", let backup) = try await writer.nextPacket() else { return XCTFail("backup") }
        // The server may have moved the original, but its reply never arrives.
        await session.fail(SFTPError.channelClosed)
        do {
            try await task.value
            XCTFail("Expected an error")
        } catch SFTPError.serverFailure(let message) {
            XCTAssertTrue(message.contains(backup), "error must name the possible backup: \(message)")
        }
    }

    func testUploadWithoutOverwriteFinalisesWithPlainRename() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [Self.posixRename: "1"])
        let sftp = SFTPClient(session: session)
        let local = try makeLocalFile()

        let task = Task { try await sftp.upload(localURL: local, remotePath: "/d/file") }
        try await answerOpenWriteClose(session, writer: writer)
        guard case .rename(let r, _, "/d/file") = try await writer.nextPacket() else {
            return XCTFail("Expected a no-clobber v3 RENAME, not posix-rename")
        }
        await session.receive(.status(requestID: r, code: .ok, message: "", language: ""))
        _ = try await task.value
    }

    func testUploadWithOverwriteReplacesTarget() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [Self.posixRename: "1"])
        let sftp = SFTPClient(session: session)
        let local = try makeLocalFile()

        let task = Task { try await sftp.upload(localURL: local, remotePath: "/d/file", overwrite: true) }
        try await answerOpenWriteClose(session, writer: writer)
        guard case .extended(let e, Self.posixRename, _) = try await writer.nextPacket() else {
            return XCTFail("Expected posix-rename for a consented overwrite")
        }
        await session.receive(.status(requestID: e, code: .ok, message: "", language: ""))
        _ = try await task.value
    }

    func testNoClobberRenameReportsLateCollisionAndTouchesNothing() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [Self.posixRename: "1"])

        let task = Task { try await session.renameWithoutReplacing(oldPath: "/d/.tmp", newPath: "/d/file") }
        guard case .rename(let r1, "/d/.tmp", "/d/file") = try await writer.nextPacket() else { return XCTFail("rename") }
        await session.receive(.status(requestID: r1, code: .failure, message: "Failure", language: ""))
        guard case .lstat(let l1, "/d/file") = try await writer.nextPacket() else { return XCTFail("lstat") }
        await session.receive(.attrs(requestID: l1, attrs: .init(size: 9, permissions: 0o100644)))
        if let moved = try? await writer.nextPacket(timeout: 300_000_000) {
            return XCTFail("a late collision must leave both files alone, got \(moved)")
        }
        do {
            try await task.value
            XCTFail("Expected SFTPTargetExistsError")
        } catch let error as SFTPTargetExistsError {
            XCTAssertEqual(error.path, "/d/file")
            XCTAssertTrue(error.description.contains("/d/file"))
        }
    }

    func testNoClobberRenameRethrowsWhenTargetIsAbsent() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [:])

        let task = Task { try await session.renameWithoutReplacing(oldPath: "/d/.tmp", newPath: "/d/file") }
        guard case .rename(let r1, _, _) = try await writer.nextPacket() else { return XCTFail("rename") }
        await session.receive(.status(requestID: r1, code: .failure, message: "no dir", language: ""))
        guard case .lstat(let l1, _) = try await writer.nextPacket() else { return XCTFail("lstat") }
        await session.receive(.status(requestID: l1, code: .noSuchFile, message: "", language: ""))
        await XCTAssertThrowsServerFailure(task, message: "no dir")
    }

    private func makeLocalFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("replace-\(UUID().uuidString).bin")
        try Data([1, 2, 3]).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func answerOpenWriteClose(_ session: SFTPSession, writer: ReplaceWriter) async throws {
        guard case .open(let o, _, _, _) = try await writer.nextPacket() else { return XCTFail("open") }
        await session.receive(.handle(requestID: o, handle: Data([1])))
        guard case .write(let w, _, _, _) = try await writer.nextPacket() else { return XCTFail("write") }
        await session.receive(.status(requestID: w, code: .ok, message: "", language: ""))
        guard case .close(let c, _) = try await writer.nextPacket() else { return XCTFail("close") }
        await session.receive(.status(requestID: c, code: .ok, message: "", language: ""))
    }

    private func initialize(_ session: SFTPSession, writer: ReplaceWriter, extensions: [String: String]) async throws {
        async let initialized: Void = session.initialize()
        _ = try await writer.nextPacket()
        await session.receive(.version(version: 3, extensions: extensions))
        try await initialized
    }
}

private actor ReplaceWriter: SFTPWriter {
    struct NoPacket: Error {}
    private var packets: [SFTPPacket] = []
    private var waiters: [(id: UUID, continuation: CheckedContinuation<SFTPPacket, Error>)] = []

    func write(_ packet: SFTPPacket) async throws {
        if waiters.isEmpty { packets.append(packet) } else { waiters.removeFirst().continuation.resume(returning: packet) }
    }

    /// Fails after a short timeout so a missing packet fails the test instead of hanging it.
    func nextPacket(timeout: UInt64 = 2_000_000_000) async throws -> SFTPPacket {
        if !packets.isEmpty { return packets.removeFirst() }
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            waiters.append((id, continuation))
            Task {
                try? await Task.sleep(nanoseconds: timeout)
                self.expire(id)
            }
        }
    }

    private func expire(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: NoPacket())
    }

    var pendingCount: Int { packets.count }
}

private func XCTAssertThrowsServerFailure(
    _ task: Task<Void, Error>,
    message: String,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        try await task.value
        XCTFail("Expected serverFailure(\(message))", file: file, line: line)
    } catch SFTPError.serverFailure(let actual) {
        XCTAssertEqual(actual, message, file: file, line: line)
    } catch {
        XCTFail("Unexpected error \(error)", file: file, line: line)
    }
}
