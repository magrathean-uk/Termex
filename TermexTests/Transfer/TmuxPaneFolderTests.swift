import XCTest
@testable import Termex

final class TmuxPaneFolderTests: XCTestCase {
    private let serverID = UUID(uuidString: "AAAAAAAA-1111-2222-3333-444444444444")!

    private struct Executor: RemoteCommandExecuting {
        var output: String?

        func execute(_ command: String) async throws -> RemoteCommandResult {
            guard let output else { throw URLError(.timedOut) }
            return RemoteCommandResult(stdout: Data(output.utf8), stderr: Data(), exitStatus: 0)
        }
    }

    private func answer(_ folder: String) -> String {
        "Welcome\n__TERMEX_FOLDER__\(folder)__TERMEX_FOLDER_END__"
    }

    func testFolderIsReadFromBetweenTheMarkers() async {
        let folder = await TmuxPaneFolder.current(serverID: serverID, executor: Executor(output: answer("/srv/caf\u{E9} 1")))
        XCTAssertEqual(folder, "/srv/caf\u{E9} 1")
    }

    func testAnUnusableAnswerIsNoFolder() async {
        for output in [nil, "", "/srv", answer(""), answer("srv"), answer("/srv\n/other")] {
            let folder = await TmuxPaneFolder.current(serverID: serverID, executor: Executor(output: output))
            XCTAssertNil(folder, output ?? "no connection")
        }
    }

    /// The login shell reads the line first, and csh and fish have rules of their own.
    func testCommandIsOneQuotedLineForEveryLoginShell() {
        let command = TmuxPaneFolder.command(serverID: serverID)
        XCTAssertTrue(command.contains("aaaaaaaa-1111-2222-3333-444444444444"))
        XCTAssertFalse(command.contains(where: \.isNewline))
        XCTAssertFalse(command.contains("!"))
        XCTAssertFalse(command.contains(#"\"#))
        XCTAssertEqual(command.filter { $0 == "'" }.count, 2)
    }
}
