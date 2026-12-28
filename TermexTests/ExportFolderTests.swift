import XCTest
@testable import Termex

final class ExportFolderTests: XCTestCase {
    private func makeBase() -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExportFolderTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        return base
    }

    private func write(_ text: String, in base: URL) throws -> URL {
        try ExportFolder.write(in: base) { folder in
            let file = folder.appendingPathComponent("same-name.txt")
            try Data(text.utf8).write(to: file)
            return file
        }
    }

    func testAnExportThatFailsHalfwayRemovesOnlyItsOwnFiles() throws {
        let base = makeBase()
        let first = try write("one", in: base)

        XCTAssertThrowsError(try ExportFolder.write(in: base) { folder in
            try Data("half".utf8).write(to: folder.appendingPathComponent("same-name.txt"))
            throw CocoaError(.fileWriteOutOfSpace)
        })

        XCTAssertEqual(try Data(contentsOf: first), Data("one".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: base.path).count, 1)
    }

    /// The terminal screen also shares transcripts, whose folder can hold the file of another window.
    func testRemovingAnItemOfASharedFolderKeepsItsNeighbours() throws {
        let base = makeBase()
        let export = try write("one", in: base)
        let transcript = base.appendingPathComponent("a-transcript.txt")
        try Data("two".utf8).write(to: transcript)

        ExportFolder.remove(transcript)

        XCTAssertFalse(FileManager.default.fileExists(atPath: transcript.path))
        XCTAssertEqual(try Data(contentsOf: export), Data("one".utf8))
        ExportFolder.remove(export)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: base.path), [])
    }
}
