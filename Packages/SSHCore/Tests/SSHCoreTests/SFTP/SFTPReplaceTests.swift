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
        try await answerLstat(session, writer: writer, path: "/d/file", attrs: nil)
        _ = try await answerOpenWriteClose(session, writer: writer)
        guard case .extended(let e, let name, _) = try await writer.nextPacket() else {
            return XCTFail("Expected posix-rename, not a v3 RENAME")
        }
        XCTAssertEqual(name, Self.posixRename)
        await session.receive(.status(requestID: e, code: .ok, message: "", language: ""))
        _ = try await task.value
    }

    func testWriteFileKeepsGroupAndPermissionsOfReplacedFile() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [Self.posixRename: "1"])
        let sftp = SFTPClient(session: session)

        let task = Task { try await sftp.writeFile(path: "/d/file", contents: Data([1, 2, 3])) }
        try await answerLstat(
            session, writer: writer, path: "/d/file",
            attrs: SFTPFileAttributes(size: 1, uid: 1001, gid: 50, permissions: 0o102640)
        )
        let staged = try await answerOpenWriteClose(session, writer: writer)
        XCTAssertEqual(staged.attrs.permissions, 0o600, "Other accounts must not read the staged file")
        try await answerLstat(
            session, writer: writer, path: staged.path,
            attrs: SFTPFileAttributes(size: 3, uid: 1000, gid: 1000, permissions: 0o100600)
        )
        // Only root may keep the owner; the group and all mode bits still follow.
        try await answerSetstat(session, writer: writer, path: staged.path, attrs: .init(uid: 1001, gid: 50), code: .permissionDenied)
        try await answerSetstat(session, writer: writer, path: staged.path, attrs: .init(uid: 1000, gid: 50), code: .ok)
        try await answerSetstat(session, writer: writer, path: staged.path, attrs: .init(permissions: 0o2640), code: .ok)
        try await answerPosixRename(session, writer: writer, from: staged.path, to: "/d/file")
        _ = try await task.value
    }

    func testWriteFileLeavesTargetAloneWhenItsGroupCannotBeKept() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [Self.posixRename: "1"])
        let sftp = SFTPClient(session: session)

        let task = Task { try await sftp.writeFile(path: "/d/file", contents: Data([1, 2, 3])) }
        try await answerLstat(
            session, writer: writer, path: "/d/file",
            attrs: SFTPFileAttributes(size: 1, uid: 1000, gid: 33, permissions: 0o100640)
        )
        let staged = try await answerOpenWriteClose(session, writer: writer)
        try await answerLstat(
            session, writer: writer, path: staged.path,
            attrs: SFTPFileAttributes(size: 3, uid: 1000, gid: 1000, permissions: 0o100600)
        )
        try await answerSetstat(session, writer: writer, path: staged.path, attrs: .init(uid: 1000, gid: 33), code: .permissionDenied)
        guard case .remove(let rm, let removed) = try await writer.nextPacket() else {
            return XCTFail("Expected the staged file to be removed, not renamed")
        }
        XCTAssertEqual(removed, staged.path)
        await session.receive(.status(requestID: rm, code: .ok, message: "", language: ""))
        do {
            _ = try await task.value
            XCTFail("Expected an error")
        } catch SFTPError.serverFailure(let message) {
            XCTAssertTrue(message.contains("group of /d/file"), message)
        }
    }

    /// Everyone has the group's rights here, so the file is saved, but without the set-ID bits.
    func testWriteFileDropsSetIDBitsWithTheOwnerAndGroup() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [Self.posixRename: "1"])
        let sftp = SFTPClient(session: session)

        let task = Task { try await sftp.writeFile(path: "/d/file", contents: Data([1, 2, 3])) }
        try await answerLstat(
            session, writer: writer, path: "/d/file",
            attrs: SFTPFileAttributes(size: 1, uid: 0, gid: 0, permissions: 0o106755)
        )
        let staged = try await answerOpenWriteClose(session, writer: writer)
        try await answerLstat(
            session, writer: writer, path: staged.path,
            attrs: SFTPFileAttributes(size: 3, uid: 1000, gid: 1000, permissions: 0o100600)
        )
        try await answerSetstat(session, writer: writer, path: staged.path, attrs: .init(uid: 0, gid: 0), code: .permissionDenied)
        try await answerSetstat(session, writer: writer, path: staged.path, attrs: .init(uid: 1000, gid: 0), code: .permissionDenied)
        try await answerSetstat(session, writer: writer, path: staged.path, attrs: .init(permissions: 0o755), code: .ok)
        try await answerPosixRename(session, writer: writer, from: staged.path, to: "/d/file")
        _ = try await task.value
    }

    func testWriteFileLeavesTargetAloneWhenPermissionsCannotBeKept() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [Self.posixRename: "1"])
        let sftp = SFTPClient(session: session)

        let task = Task { try await sftp.writeFile(path: "/d/file", contents: Data([1, 2, 3])) }
        try await answerLstat(session, writer: writer, path: "/d/file", attrs: SFTPFileAttributes(permissions: 0o100600))
        let staged = try await answerOpenWriteClose(session, writer: writer)
        try await answerLstat(session, writer: writer, path: staged.path, attrs: SFTPFileAttributes(permissions: 0o100644))
        try await answerSetstat(
            session, writer: writer, path: staged.path, attrs: .init(permissions: 0o600), code: .operationUnsupported
        )
        guard case .remove(let rm, let removed) = try await writer.nextPacket() else {
            return XCTFail("Expected the staged file to be removed, not renamed")
        }
        XCTAssertEqual(removed, staged.path)
        await session.receive(.status(requestID: rm, code: .ok, message: "", language: ""))
        do {
            _ = try await task.value
            XCTFail("Expected an error")
        } catch SFTPError.serverFailure(let message) {
            XCTAssertTrue(message.contains("/d/file"), message)
        }
    }

    func testWriteFileWritesThroughSymbolicLink() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [Self.posixRename: "1"])
        let sftp = SFTPClient(session: session)

        let task = Task { try await sftp.writeFile(path: "/enabled/site", contents: Data([1, 2, 3])) }
        try await answerLinkLookup(session, writer: writer, link: "/enabled/site", target: "/available/site")
        let staged = try await answerOpenWriteClose(session, writer: writer)
        XCTAssertTrue(staged.path.hasPrefix("/available/.termex-tmp-"), staged.path)
        try await answerLstat(session, writer: writer, path: staged.path, attrs: SFTPFileAttributes(permissions: 0o100644))
        try await answerPosixRename(session, writer: writer, from: staged.path, to: "/available/site")
        _ = try await task.value
    }

    /// The transfer engine stages the upload itself and calls this at the end.
    func testMoveIntoPlaceReplacesLinkTargetAndKeepsItsPermissions() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [Self.posixRename: "1"])

        let task = Task { try await session.moveIntoPlace(oldPath: "/enabled/.tmp", newPath: "/enabled/site", replacing: true) }
        try await answerLinkLookup(session, writer: writer, link: "/enabled/site", target: "/available/site")
        try await answerLstat(session, writer: writer, path: "/enabled/.tmp", attrs: SFTPFileAttributes(permissions: 0o100600))
        try await answerSetstat(session, writer: writer, path: "/enabled/.tmp", attrs: .init(permissions: 0o644), code: .ok)
        try await answerPosixRename(session, writer: writer, from: "/enabled/.tmp", to: "/available/site")
        try await task.value
    }

    func testReplacementTargetRefusesLinkThatServerDoesNotResolve() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [:])

        let task = Task { _ = try await session.replacementTarget(for: "/d/link") }
        try await answerLstat(session, writer: writer, path: "/d/link", attrs: SFTPFileAttributes(permissions: 0o120777))
        guard case .realpath(let r, "/d/link") = try await writer.nextPacket() else { return XCTFail("realpath") }
        await session.receive(.name(requestID: r, items: [SFTPNameItem(filename: "/d/link", longname: "", attrs: .empty)]))
        try await answerLstat(session, writer: writer, path: "/d/link", attrs: SFTPFileAttributes(permissions: 0o120777))
        do {
            try await task.value
            XCTFail("Expected an error")
        } catch SFTPError.serverFailure(let message) {
            XCTAssertTrue(message.contains("/d/link"), message)
        }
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
        let staged = try await answerOpenWriteClose(session, writer: writer)
        XCTAssertEqual(staged.attrs, .empty, "A new file gets the server's default permissions")
        try await answerLstat(session, writer: writer, path: "/d/file", attrs: nil)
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
        try await answerLstat(session, writer: writer, path: "/d/file", attrs: SFTPFileAttributes(permissions: 0o100755))
        let staged = try await answerOpenWriteClose(session, writer: writer)
        XCTAssertEqual(staged.attrs.permissions, 0o755)
        try await answerLstat(session, writer: writer, path: staged.path, attrs: SFTPFileAttributes(permissions: 0o100755))
        try await answerPosixRename(session, writer: writer, from: staged.path, to: "/d/file")
        _ = try await task.value
    }

    /// Some servers let RENAME replace the target, so the client must not send it.
    func testRenameToTakenNameSendsNoRename() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [:])
        let sftp = SFTPClient(session: session)

        let task = Task { try await sftp.rename(oldPath: "/d/a", newPath: "/d/b") }
        try await answerLstat(session, writer: writer, path: "/d/b", attrs: SFTPFileAttributes(size: 9, permissions: 0o100644, mtime: 5))
        do {
            try await task.value
            XCTFail("Expected SFTPTargetExistsError")
        } catch let error as SFTPTargetExistsError {
            XCTAssertEqual(error.path, "/d/b")
        }
        let extra = await writer.pendingCount
        XCTAssertEqual(extra, 0)
    }

    func testRenameThatOnlyChangesCaseIsSentWhenBothNamesAreOneFile() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [:])
        let sftp = SFTPClient(session: session)
        let attrs = SFTPFileAttributes(size: 9, permissions: 0o100644, mtime: 5)

        let task = Task { try await sftp.rename(oldPath: "/d/readme", newPath: "/d/README") }
        try await answerLstat(session, writer: writer, path: "/d/README", attrs: attrs)
        try await answerLstat(session, writer: writer, path: "/d/readme", attrs: attrs)
        // A server that ignores case finds both names but lists the file once.
        try await answerListing(session, writer: writer, path: "/d", names: [".", "..", "readme", "other"])
        guard case .rename(let r, "/d/readme", "/d/README") = try await writer.nextPacket() else {
            return XCTFail("Expected RENAME")
        }
        await session.receive(.status(requestID: r, code: .ok, message: "", language: ""))
        try await task.value
    }

    /// `cp -p` gives two files the same attributes, and some servers let RENAME replace the target.
    func testRenameThatOnlyChangesCaseSendsNoRenameWhenBothNamesAreListed() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [:])
        let sftp = SFTPClient(session: session)
        let attrs = SFTPFileAttributes(size: 9, uid: 1000, gid: 1000, permissions: 0o100644, atime: 5, mtime: 5)

        let task = Task { try await sftp.rename(oldPath: "/d/readme", newPath: "/d/README") }
        try await answerLstat(session, writer: writer, path: "/d/README", attrs: attrs)
        try await answerLstat(session, writer: writer, path: "/d/readme", attrs: attrs)
        try await answerListing(session, writer: writer, path: "/d", names: [".", "..", "README", "readme"])
        if let sent = try? await writer.nextPacket(timeout: 300_000_000) {
            task.cancel()
            return XCTFail("a different file must not be replaced, got \(sent)")
        }
        do {
            try await task.value
            XCTFail("Expected SFTPTargetExistsError")
        } catch let error as SFTPTargetExistsError {
            XCTAssertEqual(error.path, "/d/README")
        }
    }

    func testNoClobberRenameReportsLateCollisionAndTouchesNothing() async throws {
        let writer = ReplaceWriter()
        let session = SFTPSession(writer: writer)
        try await initialize(session, writer: writer, extensions: [Self.posixRename: "1"])

        let task = Task { try await session.renameWithoutReplacing(oldPath: "/d/.tmp", newPath: "/d/file") }
        try await answerLstat(session, writer: writer, path: "/d/file", attrs: nil)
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
        try await answerLstat(session, writer: writer, path: "/d/file", attrs: nil)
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

    /// Thrown after an XCTFail, so a wrong sequence ends the test.
    private struct UnexpectedPacket: Error {}

    /// Returns the path and the attributes that the staged file was opened with.
    private func answerOpenWriteClose(
        _ session: SFTPSession, writer: ReplaceWriter
    ) async throws -> (path: String, attrs: SFTPFileAttributes) {
        let open = try await writer.nextPacket()
        guard case .open(let o, let path, _, let attrs) = open else {
            XCTFail("Expected OPEN, got \(open)")
            throw UnexpectedPacket()
        }
        await session.receive(.handle(requestID: o, handle: Data([1])))
        let write = try await writer.nextPacket()
        guard case .write(let w, _, _, _) = write else {
            XCTFail("Expected WRITE, got \(write)")
            throw UnexpectedPacket()
        }
        await session.receive(.status(requestID: w, code: .ok, message: "", language: ""))
        let close = try await writer.nextPacket()
        guard case .close(let c, _) = close else {
            XCTFail("Expected CLOSE, got \(close)")
            throw UnexpectedPacket()
        }
        await session.receive(.status(requestID: c, code: .ok, message: "", language: ""))
        return (path, attrs)
    }

    /// Answers one LSTAT; nil attributes mean that nothing is there.
    private func answerLstat(
        _ session: SFTPSession, writer: ReplaceWriter, path: String, attrs: SFTPFileAttributes?
    ) async throws {
        let packet = try await writer.nextPacket()
        guard case .lstat(let id, path) = packet else {
            XCTFail("Expected LSTAT of \(path), got \(packet)")
            throw UnexpectedPacket()
        }
        if let attrs {
            await session.receive(.attrs(requestID: id, attrs: attrs))
        } else {
            await session.receive(.status(requestID: id, code: .noSuchFile, message: "", language: ""))
        }
    }

    /// Answers a whole directory listing: OPENDIR, READDIR until the end, CLOSE.
    private func answerListing(
        _ session: SFTPSession, writer: ReplaceWriter, path: String, names: [String]
    ) async throws {
        let open = try await writer.nextPacket()
        guard case .opendir(let o, path) = open else {
            XCTFail("Expected OPENDIR of \(path), got \(open)")
            throw UnexpectedPacket()
        }
        await session.receive(.handle(requestID: o, handle: Data([2])))
        let read = try await writer.nextPacket()
        guard case .readdir(let r, _) = read else {
            XCTFail("Expected READDIR, got \(read)")
            throw UnexpectedPacket()
        }
        await session.receive(.name(requestID: r, items: names.map {
            SFTPNameItem(filename: $0, longname: "", attrs: .empty)
        }))
        let end = try await writer.nextPacket()
        guard case .readdir(let e, _) = end else {
            XCTFail("Expected second READDIR, got \(end)")
            throw UnexpectedPacket()
        }
        await session.receive(.status(requestID: e, code: .eof, message: "", language: ""))
        let close = try await writer.nextPacket()
        guard case .close(let c, _) = close else {
            XCTFail("Expected CLOSE, got \(close)")
            throw UnexpectedPacket()
        }
        await session.receive(.status(requestID: c, code: .ok, message: "", language: ""))
    }

    /// Answers the lookup of a symbolic link to a file with mode 0644.
    private func answerLinkLookup(
        _ session: SFTPSession, writer: ReplaceWriter, link: String, target: String
    ) async throws {
        try await answerLstat(session, writer: writer, path: link, attrs: SFTPFileAttributes(permissions: 0o120777))
        let packet = try await writer.nextPacket()
        guard case .realpath(let id, link) = packet else {
            XCTFail("Expected REALPATH of \(link), got \(packet)")
            throw UnexpectedPacket()
        }
        await session.receive(.name(requestID: id, items: [SFTPNameItem(filename: target, longname: "", attrs: .empty)]))
        try await answerLstat(session, writer: writer, path: target, attrs: SFTPFileAttributes(permissions: 0o100644))
    }

    private func answerSetstat(
        _ session: SFTPSession, writer: ReplaceWriter, path: String, attrs: SFTPFileAttributes, code: SFTPStatusCode
    ) async throws {
        let packet = try await writer.nextPacket()
        guard case .setstat(let id, path, attrs) = packet else {
            XCTFail("Expected SETSTAT of \(path) to \(attrs), got \(packet)")
            throw UnexpectedPacket()
        }
        await session.receive(.status(requestID: id, code: code, message: "", language: ""))
    }

    private func answerPosixRename(
        _ session: SFTPSession, writer: ReplaceWriter, from oldPath: String, to newPath: String
    ) async throws {
        let packet = try await writer.nextPacket()
        guard case .extended(let id, Self.posixRename, let payload) = packet else {
            XCTFail("Expected posix-rename, got \(packet)")
            throw UnexpectedPacket()
        }
        var buffer = ByteBufferAllocator().buffer(capacity: payload.count)
        buffer.writeBytes(payload)
        XCTAssertEqual(try SFTPPacket.readString(from: &buffer), oldPath)
        XCTAssertEqual(try SFTPPacket.readString(from: &buffer), newPath)
        await session.receive(.status(requestID: id, code: .ok, message: "", language: ""))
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
