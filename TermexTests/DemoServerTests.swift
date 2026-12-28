import SSHCore
import SwiftData
import XCTest
@testable import Termex

final class DemoServerTests: XCTestCase {
    func testRemotePathsMapIntoSandbox() throws {
        let sandbox = try makeSandbox()
        let home = sandbox.homeURL.standardizedFileURL
        XCTAssertEqual(try sandbox.localURL(forRemotePath: "~"), home)
        XCTAssertEqual(try sandbox.localURL(forRemotePath: "."), home)
        XCTAssertEqual(try sandbox.localURL(forRemotePath: "README.md"), home.appendingPathComponent("README.md"))
        XCTAssertEqual(try sandbox.localURL(forRemotePath: "/home/demo/notes"), home.appendingPathComponent("notes"))
        XCTAssertThrowsError(try sandbox.localURL(forRemotePath: "/../../etc"))
        XCTAssertEqual(sandbox.remotePath(for: home.appendingPathComponent("logs")), "/home/demo/logs")
    }

    func testShellWritesFilesTheBrowserCanSee() async throws {
        let sandbox = try makeSandbox()
        let shell = LocalTerminalSession(
            rootURL: sandbox.rootURL,
            homeURL: sandbox.homeURL,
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

        let names = try await DemoRemoteFileBrowserBackend(sandbox: sandbox).listDirectory("~").map(\.filename)
        XCTAssertTrue(names.contains("hello.txt"))
        XCTAssertFalse(names.contains { $0.hasPrefix(".termex-demo") })
    }

    func testBrowserBackendEditsRenamesAndDeletes() async throws {
        let backend = DemoRemoteFileBrowserBackend(sandbox: try makeSandbox())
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
        let backend = DemoTransferBackend(sandbox: try makeSandbox())
        let scratch = try makeOwnedFolder()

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
        let sandbox = try makeSandbox()
        let folder = try makeOwnedFolder()
        let destinationFolder = folder.appendingPathComponent("Downloads", isDirectory: true)
        let engine = TransferEngine(
            serverID: "demo-engine-test",
            host: SSHHost(hostname: DemoServer.hostname, username: DemoServer.username),
            auth: .none,
            modelContext: container.mainContext,
            backendFactory: { _ in DemoTransferBackend(sandbox: sandbox) },
            livenessGuard: LivenessGuard(),
            downloadRoots: [destinationFolder],
            downloadStagingRoot: folder.appendingPathComponent("Staging", isDirectory: true)
        )
        addTeardownBlock {
            await engine.shutDown()
            await engine.waitUntilStopped()
            withExtendedLifetime(container) {}
        }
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
        // The app saves to Documents/Downloads. The test uses the same layout
        // in its own folder and only looks at the real one.
        XCTAssertEqual(registry.downloadRoots.first, TransferEngine.downloadsFolder)
        XCTAssertEqual(TransferEngine.downloadsFolder.pathComponents.suffix(2), ["Documents", "Downloads"])
        let realFile = TransferEngine.downloadsFolder.appendingPathComponent("todo.md")
        let realFileBefore = fileState(realFile)

        let sandbox = try makeSandbox()
        let folder = try makeOwnedFolder()
        let downloads = folder.appendingPathComponent("Documents/Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let unrelated = downloads.appendingPathComponent("unrelated.md")
        try Data("keep".utf8).write(to: unrelated)
        registry.downloadRoots = [downloads]
        registry.downloadStagingRoot = folder.appendingPathComponent("Staging", isDirectory: true)
        registry.demoBackend = { _ in DemoTransferBackend(sandbox: sandbox) }
        addTeardownBlock {
            await registry.stopAndRemoveAllEngines()
            withExtendedLifetime(container) {}
        }
        let engine = registry.engine(
            forServerID: UUID().uuidString,
            host: SSHHost(hostname: DemoServer.hostname, username: DemoServer.username),
            auth: .none,
            modelContext: container.mainContext
        )
        // A download lands directly in Downloads under its remote name.
        let destination = downloads.appendingPathComponent("todo.md")

        engine.enqueueDownload(remotePath: "/home/demo/notes/todo.md", to: destination)
        let deadline = Date().addingTimeInterval(10)
        while engine.recent.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let record = try XCTUnwrap(engine.recent.first, "active: \(engine.active.map { "\($0.state)" })")
        XCTAssertEqual(record.state, .completedVerified, record.failureReason ?? "")
        XCTAssertEqual(record.localPath, destination.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.localPath))
        XCTAssertEqual(try String(contentsOf: unrelated, encoding: .utf8), "keep")
        XCTAssertEqual(fileState(realFile), realFileBefore)
    }

    /// Sandboxes used at the same time, and one after the other, must not reach
    /// each other, the app's own sandbox or a file beside them.
    func testSandboxesInParallelLeaveOtherFilesAlone() async throws {
        let folder = try makeOwnedFolder()
        let sentinel = folder.appendingPathComponent("sentinel.txt")
        try Data("keep".utf8).write(to: sentinel)
        let appRootBefore = fileState(DemoSandbox.app.rootURL)
        let appBackupsBefore = fileState(DemoSandbox.app.homeURL.appendingPathComponent("backups"))

        for round in 1...2 {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 1...4 {
                    let sandbox = DemoSandbox(rootURL: folder.appendingPathComponent("\(round)-\(index)/root", isDirectory: true))
                    group.addTask {
                        let session = DemoServer.makeTerminalSession(in: sandbox)
                        try await session.send("echo \(index) > own.txt\r./scripts/backup.sh\rrm -r notes\r")
                        await session.close()
                    }
                }
                try await group.waitForAll()
            }
        }

        for round in 1...2 {
            for index in 1...4 {
                let sandbox = DemoSandbox(rootURL: folder.appendingPathComponent("\(round)-\(index)/root", isDirectory: true))
                let own = sandbox.homeURL.appendingPathComponent("own.txt")
                XCTAssertEqual(try String(contentsOf: own, encoding: .utf8), "\(index)\n")
                let names = try await DemoRemoteFileBrowserBackend(sandbox: sandbox).listDirectory("~").map(\.filename)
                XCTAssertFalse(names.contains("notes"), "rm must reach the shell's own home")
                let backups = try FileManager.default.contentsOfDirectory(
                    atPath: sandbox.homeURL.appendingPathComponent("backups").path
                )
                let samples = DemoServerContent.files.filter { $0.0.hasPrefix("home/demo/backups/") }
                XCTAssertEqual(backups.count, samples.count + 1, "The backup must land in the shell's own home")
            }
        }
        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "keep")
        XCTAssertEqual(fileState(DemoSandbox.app.rootURL), appRootBefore)
        XCTAssertEqual(fileState(DemoSandbox.app.homeURL.appendingPathComponent("backups")), appBackupsBefore)
    }

    /// The demo files in a folder of this test, apart from those of the app.
    private func makeSandbox() throws -> DemoSandbox {
        let sandbox = DemoSandbox(rootURL: try makeOwnedFolder().appendingPathComponent("root", isDirectory: true))
        sandbox.prepare()
        return sandbox
    }

    /// Changes when the item is made, replaced, written or deleted.
    private func fileState(_ url: URL) -> [String] {
        guard let values = try? FileManager.default.attributesOfItem(atPath: url.path) else { return ["missing"] }
        return [.systemFileNumber, .size, .modificationDate].map { (key: FileAttributeKey) in "\(values[key] ?? "none")" }
    }

    private func output(_ result: LocalTerminalCommandResult) -> String {
        switch result {
        case .output(let text), .exit(let text):
            return text
        }
    }
}
