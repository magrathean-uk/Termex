import Foundation
import XCTest
@testable import Termex

final class IntegrityVerifierTests: XCTestCase {
    func testVerifiedWhenRemoteHashMatches() async throws {
        let executor = MockRemoteCommandExecutor(stdout: Data("abc123  /tmp/file\n".utf8))
        let verifier = IntegrityVerifier(commandExecutor: executor)

        let outcome = try await verifier.verify(remotePath: "/tmp/file", expectedLocalHex: "ABC123")

        XCTAssertEqual(outcome, .verified)
    }

    func testMismatchIncludesBothHashes() async throws {
        let executor = MockRemoteCommandExecutor(stdout: Data("def456  /tmp/file\n".utf8))
        let verifier = IntegrityVerifier(commandExecutor: executor)

        let outcome = try await verifier.verify(remotePath: "/tmp/file", expectedLocalHex: "abc123")

        XCTAssertEqual(outcome, .mismatch(local: "abc123", remote: "def456"))
    }

    func testEscapesSingleQuotesInRemotePath() async throws {
        let executor = MockRemoteCommandExecutor(stdout: Data("abc123  /tmp/a'b\n".utf8))
        let verifier = IntegrityVerifier(commandExecutor: executor)

        _ = try await verifier.verify(remotePath: "/tmp/a'b", expectedLocalHex: "abc123")

        XCTAssertTrue(executor.commands.first?.contains("'/tmp/a'\"'\"'b'") == true)
    }
}

private final class MockRemoteCommandExecutor: RemoteCommandExecuting, @unchecked Sendable {
    var commands: [String] = []
    let stdout: Data

    init(stdout: Data) {
        self.stdout = stdout
    }

    func execute(_ command: String) async throws -> RemoteCommandResult {
        commands.append(command)
        return RemoteCommandResult(stdout: stdout, stderr: Data(), exitStatus: 0)
    }
}
