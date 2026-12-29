import SSHCore
import XCTest
@testable import Termex

/// Uploads to the demo server, each on its own temporary root.
final class DemoUploadTests: XCTestCase {
    private let staging = "/staging/.part"
    private var folder: URL!
    private var root: URL!
    private var backend: DemoTransferBackend!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DemoUploadTests-\(UUID().uuidString)", isDirectory: true)
        root = folder.appendingPathComponent("root", isDirectory: true)
        // Apart from the target, so that a test can make either place read-only.
        for name in ["staging", "files"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(name), withIntermediateDirectories: true
            )
        }
        backend = DemoTransferBackend(rootURL: root)
    }

    override func tearDownWithError() throws {
        try setMode(0o755, "root/staging")
        try setMode(0o755, "root/files")
        try FileManager.default.removeItem(at: folder)
    }

    // MARK: Files

    func testFileReplacesAnExistingOneOnlyWithOverwrite() async throws {
        try write("old", "root/files/a.txt")
        try write("new", "local/a.txt")

        await assertThrows(SFTPTargetExistsError.self) { try await self.upload("a.txt", overwrite: false) }
        XCTAssertEqual(try contents(), ["files/a.txt": "old"])

        let result = try await upload("a.txt", overwrite: true)
        XCTAssertEqual(result.verification, .verified)
        XCTAssertEqual(try contents(), ["files/a.txt": "new"])
        XCTAssertEqual(try stagingItems(), [])
    }

    func testFailedPublicationKeepsTheExistingFileAndCanBeRetried() async throws {
        try write("old", "root/files/a.txt")
        try write("new", "local/a.txt")

        // Nothing can be moved out of a read-only folder, but the target could be removed.
        let stagingFolder = root.appendingPathComponent("staging").path
        await assertThrows(NSError.self) {
            try await self.upload("a.txt", overwrite: true) { _, _ in
                try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o555)], ofItemAtPath: stagingFolder)
            }
        }
        try setMode(0o755, "root/staging")
        XCTAssertEqual(try contents()["files/a.txt"], "old")
        await backend.removeRemoteTemporary(staging)
        XCTAssertEqual(try stagingItems(), [])

        _ = try await upload("a.txt", overwrite: true)
        XCTAssertEqual(try contents(), ["files/a.txt": "new"])
        XCTAssertEqual(try stagingItems(), [])
    }

    func testCancelledFileUploadIsNotPublished() async throws {
        try write("old", "root/files/a.txt")
        // An empty file is staged without a pause that would notice the cancellation.
        try write("", "local/a.txt")

        await assertThrows(CancellationError.self) {
            try await self.upload("a.txt", overwrite: true) { _, _ in withUnsafeCurrentTask { $0?.cancel() } }
        }

        XCTAssertEqual(try contents()["files/a.txt"], "old")
    }

    // MARK: Folders

    func testFolderUploadKeepsUnrelatedChildren() async throws {
        try write("old", "root/files/site/index.html")
        try write("mine", "root/files/site/notes.txt")
        try write("mine", "root/files/site/css/own.css")
        try write("new", "local/site/index.html")
        try write("new", "local/site/css/main.css")
        try write("new", "local/site/img/logo.svg")
        let before = try contents()

        await assertThrows(SFTPTargetExistsError.self) { try await self.upload("site", overwrite: false) }
        XCTAssertEqual(try contents(), before)

        _ = try await upload("site", overwrite: true)
        XCTAssertEqual(try contents(), [
            "files/site/index.html": "new",
            "files/site/notes.txt": "mine",
            "files/site/css/own.css": "mine",
            "files/site/css/main.css": "new",
            "files/site/img/logo.svg": "new",
        ])
        XCTAssertEqual(try stagingItems(), [])
        // The upload is a copy.
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("local/site/index.html").path))
    }

    func testNewFolderIsUploadedWithoutOverwrite() async throws {
        try write("new", "local/site/css/main.css")
        let updates = Updates()

        _ = try await upload("site", overwrite: false) { updates.append($0, $1) }

        XCTAssertEqual(try contents(), ["files/site/css/main.css": "new"])
        XCTAssertEqual(try stagingItems(), [])
        XCTAssertEqual(updates.values, [[1, 1]])
    }

    func testFailedFolderCopyKeepsTheExistingFolderAndCanBeRetried() async throws {
        try write("old", "root/files/site/index.html")
        try write("mine", "root/files/site/notes.txt")
        try write("new", "local/site/index.html")
        let before = try contents()
        let updates = Updates()

        try setMode(0o000, "local/site/index.html")
        await assertThrows(Error.self) {
            try await self.upload("site", overwrite: true) { updates.append($0, $1) }
        }
        try setMode(0o644, "local/site/index.html")
        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(try stagingItems(), [])
        XCTAssertEqual(updates.values, [])

        _ = try await upload("site", overwrite: true)
        XCTAssertEqual(try contents(), ["files/site/index.html": "new", "files/site/notes.txt": "mine"])
    }

    func testFailedFolderPublicationKeepsTheExistingFolder() async throws {
        try write("old", "root/files/site/index.html")
        try write("mine", "root/files/site/notes.txt")
        try write("new", "local/site/index.html")
        let before = try contents()

        // The new folder can be prepared, but not put in place.
        try setMode(0o555, "root/files")
        await assertThrows(Error.self) { try await self.upload("site", overwrite: true) }
        try setMode(0o755, "root/files")

        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(try stagingItems(), [])
    }

    func testCancelledFolderUploadIsNotPublished() async throws {
        try write("old", "root/files/site/index.html")
        try write("new", "local/site/index.html")
        let before = try contents()

        await assertThrows(CancellationError.self) {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await self.upload("site", overwrite: true)
        }

        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(try stagingItems(), [])
    }

    func testStagingWithReadOnlyFoldersIsRemoved() async throws {
        try write("mine", "root/files/site/locked/own.txt")
        try write("new", "local/site/index.html")
        try setMode(0o555, "root/files/site/locked")

        _ = try await upload("site", overwrite: true)

        try setMode(0o755, "root/files/site/locked")
        XCTAssertEqual(try contents(), ["files/site/locked/own.txt": "mine", "files/site/index.html": "new"])
        XCTAssertEqual(try stagingItems(), [])
    }

    // MARK: A file and a folder with the same name

    func testFileAndFolderNeverReplaceEachOther() async throws {
        try write("old", "root/files/folder/a.txt")
        try write("old", "root/files/file")
        try write("old", "root/files/site/css")
        try write("old", "root/files/site/index.html")
        try write("new", "local/folder")
        try write("new", "local/file/a.txt")
        try write("new", "local/site/css/main.css")
        try write("new", "local/site/index.html")
        let before = try contents()

        for (name, conflict) in [("folder", "folder"), ("file", "file"), ("site", "site/css")] {
            await assertThrows(DemoServerError.self) { try await self.upload(name, overwrite: true) } verify: {
                XCTAssertEqual($0.description, DemoServerError.differentKind("/files/\(conflict)").description)
            }
            XCTAssertEqual(try contents(), before, name)
            XCTAssertEqual(try stagingItems(), [], name)
        }
    }

    // MARK: Helpers

    private final class Updates: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [[UInt64]] = []
        var values: [[UInt64]] { lock.withLock { stored } }
        func append(_ transferred: UInt64, _ total: UInt64) {
            lock.withLock { stored.append([transferred, total]) }
        }
    }

    private func upload(
        _ name: String,
        overwrite: Bool,
        progress: @Sendable (UInt64, UInt64) -> Void = { _, _ in }
    ) async throws -> UploadTransferResult {
        try await backend.uploadFile(
            local: folder.appendingPathComponent("local/\(name)"),
            remoteFinal: "/files/\(name)",
            temporaryRemote: staging,
            resumeOffset: 0,
            overwrite: overwrite,
            progress: progress
        )
    }

    /// Runs `body` in a task of its own, so that it can cancel itself.
    private func assertThrows<Failure>(
        _ type: Failure.Type,
        line: UInt = #line,
        _ body: @escaping () async throws -> UploadTransferResult,
        verify: (Failure) -> Void = { _ in }
    ) async {
        nonisolated(unsafe) let body = body
        switch await Task(operation: { try await body() }).result {
        case .success:
            XCTFail("The upload should fail", line: line)
        case .failure(let error):
            guard let failure = error as? Failure else { return XCTFail("\(error)", line: line) }
            verify(failure)
        }
    }

    private func write(_ text: String, _ path: String) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func setMode(_ mode: Int, _ path: String) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: mode)],
            ofItemAtPath: folder.appendingPathComponent(path).path
        )
    }

    private func stagingItems() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("staging").path)
    }

    /// Every file on the demo server with its text, leftovers included.
    private func contents() throws -> [String: String] {
        var files: [String: String] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            let url = root.appendingPathComponent(path)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { continue }
            files[path] = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        }
        return files
    }
}
