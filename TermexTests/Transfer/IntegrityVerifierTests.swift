import Foundation
import XCTest
@testable import Termex

final class IntegrityVerifierTests: XCTestCase {
    private let expectedDigest = String(repeating: "abc123ab", count: 8)
    private let otherHash = String(repeating: "def456de", count: 8)

    func testVerifiedWhenRemoteHashMatches() async throws {
        let executor = MockRemoteCommandExecutor(stdout: Data("\(expectedDigest)  /tmp/file\n".utf8))
        let verifier = IntegrityVerifier(commandExecutor: executor)

        let outcome = try await verifier.verify(remotePath: "/tmp/file", expectedLocalHex: expectedDigest.uppercased())

        XCTAssertEqual(outcome, .verified)
    }

    func testMismatchIncludesBothHashes() async throws {
        let executor = MockRemoteCommandExecutor(stdout: Data("\(otherHash)  /tmp/file\n".utf8))
        let verifier = IntegrityVerifier(commandExecutor: executor)

        let outcome = try await verifier.verify(remotePath: "/tmp/file", expectedLocalHex: expectedDigest)

        XCTAssertEqual(outcome, .mismatch(local: expectedDigest, remote: otherHash))
    }

    func testFilenameEscapesDoNotChangeTheDigest() async throws {
        let executor = MockRemoteCommandExecutor(stdout: Data("\\\(expectedDigest)  /tmp/with\\\\backslash\n".utf8))
        let verifier = IntegrityVerifier(commandExecutor: executor)

        let outcome = try await verifier.verify(remotePath: "/tmp/with\\backslash", expectedLocalHex: expectedDigest)

        XCTAssertEqual(outcome, .verified)
    }

    func testFailedOrMalformedHashCommandHasNoDigest() async throws {
        let cases = [
            MockRemoteCommandExecutor(stdout: Data("\(expectedDigest)  /tmp/file\n".utf8), exitStatus: 1),
            MockRemoteCommandExecutor(stdout: Data("Command disabled\n".utf8)),
        ]
        for executor in cases {
            let verifier = IntegrityVerifier(commandExecutor: executor)
            let outcome = try await verifier.verify(remotePath: "/tmp/file", expectedLocalHex: expectedDigest)
            XCTAssertEqual(outcome, .toolUnavailable)
        }
    }

    func testEscapesSingleQuotesInRemotePath() async throws {
        let executor = MockRemoteCommandExecutor(stdout: Data("\(expectedDigest)  /tmp/a'b\n".utf8))
        let verifier = IntegrityVerifier(commandExecutor: executor)

        _ = try await verifier.verify(remotePath: "/tmp/a'b", expectedLocalHex: expectedDigest)

        XCTAssertTrue(executor.commands.first?.contains("'/tmp/a'\"'\"'b'") == true)
    }
}

private final class MockRemoteCommandExecutor: RemoteCommandExecuting, @unchecked Sendable {
    var commands: [String] = []
    let stdout: Data
    let exitStatus: Int32

    init(stdout: Data, exitStatus: Int32 = 0) {
        self.stdout = stdout
        self.exitStatus = exitStatus
    }

    func execute(_ command: String) async throws -> RemoteCommandResult {
        commands.append(command)
        return RemoteCommandResult(stdout: stdout, stderr: Data(), exitStatus: exitStatus)
    }
}
