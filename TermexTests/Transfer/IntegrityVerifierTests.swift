import Foundation
import SSHCore
import XCTest
@testable import Termex

final class IntegrityVerifierTests: XCTestCase {
    private let expectedDigest = String(repeating: "abc123ab", count: 8)
    private let otherHash = String(repeating: "def456de", count: 8)

    func testHashOutputDecidesTheOutcome() async throws {
        let cases: [(name: String, output: String, status: Int32, expected: IntegrityVerifier.Outcome)] = [
            ("match", "\(expectedDigest)  /tmp/file\n", 0, .verified),
            ("mismatch", "\(otherHash)  /tmp/file\n", 0, .mismatch(local: expectedDigest.uppercased(), remote: otherHash)),
            ("escaped filename", "\\\(expectedDigest)  /tmp/file\n", 0, .verified),
            ("failed command", "\(expectedDigest)  /tmp/file\n", 1, .toolUnavailable),
            ("malformed output", "Command disabled\n", 0, .toolUnavailable),
        ]
        for testCase in cases {
            let executor = MockRemoteCommandExecutor(stdout: Data(testCase.output.utf8), exitStatus: testCase.status)
            let outcome = try await IntegrityVerifier(commandExecutor: executor)
                .verify(remotePath: "/tmp/file", expectedLocalHex: expectedDigest.uppercased())
            XCTAssertEqual(outcome, testCase.expected, testCase.name)
        }
    }

    func testFilenameEscapesDoNotChangeTheDigest() async throws {
        let executor = MockRemoteCommandExecutor(stdout: Data("\\\(expectedDigest)  /tmp/with\\\\backslash\n".utf8))
        let verifier = IntegrityVerifier(commandExecutor: executor)

        let outcome = try await verifier.verify(remotePath: "/tmp/with\\backslash", expectedLocalHex: expectedDigest)

        XCTAssertEqual(outcome, .verified)
    }

    func testEscapesSingleQuotesInRemotePath() async throws {
        let executor = MockRemoteCommandExecutor(stdout: Data("\(expectedDigest)  /tmp/a'b\n".utf8))
        let verifier = IntegrityVerifier(commandExecutor: executor)

        _ = try await verifier.verify(remotePath: "/tmp/a'b", expectedLocalHex: expectedDigest)

        XCTAssertTrue(executor.commands.first?.contains("'/tmp/a'\"'\"'b'") == true)
    }

    func testCanVerifyNeedsAHashToolAndAVisiblePath() async throws {
        let sha256sum = "test -r '/srv/a'\"'\"'b' && sha256sum /dev/null"
        // macOS has shasum only.
        let shasum = "test -r '/srv/a'\"'\"'b' && shasum -a 256 /dev/null"
        let cases: [(exitStatuses: [Int32], expected: Bool, commands: [String])] = [
            ([0], true, [sha256sum]),
            ([127, 0], true, [sha256sum, shasum]),
            ([127, 127], false, [sha256sum, shasum]),
        ]
        for (exitStatuses, expected, commands) in cases {
            let executor = MockRemoteCommandExecutor(stdout: Data(), exitStatuses: exitStatuses)

            let canVerify = try await IntegrityVerifier(commandExecutor: executor).canVerify(remotePath: "/srv/a'b")

            XCTAssertEqual(canVerify, expected, "Exit statuses \(exitStatuses)")
            XCTAssertEqual(executor.commands, commands, "Exit statuses \(exitStatuses)")
        }
    }

    func testStartOfAGrownFileIsHashedAndMissingHeadIsNotAMismatch() async throws {
        let executor = MockRemoteCommandExecutor(stdout: Data("\(expectedDigest)  -\n".utf8))
        let outcome = try await IntegrityVerifier(commandExecutor: executor)
            .verify(remotePath: "/var/log/app.log", expectedLocalHex: expectedDigest, firstBytes: 42)
        XCTAssertEqual(outcome, .verified)
        XCTAssertTrue(executor.commands.first?.hasPrefix("head -c 42 -- '/var/log/app.log'") == true)

        let emptyDigest = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let withoutHead = MockRemoteCommandExecutor(stdout: Data("\(emptyDigest)  -\n".utf8))
        let unknown = try await IntegrityVerifier(commandExecutor: withoutHead)
            .verify(remotePath: "/var/log/app.log", expectedLocalHex: expectedDigest, firstBytes: 42)
        XCTAssertEqual(unknown, .toolUnavailable)
    }

    func testAccountThatMayNotRunCommandsHasNoHashTool() async throws {
        let refusing = IntegrityVerifier(commandExecutor: ThrowingExecutor(error: SSHRequestRefusedError.command))
        let outcome = try await refusing.verify(remotePath: "/srv/a", expectedLocalHex: expectedDigest)
        XCTAssertEqual(outcome, .toolUnavailable)
        let whenRefused = try await refusing.canVerify(remotePath: "/srv/a")
        XCTAssertFalse(whenRefused)

        // Such an account can also accept the command and never answer.
        let silent = IntegrityVerifier(commandExecutor: ThrowingExecutor(error: SSHCoreError.timeout))
        let whenSilent = try await silent.canVerify(remotePath: "/srv/a")
        XCTAssertFalse(whenSilent)
    }
}

private struct ThrowingExecutor: RemoteCommandExecuting {
    let error: any Error

    func execute(_ command: String) async throws -> RemoteCommandResult {
        throw error
    }
}

private final class MockRemoteCommandExecutor: RemoteCommandExecuting, @unchecked Sendable {
    var commands: [String] = []
    let stdout: Data
    /// One for each call in order. The last one also answers every later call.
    let exitStatuses: [Int32]

    init(stdout: Data, exitStatuses: [Int32]) {
        self.stdout = stdout
        self.exitStatuses = exitStatuses
    }

    convenience init(stdout: Data, exitStatus: Int32 = 0) {
        self.init(stdout: stdout, exitStatuses: [exitStatus])
    }

    func execute(_ command: String) async throws -> RemoteCommandResult {
        let exitStatus = exitStatuses[min(commands.count, exitStatuses.count - 1)]
        commands.append(command)
        return RemoteCommandResult(stdout: stdout, stderr: Data(), exitStatus: exitStatus)
    }
}
