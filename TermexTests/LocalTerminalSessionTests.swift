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

    func testRmDoesNotRemoveDirectories() throws {
        let root = try makeRoot()
        let shell = LocalTerminalSession(rootURL: root, username: "tester")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("dir"), withIntermediateDirectories: true)

        let output = shell.execute("rm dir")

        XCTAssertTrue(output.contains("is a directory"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("dir").path))
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TermexLocalTerminalTests")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
