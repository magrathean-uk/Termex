import XCTest
@testable import Termex

final class FolderMergeTests: XCTestCase {
    private let files = FileManager.default
    private var root = URL(fileURLWithPath: "/")
    private var staged: URL { root.appendingPathComponent("staged") }
    private var folder: URL { root.appendingPathComponent("folder") }

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appendingPathComponent("termex-merge-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staged, withIntermediateDirectories: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try files.removeItem(at: root)
    }

    private func write(_ contents: String, to url: URL) throws {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    private func read(_ url: URL) throws -> String {
        String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    func testMergeReplacesAddsAndKeeps() throws {
        try write("new", to: staged.appendingPathComponent("sub/changed"))
        try write("new", to: staged.appendingPathComponent("more/added"))
        try write("old", to: folder.appendingPathComponent("sub/changed"))
        try write("old", to: folder.appendingPathComponent("sub/kept"))

        try FolderMerge.merge(staged, into: folder)

        XCTAssertEqual(try read(folder.appendingPathComponent("sub/changed")), "new")
        XCTAssertEqual(try read(folder.appendingPathComponent("more/added")), "new")
        XCTAssertEqual(try read(folder.appendingPathComponent("sub/kept")), "old")
    }

    func testMergeReplacesALinkAndNotTheFileBehindIt() throws {
        try write("new", to: staged.appendingPathComponent("dead"))
        try write("new", to: staged.appendingPathComponent("link"))
        try write("elsewhere", to: root.appendingPathComponent("behind"))
        try files.createSymbolicLink(
            at: folder.appendingPathComponent("dead"), withDestinationURL: root.appendingPathComponent("missing")
        )
        try files.createSymbolicLink(
            at: folder.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("behind")
        )

        try FolderMerge.merge(staged, into: folder)

        XCTAssertEqual(try read(folder.appendingPathComponent("dead")), "new")
        XCTAssertEqual(try read(folder.appendingPathComponent("link")), "new")
        XCTAssertEqual(try read(root.appendingPathComponent("behind")), "elsewhere")
    }

    func testAddedFileThatIsGoneAlreadyNeedsNoUndoing() {
        let added = FolderMerge.Move(
            staged: staged.appendingPathComponent("a.txt"), target: folder.appendingPathComponent("a.txt"), isExchange: false
        )
        XCTAssertNoThrow(try FolderMerge.undo([added], in: folder))
    }

    func testOriginalIsSavedWhenTheFolderAroundTheDestinationIsGone() throws {
        let destination = root.appendingPathComponent("Downloads/folder")
        let move = FolderMerge.Move(
            staged: staged.appendingPathComponent("a.txt"), target: destination.appendingPathComponent("a.txt"), isExchange: true
        )
        try write("original", to: move.staged)
        XCTAssertThrowsError(try FolderMerge.undo([move], in: destination)) { error in
            XCTAssertEqual((error as? FolderRestoreError)?.savedElsewhere.count, 1)
            XCTAssertEqual((error as? FolderRestoreError)?.unsaved, [])
        }
        XCTAssertEqual(try read(root.appendingPathComponent("Downloads/a.txt")), "original")
    }

    /// The user can move or delete things in the Files app during a merge.
    func testOriginalWhosePlaceIsGoneIsNeverLost() throws {
        let inPlace = FolderMerge.Move(
            staged: staged.appendingPathComponent("a.txt"), target: folder.appendingPathComponent("a.txt"), isExchange: true
        )
        try write("original a", to: inPlace.staged)
        XCTAssertNoThrow(try FolderMerge.undo([inPlace], in: folder), "only the new copy is gone")
        XCTAssertEqual(try read(inPlace.target), "original a")

        let noFolder = FolderMerge.Move(
            staged: staged.appendingPathComponent("b.txt"), target: folder.appendingPathComponent("gone/b.txt"), isExchange: true
        )
        try write("original b", to: noFolder.staged)
        try write("another", to: root.appendingPathComponent("b.txt"))
        XCTAssertThrowsError(try FolderMerge.undo([noFolder], in: folder)) { error in
            let saved = (error as? FolderRestoreError)?.savedElsewhere ?? []
            XCTAssertEqual(saved.map(\.lastPathComponent), ["b (1).txt"])
            XCTAssertEqual(try? saved.first.map(read), "original b")
            XCTAssertTrue(String(describing: error).contains("b (1).txt"))
        }
        XCTAssertEqual(try read(root.appendingPathComponent("b.txt")), "another")
    }
}
