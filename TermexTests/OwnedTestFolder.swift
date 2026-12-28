import XCTest

extension XCTestCase {
    /// A new, empty folder for this test alone. It is deleted after the test,
    /// also when the test fails.
    ///
    /// Teardown blocks run newest first. Whatever writes to the folder must
    /// register its own stop after this call, so that it ends before the
    /// folder goes.
    func makeOwnedFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TermexTests-\(UUID().uuidString)", isDirectory: true)
        // Fails if the folder exists, so nothing found there is ever deleted.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }
}
