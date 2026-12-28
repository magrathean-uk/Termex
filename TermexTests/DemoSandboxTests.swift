import Foundation
import XCTest
@testable import Termex

final class DemoSandboxTests: XCTestCase {
    private struct InjectedFailure: Error {}

    private var folder: URL!
    private var root: URL { folder.appendingPathComponent("root", isDirectory: true) }
    private var sentinel: URL { root.appendingPathComponent("home/demo/uploads/mine.txt") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func testPreparesEverySampleAndLeavesNothingBehind() throws {
        try sandbox().prepare()

        XCTAssertEqual(try text("home/demo/README.md"), "readme")
        XCTAssertEqual(try text("home/demo/notes/todo.md"), "todo")
        XCTAssertTrue(exists("home/demo/uploads"))
        XCTAssertTrue(exists(".termex-demo-1"))
        XCTAssertEqual(try mode("home/demo/deploy.sh"), 0o755)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["root"])
    }

    /// Fails each write in turn: every folder, every file and, last, the marker.
    func testRetryAfterAnyFailedWriteKeepsWhatWasThere() throws {
        var step = 0
        var failedWrites: [String] = []
        while true {
            step += 1
            try? FileManager.default.removeItem(at: root)
            try addSentinel()
            let failure = FailOnce(at: step)

            do {
                try sandbox(writer: failure.writer).prepare()
                break
            } catch is InjectedFailure {
                failedWrites.append(failure.kind)
            }
            XCTAssertFalse(exists(".termex-demo-1"), "step \(step) was marked complete")
            XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "mine", "step \(step)")

            // Work done between the failure and the next try stays as well.
            let edited = exists("home/demo/README.md")
            if edited { try write("edited", to: "home/demo/README.md") }
            try sandbox().prepare()

            XCTAssertEqual(try text("home/demo/README.md"), edited ? "edited" : "readme", "step \(step)")
            XCTAssertEqual(try text("home/demo/notes/todo.md"), "todo", "step \(step)")
            XCTAssertEqual(try mode("home/demo/deploy.sh"), 0o755, "step \(step)")
            XCTAssertTrue(exists(".termex-demo-1"), "step \(step)")
            XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "mine", "step \(step)")
        }
        XCTAssertTrue(failedWrites.contains("folder"))
        // Three samples and the marker.
        XCTAssertEqual(failedWrites.filter { $0 == "file" }.count, 4)
        XCTAssertEqual(failedWrites.last, "file")
    }

    /// The app can stop at any moment, and nothing cleans up once the marker is there.
    func testStagingFolderIsGoneBeforeTheMarkerIsWritten() throws {
        let staging = root.appendingPathExtension("staging")
        let writer = DemoSandbox.Writer(write: { data, url in
            if url.lastPathComponent == ".termex-demo-1" {
                XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
                throw InjectedFailure()
            }
            try data.write(to: url)
        })

        // Reaching the marker throws, so this also shows that it was checked.
        XCTAssertThrowsError(try sandbox(writer: writer).prepare()) { XCTAssertTrue($0 is InjectedFailure) }
        XCTAssertFalse(exists(".termex-demo-1"))
    }

    func testMissingOrOutdatedMarkerKeepsEdits() throws {
        try sandbox().prepare()
        try write("edited", to: "home/demo/README.md")
        try addSentinel()

        try FileManager.default.removeItem(at: root.appendingPathComponent(".termex-demo-1"))
        try sandbox().prepare()
        XCTAssertEqual(try text("home/demo/README.md"), "edited")

        try sandbox(version: "2").prepare()
        XCTAssertEqual(try text("home/demo/README.md"), "edited")
        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "mine")
        XCTAssertTrue(exists(".termex-demo-2"))
    }

    func testPreparedRootIsNotTouched() throws {
        try sandbox().prepare()
        try FileManager.default.removeItem(at: root.appendingPathComponent("home/demo/notes"))
        try write("edited", to: "home/demo/README.md")

        let failure = FailOnce(at: 1)
        try sandbox(writer: failure.writer).prepare()

        XCTAssertEqual(failure.count, 0)
        XCTAssertFalse(exists("home/demo/notes"))
        XCTAssertEqual(try text("home/demo/README.md"), "edited")
    }

    func testAFileInPlaceOfASampleFolderStays() throws {
        try write("a file", to: "home/demo/notes")
        try write("another", to: "home/demo/uploads")

        try sandbox().prepare()

        XCTAssertEqual(try text("home/demo/notes"), "a file")
        XCTAssertEqual(try text("home/demo/uploads"), "another")
        XCTAssertTrue(exists(".termex-demo-1"))
    }

    func testPreparingAtTheSameTimeFillsTheFolderOnce() throws {
        try addSentinel()
        let counter = FailOnce(at: .max)
        let sandbox = sandbox(writer: counter.writer)

        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            do {
                try sandbox.prepare()
            } catch {
                XCTFail("\(error)")
            }
        }

        XCTAssertEqual(counter.fileCount, 4)
        XCTAssertEqual(try text("home/demo/notes/todo.md"), "todo")
        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "mine")
    }

    func testBrowserAndTransferStartedTogetherKeepEarlierEdits() async throws {
        try addSentinel()
        try write("edited", to: "home/demo/README.md")
        let counter = FailOnce(at: .max)
        let sandbox = sandbox(writer: counter.writer)

        async let browserHome = DemoRemoteFileBrowserBackend(prepareSandbox: sandbox.prepare).homeDirectory()
        async let transferHome = DemoTransferBackend(prepareSandbox: sandbox.prepare).homeDirectory()
        let homes = try await [browserHome, transferHome]

        XCTAssertEqual(homes, [DemoServer.remoteHome, DemoServer.remoteHome])
        // The two samples that were missing and the marker.
        XCTAssertEqual(counter.fileCount, 3)
        XCTAssertEqual(try text("home/demo/README.md"), "edited")
        XCTAssertEqual(try text("home/demo/notes/todo.md"), "todo")
        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "mine")
        XCTAssertTrue(exists(".termex-demo-1"))
    }

    // MARK: - Helpers

    /// Passes writes through and fails the one with the given number.
    private final class FailOnce: @unchecked Sendable {
        private let lock = NSLock()
        private let step: Int
        private(set) var count = 0
        private(set) var fileCount = 0
        private(set) var kind = ""

        init(at step: Int) {
            self.step = step
        }

        var writer: DemoSandbox.Writer {
            let real = DemoSandbox.Writer()
            return DemoSandbox.Writer(
                createDirectory: {
                    try self.next("folder")
                    try real.createDirectory($0)
                },
                write: {
                    try self.next("file")
                    try real.write($0, $1)
                }
            )
        }

        private func next(_ kind: String) throws {
            try lock.withLock {
                count += 1
                if kind == "file" { fileCount += 1 }
                guard count == step else { return }
                self.kind = kind
                throw InjectedFailure()
            }
        }
    }

    private func sandbox(version: String = "1", writer: DemoSandbox.Writer = .init()) -> DemoSandbox {
        DemoSandbox(rootURL: root, version: version, contents: {
            DemoSandbox.Contents(
                files: [
                    (path: "home/demo/README.md", data: Data("readme".utf8)),
                    (path: "home/demo/notes/todo.md", data: Data("todo".utf8)),
                    (path: "home/demo/deploy.sh", data: Data("deploy".utf8)),
                ],
                permissions: ["home/demo/deploy.sh": 0o755],
                emptyFolders: ["home/demo/uploads", "tmp"]
            )
        }, writer: writer)
    }

    private func addSentinel() throws {
        try write("mine", to: "home/demo/uploads/mine.txt")
    }

    private func write(_ text: String, to path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func text(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    private func mode(_ path: String) throws -> Int {
        let url = root.appendingPathComponent(path)
        let values = try FileManager.default.attributesOfItem(atPath: url.path)
        return ((values[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777
    }
}
