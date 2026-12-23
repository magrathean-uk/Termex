import XCTest
@testable import Termex

final class TranscriptExportTests: XCTestCase {
    func testLeftoversOfAnEarlierLaunchAreDeleted() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "TranscriptExportTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let first = try TranscriptExport.write(Data("one".utf8), fileName: "a-transcript.txt", in: folder)
        let second = try TranscriptExport.write(Data("two".utf8), fileName: "b-transcript.txt", in: folder)
        XCTAssertEqual(try Data(contentsOf: first), Data("one".utf8))

        TranscriptExport.removeLeftovers(in: folder)

        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
    }
}
