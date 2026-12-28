import SSHCore
import SwiftData
import XCTest
@testable import Termex

final class DemoServerTests: XCTestCase {
    override func setUpWithError() throws {
        try? FileManager.default.removeItem(at: DemoServer.rootURL.deletingLastPathComponent())
        DemoServer.prepareSandbox()
    }

    func testRemotePathsMapIntoSandbox() throws {
        let home = DemoServer.homeURL.standardizedFileURL
        XCTAssertEqual(try DemoServer.localURL(forRemotePath: "~"), home)
        XCTAssertEqual(try DemoServer.localURL(forRemotePath: "."), home)
        XCTAssertEqual(try DemoServer.localURL(forRemotePath: "README.md"), home.appendingPathComponent("README.md"))
        XCTAssertEqual(try DemoServer.localURL(forRemotePath: "/home/demo/notes"), home.appendingPathComponent("notes"))
        XCTAssertThrowsError(try DemoServer.localURL(forRemotePath: "/../../etc"))
        XCTAssertEqual(DemoServer.remotePath(for: home.appendingPathComponent("logs")), "/home/demo/logs")
    }

    func testShellWritesFilesTheBrowserCanSee() async throws {
        let shell = LocalTerminalSession(
            rootURL: DemoServer.rootURL,
            homeURL: DemoServer.homeURL,
            username: DemoServer.username,
            shellName: "bash"
        )
        let commands = DemoShellCommands()

        XCTAssertEqual(output(commands.run("pwd", in: shell)), "~\n")
        XCTAssertTrue(output(commands.run("ls", in: shell)).contains("README.md"))
        XCTAssertEqual(output(commands.run("echo hello > hello.txt", in: shell)), "")
        XCTAssertEqual(output(commands.run("cat hello.txt", in: shell)), "hello\n")
        XCTAssertEqual(output(commands.run("whoami && hostname", in: shell)), "demo\ndemo-server\n")
        XCTAssertTrue(output(commands.run("grep ERROR logs/app.log", in: shell)).contains("upstream timeout"))
        XCTAssertTrue(output(commands.run("nosuchcommand", in: shell)).hasPrefix("bash: nosuchcommand"))
        guard case .exit = commands.run("exit", in: shell) else {
            return XCTFail("exit should end the session")
        }

        let names = try await DemoRemoteFileBrowserBackend().listDirectory("~").map(\.filename)
        XCTAssertTrue(names.contains("hello.txt"))
        XCTAssertFalse(names.contains { $0.hasPrefix(".termex-demo") })
    }

    func testHeadAndTailRefuseUnsupportedCounts() throws {
        let shell = try makeShellWithNumberedLines()
        let commands = DemoShellCommands()
        let counts = [
            ("-n -1", "-1"),
            ("-n -9223372036854775808", "-9223372036854775808"),
            ("--5", "-5"),
            ("-n two", "two"),
            ("-n 2x", "2x"),
            ("-n 99999999999999999999", "99999999999999999999"),
            ("-n -99999999999999999999", "-99999999999999999999"),
            ("-99999999999999999999", "99999999999999999999"),
        ]

        for command in ["head", "tail"] {
            for (option, count) in counts {
                XCTAssertEqual(
                    output(commands.run("\(command) \(option) lines.txt", in: shell)),
                    "\(command): invalid number of lines: '\(count)'\n",
                    "\(command) \(option)"
                )
                XCTAssertEqual(output(commands.run("whoami", in: shell)), "demo\n")
            }
            for line in ["\(command) -n", "\(command) lines.txt -n"] {
                XCTAssertEqual(
                    output(commands.run(line, in: shell)),
                    "\(command): option requires an argument -- 'n'\n",
                    line
                )
            }
            XCTAssertEqual(
                output(commands.run("\(command) -n -1 lines.txt; whoami", in: shell)),
                "\(command): invalid number of lines: '-1'\ndemo\n"
            )
        }
    }

    func testHeadAndTailKeepSupportedCounts() throws {
        let shell = try makeShellWithNumberedLines()
        let commands = DemoShellCommands()
        func lines(_ range: ClosedRange<Int>) -> String {
            range.map { "\($0)\n" }.joined()
        }

        for command in ["head", "tail"] {
            let isHead = command == "head"
            let expected = [
                ("", lines(isHead ? 1...10 : 3...12)),
                ("-n 0", ""),
                ("-0", ""),
                ("-n 3", lines(isHead ? 1...3 : 10...12)),
                ("-3", lines(isHead ? 1...3 : 10...12)),
                ("-n +3", lines(isHead ? 1...3 : 10...12)),
                ("-n 12", lines(1...12)),
                ("-n 50", lines(1...12)),
                ("-n 9223372036854775807", lines(1...12)),
            ]
            for (option, text) in expected {
                XCTAssertEqual(
                    output(commands.run("\(command) \(option) lines.txt", in: shell)),
                    text,
                    "\(command) \(option)"
                )
            }
        }
        XCTAssertEqual(output(commands.run("tail -f -n 2 lines.txt", in: shell)), lines(11...12))
    }

    func testBrowserBackendEditsRenamesAndDeletes() async throws {
        let backend = DemoRemoteFileBrowserBackend()
        let home = try await backend.homeDirectory()
        XCTAssertEqual(home, "/home/demo")

        try await backend.createDirectory(path: "/home/demo/new-folder")
        _ = try await backend.saveFile(path: "/home/demo/new-folder/a.txt", contents: Data("one".utf8))
        let loaded = try await backend.loadFile(path: "/home/demo/new-folder/a.txt")
        XCTAssertEqual(String(decoding: loaded.contents, as: UTF8.self), "one")

        try await backend.rename(oldPath: "/home/demo/new-folder/a.txt", newPath: "/home/demo/new-folder/b.txt")
        try await backend.chmod(path: "/home/demo/new-folder/b.txt", permissions: 0o600)
        let entry = try await backend.listDirectory("/home/demo/new-folder").first
        XCTAssertEqual(entry?.filename, "b.txt")
        XCTAssertEqual((entry?.attrs.permissions ?? 0) & 0o777, 0o600)

        try await backend.removeFile(path: "/home/demo/new-folder/b.txt")
        try await backend.removeDirectory(path: "/home/demo/new-folder")
        let names = try await backend.listDirectory("/home/demo").map(\.filename)
        XCTAssertFalse(names.contains("new-folder"))
    }

    func testTransferBackendRoundTripsAndVerifies() async throws {
        let backend = DemoTransferBackend()
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let downloaded = scratch.appendingPathComponent("todo.md")
        let downloadHash = try await backend.downloadFile(
            remote: "/home/demo/notes/todo.md",
            localFinal: downloaded,
            temporaryLocal: scratch.appendingPathComponent("todo.md.part"),
            resumeOffset: 0,
            progress: { _, _ in }
        )
        XCTAssertEqual(downloadHash, try DemoServer.sha256Hex(ofFileAt: downloaded))

        let upload = try await backend.uploadFile(
            local: downloaded,
            remoteFinal: "/home/demo/uploads/todo-copy.md",
            temporaryRemote: "/home/demo/uploads/.todo-copy.md.part",
            resumeOffset: 0,
            overwrite: false,
            progress: { _, _ in }
        )
        XCTAssertEqual(upload.verification, .verified)
        let copiedSize = try await backend.remoteFileSize("/home/demo/uploads/todo-copy.md")
        let originalSize = try await backend.remoteFileSize("/home/demo/notes/todo.md")
        XCTAssertEqual(copiedSize, originalSize)
        let verification = try await backend.verify(remotePath: "/home/demo/uploads/todo-copy.md", expectedLocalHex: downloadHash)
        XCTAssertEqual(verification, .verified)
    }

    func testForwardServerServesDemoPageOnLoopback() async throws {
        let port = Int.random(in: 20_000...40_000)
        let server = try XCTUnwrap(DemoForwardServer(port: port))
        defer { server.stop() }

        var body = ""
        for _ in 0..<20 where !body.contains("Demo API") {
            let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/"))
            if let (data, _) = try? await URLSession.shared.data(from: url) {
                body = String(decoding: data, as: UTF8.self)
            } else {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        XCTAssertTrue(body.contains("Demo API"))
    }

    @MainActor
    func testTransferEngineDownloadsFromDemoServer() async throws {
        let container = try ModelContainer(
            for: TransferRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let destinationFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("Downloads", isDirectory: true)
        let engine = TransferEngine(
            serverID: "demo-engine-test",
            host: SSHHost(hostname: DemoServer.hostname, username: DemoServer.username),
            auth: .none,
            modelContext: container.mainContext,
            backendFactory: { _ in DemoTransferBackend() },
            livenessGuard: LivenessGuard(),
            downloadRoots: [destinationFolder]
        )
        defer { engine.testTearDown() }
        defer { try? FileManager.default.removeItem(at: destinationFolder.deletingLastPathComponent()) }
        let destination = destinationFolder.appendingPathComponent("site-backup-2026-09-30.tar.gz")

        engine.enqueueDownload(remotePath: "/home/demo/backups/site-backup-2026-09-30.tar.gz", to: destination)
        let deadline = Date().addingTimeInterval(10)
        while engine.recent.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let record = try XCTUnwrap(engine.recent.first)
        XCTAssertEqual(record.state, .completedVerified, record.failureReason ?? "")
        XCTAssertEqual(try DemoServer.attributes(for: destination).size, 2 * 1024 * 1024)
    }

    @MainActor
    func testRegistryEngineDownloadsInDemoModeToDownloadsFolder() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: AppModeManager.demoModeDefaultsKey)
        defaults.set(true, forKey: AppModeManager.demoModeDefaultsKey)
        defer { defaults.set(previous, forKey: AppModeManager.demoModeDefaultsKey) }

        let container = try ModelContainer(
            for: TransferRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let registry = TransferEngineRegistry()
        let engine = registry.engine(
            forServerID: UUID().uuidString,
            host: SSHHost(hostname: DemoServer.hostname, username: DemoServer.username),
            auth: .none,
            modelContext: container.mainContext
        )
        defer { engine.testTearDown() }
        let downloads = TransferEngine.downloadsFolder
        // A download lands directly in Downloads under its remote name.
        let destination = downloads.appendingPathComponent("todo.md")
        try? FileManager.default.removeItem(at: destination)
        defer { try? FileManager.default.removeItem(at: destination) }

        engine.enqueueDownload(remotePath: "/home/demo/notes/todo.md", to: destination)
        let deadline = Date().addingTimeInterval(10)
        while engine.recent.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let record = try XCTUnwrap(engine.recent.first, "active: \(engine.active.map { "\($0.state)" })")
        XCTAssertEqual(record.state, .completedVerified, record.failureReason ?? "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.localPath))
    }

    /// A demo shell whose home holds `lines.txt` with the lines 1 to 12.
    private func makeShellWithNumberedLines() throws -> LocalTerminalSession {
        let text = (1...12).map { "\($0)\n" }.joined()
        try Data(text.utf8).write(to: DemoServer.homeURL.appendingPathComponent("lines.txt"))
        return LocalTerminalSession(
            rootURL: DemoServer.rootURL,
            homeURL: DemoServer.homeURL,
            username: DemoServer.username,
            shellName: "bash"
        )
    }

    private func output(_ result: LocalTerminalCommandResult) -> String {
        switch result {
        case .output(let text), .exit(let text):
            return text
        }
    }
}
