import XCTest
@testable import Termex

final class LocalTerminalSessionTests: XCTestCase {
    func testBuiltinsStayInsideSandboxRoot() throws {
        let root = try makeRoot()
        let shell = LocalTerminalSession(rootURL: root, username: "tester")

        XCTAssertTrue(shell.execute("pwd").contains("~"))
        XCTAssertTrue(shell.execute("mkdir logs").isEmpty)
        XCTAssertTrue(shell.execute("cd logs").isEmpty)
        XCTAssertEqual(shell.currentDirectoryPath, "~/logs")
        XCTAssertTrue(shell.execute("touch today.txt").isEmpty)
        XCTAssertTrue(shell.execute("ls").contains("today.txt"))

        let outside = shell.execute("cd ../../..")

        XCTAssertTrue(outside.contains("stays inside the local sandbox"))
        XCTAssertEqual(shell.currentDirectoryPath, "~/logs")
    }

    func testCatEchoEnvDateWhoamiAndClear() throws {
        let root = try makeRoot()
        let shell = LocalTerminalSession(rootURL: root, username: "tester")
        try Data("hello\n".utf8).write(to: root.appendingPathComponent("note.txt"))

        XCTAssertEqual(shell.execute("cat note.txt"), "hello\n")
        XCTAssertEqual(shell.execute("echo hello world"), "hello world\n")
        XCTAssertTrue(shell.execute("env").contains("HOME="))
        XCTAssertTrue(shell.execute("date").contains("\n"))
        XCTAssertEqual(shell.execute("whoami"), "tester\n")
        XCTAssertEqual(shell.execute("clear"), "\u{1B}[2J\u{1B}[H")
    }

    func testCatReportsAFailedFileInItsPlaceAndReadsTheOthers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let shell = LocalTerminalSession(rootURL: root, username: "tester")
        try Data("one\n".utf8).write(to: root.appendingPathComponent("a.txt"))
        try Data("three\n".utf8).write(to: root.appendingPathComponent("c.txt"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("dir"), withIntermediateDirectories: true)

        XCTAssertEqual(
            shell.execute("cat a.txt b.txt c.txt"),
            "one\ntermex-local: b.txt: no such file\nthree\n"
        )
        XCTAssertEqual(shell.execute("cat a.txt dir"), "one\ntermex-local: dir: is a directory\n")
        XCTAssertEqual(
            shell.execute("cat a.txt ../../x"),
            "one\ntermex-local: path stays inside the local sandbox\n"
        )
        XCTAssertEqual(shell.execute("cat b.txt"), "termex-local: b.txt: no such file\n")
        XCTAssertEqual(shell.execute("cat"), "termex-local: cat: missing operand\n")
    }

    func testRmDoesNotRemoveDirectories() throws {
        let root = try makeRoot()
        let shell = LocalTerminalSession(rootURL: root, username: "tester")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("dir"), withIntermediateDirectories: true)

        let output = shell.execute("rm dir")

        XCTAssertTrue(output.contains("is a directory"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("dir").path))
    }

    func testTouchReportsAMissingParent() throws {
        let root = try makeRoot()
        let shell = LocalTerminalSession(rootURL: root, username: "tester")
        try Data("note".utf8).write(to: root.appendingPathComponent("note.txt"))

        XCTAssertEqual(shell.execute("touch absent/item"), "termex-local: ~/absent: no such directory\n")
        XCTAssertEqual(shell.execute("touch note.txt/item"), "termex-local: ~/note.txt: no such directory\n")

        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("absent").path))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("note.txt")), Data("note".utf8))
    }

    func testTouchReportsAFileThatCannotBeCreated() throws {
        let root = try makeRoot()
        let shell = LocalTerminalSession(rootURL: root, username: "tester")
        let folder = root.appendingPathComponent("readonly")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        let output = shell.execute("touch readonly/item")

        XCTAssertTrue(output.hasPrefix("termex-local: "), output)
        XCTAssertTrue(output.contains("permission"), output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("item").path))
    }

    func testTouchCreatesAnEmptyFileAndKeepsAnExistingOne() throws {
        let root = try makeRoot()
        let shell = LocalTerminalSession(rootURL: root, username: "tester")
        let existing = root.appendingPathComponent("note.txt")
        try Data("note".utf8).write(to: existing)
        let old = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: existing.path)

        XCTAssertEqual(shell.execute("touch new.txt note.txt"), "")

        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("new.txt")), Data())
        XCTAssertEqual(try Data(contentsOf: existing), Data("note".utf8))
        let modified = try FileManager.default.attributesOfItem(atPath: existing.path)[.modificationDate] as? Date
        XCTAssertGreaterThan(try XCTUnwrap(modified), old)
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TermexLocalTerminalTests")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
