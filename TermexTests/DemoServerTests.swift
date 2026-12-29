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

    private func makeDemoShell() -> LocalTerminalSession {
        LocalTerminalSession(
            rootURL: DemoServer.rootURL,
            homeURL: DemoServer.homeURL,
            username: DemoServer.username,
            shellName: "bash"
        )
    }

    func testAppendAddsToAnExistingAndANewFile() throws {
        let shell = makeDemoShell()
        let commands = DemoShellCommands()
        let file = DemoServer.homeURL.appendingPathComponent("list.txt")

        XCTAssertEqual(output(commands.run("echo one >> list.txt", in: shell)), "")
        XCTAssertEqual(try Data(contentsOf: file), Data("one\n".utf8))
        XCTAssertEqual(output(commands.run("echo two >> list.txt", in: shell)), "")
        XCTAssertEqual(try Data(contentsOf: file), Data("one\ntwo\n".utf8))
    }

    func testAppendKeepsAFileThatCannotBeRead() throws {
        let shell = makeDemoShell()
        let commands = DemoShellCommands()
        let file = DemoServer.homeURL.appendingPathComponent("locked.txt")
        try Data("original\n".utf8).write(to: file)

        XCTAssertEqual(output(commands.run("chmod 000 locked.txt", in: shell)), "")
        let text = output(commands.run("echo more >> locked.txt", in: shell))
        XCTAssertEqual(output(commands.run("chmod 644 locked.txt", in: shell)), "")

        XCTAssertTrue(text.hasPrefix("bash: locked.txt: "), text)
        XCTAssertTrue(text.contains("permission"), text)
        XCTAssertEqual(try Data(contentsOf: file), Data("original\n".utf8))
    }

    func testFailedAppendKeepsTheFile() throws {
        let shell = makeDemoShell()
        let commands = DemoShellCommands()
        let file = DemoServer.homeURL.appendingPathComponent("notes/kept.txt")
        try Data("original\n".utf8).write(to: file)

        // The file can be read, but its folder takes no new version of it.
        XCTAssertEqual(output(commands.run("chmod 555 notes", in: shell)), "")
        let text = output(commands.run("echo more >> notes/kept.txt", in: shell))
        XCTAssertEqual(output(commands.run("chmod 755 notes", in: shell)), "")

        XCTAssertTrue(text.hasPrefix("bash: notes/kept.txt: "), text)
        XCTAssertEqual(try Data(contentsOf: file), Data("original\n".utf8))
    }

    func testWritesReportAMissingParent() throws {
        let shell = makeDemoShell()
        let commands = DemoShellCommands()

        for marker in [">", ">>"] {
            XCTAssertEqual(
                output(commands.run("echo hello \(marker) absent/item", in: shell)),
                "bash: absent/item: No such file or directory\n"
            )
        }
        XCTAssertEqual(output(commands.run("touch absent/item", in: shell)), "bash: ~/absent: no such directory\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: DemoServer.homeURL.appendingPathComponent("absent").path))
    }

    func testBackupReportsWhetherItWasWritten() throws {
        let shell = makeDemoShell()
        let commands = DemoShellCommands()
        let backups = DemoServer.homeURL.appendingPathComponent("backups")
        let before = try FileManager.default.contentsOfDirectory(atPath: backups.path).sorted()

        XCTAssertEqual(output(commands.run("chmod 555 backups", in: shell)), "")
        let failed = output(commands.run("./scripts/backup.sh", in: shell))
        XCTAssertEqual(output(commands.run("chmod 755 backups", in: shell)), "")
        XCTAssertTrue(failed.hasPrefix("./scripts/backup.sh: "), failed)
        XCTAssertFalse(failed.contains("Backup complete"), failed)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backups.path).sorted(), before)

        XCTAssertTrue(output(commands.run("./scripts/backup.sh", in: shell)).contains("Backup complete"))
        let added = try FileManager.default.contentsOfDirectory(atPath: backups.path).filter { !before.contains($0) }
        XCTAssertEqual(added.count, 1)
        let archive = backups.appendingPathComponent(try XCTUnwrap(added.first))
        XCTAssertEqual(try Data(contentsOf: archive), DemoServerContent.archive(seed: 7, size: 768 * 1024))

        XCTAssertEqual(output(commands.run("rm -r backups", in: shell)), "")
        XCTAssertEqual(
            output(commands.run("./scripts/backup.sh", in: shell)),
            "./scripts/backup.sh: No such file or directory: ~/backups\n"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: backups.path))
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

    func testCopyAndMoveOntoTheSourceKeepIt() throws {
        for command in ["cp", "mv"] {
            for target in ["same", "./same", "."] {
                let (shell, root) = try makeDisposableShell()
                defer { try? FileManager.default.removeItem(at: root) }
                try write("original", to: root.appendingPathComponent("same"))

                let text = output(DemoShellCommands().run("\(command) same \(target)", in: shell))

                XCTAssertEqual(text, "\(command): 'same' and '\(target)' are the same file\n")
                XCTAssertEqual(try contents(of: root), ["same": "original"], "\(command) same \(target)")
            }
        }
    }

    func testCopyAndMoveOfAFolderOntoItselfKeepIt() throws {
        // A folder as its own target means "into it", as in a real shell.
        let feedback = [
            "folder": "'folder' cannot go into itself at 'folder'",
            "./folder": "'folder' cannot go into itself at './folder'",
            ".": "'folder' and '.' are the same file",
            "folder/new": "'folder' cannot go into itself at 'folder/new'",
        ]
        for command in ["cp", "mv"] {
            for (target, message) in feedback {
                let (shell, root) = try makeDisposableShell()
                defer { try? FileManager.default.removeItem(at: root) }
                try write("original", to: root.appendingPathComponent("folder/a.txt"))

                let text = output(DemoShellCommands().run("\(command) folder \(target)", in: shell))

                XCTAssertEqual(text, "\(command): \(message)\n")
                XCTAssertEqual(try contents(of: root), ["folder/a.txt": "original"], "\(command) folder \(target)")
            }
        }
    }

    func testCopyAndMoveDoNotReplaceAFolderThatContainsTheSource() throws {
        for command in ["cp", "mv"] {
            let (shell, root) = try makeDisposableShell()
            defer { try? FileManager.default.removeItem(at: root) }
            try write("original", to: root.appendingPathComponent("a/b/a/file.txt"))

            let text = output(DemoShellCommands().run("\(command) a/b/a .", in: shell))

            XCTAssertEqual(text, "\(command): 'a/b/a' cannot replace a folder in '.' that contains it\n")
            XCTAssertEqual(try contents(of: root), ["a/b/a/file.txt": "original"], command)
        }
    }

    func testCopyAndMoveToDistinctTargets() throws {
        for command in ["cp", "mv"] {
            let (shell, root) = try makeDisposableShell()
            defer { try? FileManager.default.removeItem(at: root) }
            let commands = DemoShellCommands()
            try write("file", to: root.appendingPathComponent("file"))
            try write("old", to: root.appendingPathComponent("existing"))
            try write("inner", to: root.appendingPathComponent("folder/a.txt"))
            try write("old", to: root.appendingPathComponent("into/folder/old.txt"))

            XCTAssertEqual(output(commands.run("\(command) file existing", in: shell)), "")
            XCTAssertEqual(output(commands.run("\(command) existing new", in: shell)), "")
            XCTAssertEqual(output(commands.run("\(command) folder into", in: shell)), "")

            var expected = ["new": "file", "into/folder/a.txt": "inner"]
            if command == "cp" {
                expected["file"] = "file"
                expected["existing"] = "file"
                expected["folder/a.txt"] = "inner"
            }
            XCTAssertEqual(try contents(of: root), expected, command)
        }
    }

    func testFailedCopyKeepsTheTarget() throws {
        let (shell, root) = try makeDisposableShell()
        defer { try? FileManager.default.removeItem(at: root) }
        let commands = DemoShellCommands()
        try write("secret", to: root.appendingPathComponent("locked"))
        try write("target", to: root.appendingPathComponent("target"))
        try write("first", to: root.appendingPathComponent("folder/a.txt"))
        try write("secret", to: root.appendingPathComponent("folder/locked"))
        try write("target", to: root.appendingPathComponent("into/folder/old.txt"))
        let before = try contents(of: root)

        XCTAssertEqual(output(commands.run("chmod 000 locked folder/locked", in: shell)), "")
        let fileText = output(commands.run("cp locked target", in: shell))
        let folderText = output(commands.run("cp folder into", in: shell))
        XCTAssertEqual(output(commands.run("chmod 644 locked folder/locked", in: shell)), "")

        XCTAssertEqual(fileText, "cp: cannot copy 'locked' to 'target': Permission denied\n")
        XCTAssertEqual(folderText, "cp: cannot copy 'folder' to 'into': Permission denied\n")
        XCTAssertEqual(try contents(of: root), before)
    }

    func testFailedMoveKeepsTheSourceAndTheTarget() throws {
        let (shell, root) = try makeDisposableShell()
        defer { try? FileManager.default.removeItem(at: root) }
        let commands = DemoShellCommands()
        try write("source", to: root.appendingPathComponent("readonly/file"))
        try write("source", to: root.appendingPathComponent("readonly/folder/a.txt"))
        try write("target", to: root.appendingPathComponent("target"))
        try write("target", to: root.appendingPathComponent("into/folder/old.txt"))
        let before = try contents(of: root)

        // Nothing can be taken out of a folder that cannot be written.
        XCTAssertEqual(output(commands.run("chmod 555 readonly", in: shell)), "")
        let fileText = output(commands.run("mv readonly/file target", in: shell))
        let folderText = output(commands.run("mv readonly/folder into", in: shell))
        XCTAssertEqual(output(commands.run("chmod 755 readonly", in: shell)), "")

        XCTAssertEqual(fileText, "mv: cannot move 'readonly/file' to 'target': Permission denied\n")
        XCTAssertEqual(folderText, "mv: cannot move 'readonly/folder' to 'into': Permission denied\n")
        XCTAssertEqual(try contents(of: root), before)
    }

    func testCopyAndMoveIntoAMissingFolderNameTheTarget() throws {
        for command in ["cp", "mv"] {
            let (shell, root) = try makeDisposableShell()
            defer { try? FileManager.default.removeItem(at: root) }
            try write("original", to: root.appendingPathComponent("file"))

            let text = output(DemoShellCommands().run("\(command) file nodir/x", in: shell))

            XCTAssertEqual(text, "\(command): No such file or directory: nodir/x\n")
            XCTAssertEqual(try contents(of: root), ["file": "original"], command)
        }
    }

    func testCopyLeavesNoHiddenFolderBehindReadOnlyFolders() throws {
        let (shell, root) = try makeDisposableShell()
        defer { try? FileManager.default.removeItem(at: root) }
        let commands = DemoShellCommands()
        try write("new", to: root.appendingPathComponent("folder/a.txt"))
        try write("old", to: root.appendingPathComponent("into/folder/readonly/old.txt"))
        XCTAssertEqual(output(commands.run("chmod 555 into/folder/readonly", in: shell)), "")

        // The replaced folder holds a read-only folder.
        XCTAssertEqual(output(commands.run("cp folder into", in: shell)), "")
        XCTAssertEqual(try contents(of: root), ["folder/a.txt": "new", "into/folder/a.txt": "new"])

        // The unfinished copy holds one.
        try write("first", to: root.appendingPathComponent("folder/readonly/b.txt"))
        try write("secret", to: root.appendingPathComponent("folder/readonly/locked"))
        XCTAssertEqual(output(commands.run("chmod 000 folder/readonly/locked", in: shell)), "")
        XCTAssertEqual(output(commands.run("chmod 555 folder/readonly", in: shell)), "")
        let text = output(commands.run("cp folder into", in: shell))
        XCTAssertEqual(output(commands.run("chmod 755 folder/readonly", in: shell)), "")

        XCTAssertEqual(text, "cp: cannot copy 'folder' to 'into': Permission denied\n")
        let left = try FileManager.default.subpathsOfDirectory(atPath: root.path)
        XCTAssertFalse(left.contains { $0.contains(".termex-demo") }, "\(left)")
    }

    /// A shell on its own temporary folder, apart from the shared demo files.
    private func makeDisposableShell() throws -> (LocalTerminalSession, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TermexDemoShellTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (LocalTerminalSession(rootURL: root), root)
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Every file below `root` with its text, hidden leftovers included.
    private func contents(of root: URL) throws -> [String: String] {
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
