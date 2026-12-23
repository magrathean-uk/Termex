import Foundation
import AgentKit
import SSHCore

struct RemoteCommandResult: Equatable, Sendable {
    let stdout: Data
    let stderr: Data
    let exitStatus: Int32
}

protocol RemoteCommandExecuting: Sendable {
    func execute(_ command: String) async throws -> RemoteCommandResult
    func execute(_ command: String, timeout: TimeInterval) async throws -> RemoteCommandResult
}

extension RemoteCommandExecuting {
    /// Executors that cannot honor a timeout fall back to the plain call.
    func execute(_ command: String, timeout: TimeInterval) async throws -> RemoteCommandResult {
        try await execute(command)
    }
}

struct UnavailableRemoteCommandExecutor: RemoteCommandExecuting {
    func execute(_ command: String) async throws -> RemoteCommandResult {
        RemoteCommandResult(stdout: Data(), stderr: Data(), exitStatus: 127)
    }
}

struct SSHRemoteCommandExecutor: RemoteCommandExecuting {
    let client: SSHClient
    let host: SSHHost
    let auth: SSHAuthentication
    var proxyHops: [SSHProxyHop] = []
    var forwardAgent = false
    var agentProvider: AgentIdentityProvider?
    var keepAliveInterval: TimeInterval?

    func execute(_ command: String) async throws -> RemoteCommandResult {
        try await execute(command, timeout: 15)
    }

    func execute(_ command: String, timeout: TimeInterval) async throws -> RemoteCommandResult {
        let result = try await client.executeCommand(
            command,
            on: host,
            auth: auth,
            proxyHops: proxyHops,
            forwardAgent: forwardAgent,
            agentProvider: agentProvider,
            keepAliveInterval: keepAliveInterval,
            timeout: timeout
        )
        return RemoteCommandResult(
            stdout: result.stdout,
            stderr: result.stderr,
            exitStatus: result.exitStatus
        )
    }
}

struct IntegrityVerifier: Sendable {
    enum Outcome: Equatable, Sendable {
        case verified
        case mismatch(local: String, remote: String)
        case toolUnavailable
    }

    let commandExecutor: any RemoteCommandExecuting

    init(commandExecutor: any RemoteCommandExecuting = UnavailableRemoteCommandExecutor()) {
        self.commandExecutor = commandExecutor
    }

    /// Remote hashing time scales with file size; a fixed 15 s deadline fails
    /// fully-transferred multi-GB uploads at the verification step.
    static func timeout(forSizeBytes bytes: UInt64?) -> TimeInterval {
        guard let bytes else { return 15 }
        // The size can come from the server, so the wait has an upper limit.
        return min(15 + TimeInterval(bytes / (50 * 1024 * 1024)), 3_600)
    }

    /// `firstBytes` limits the check to the start of the remote file.
    func verify(
        remotePath: String,
        expectedLocalHex: String,
        expectedSizeBytes: UInt64? = nil,
        firstBytes: UInt64? = nil
    ) async throws -> Outcome {
        let escapedPath = ShellQuoting.quote(remotePath)
        let command: String
        if let firstBytes {
            // Only the part that was downloaded, for a file that has grown since.
            let start = "head -c \(firstBytes) -- \(escapedPath) 2>/dev/null"
            command = "\(start) | sha256sum 2>/dev/null || \(start) | shasum -a 256 2>/dev/null"
        } else {
            command = "sha256sum -- \(escapedPath) 2>/dev/null || shasum -a 256 -- \(escapedPath) 2>/dev/null"
        }
        let result: RemoteCommandResult
        do {
            result = try await commandExecutor.execute(
                command,
                timeout: Self.timeout(forSizeBytes: expectedSizeBytes)
            )
        } catch is SSHRequestRefusedError {
            // An account for file transfers only.
            return .toolUnavailable
        }
        guard result.exitStatus == 0,
              let output = String(data: result.stdout, encoding: .utf8),
              let token = output.split(whereSeparator: \.isWhitespace).first
        else {
            return .toolUnavailable
        }
        // GNU sha256sum and Perl shasum prefix the digest with a backslash
        // when the filename in their output needs escaping.
        let digest = token.first == "\\" ? token.dropFirst() : token
        guard digest.utf8.count == 64, digest.utf8.allSatisfy({ byte in
            (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
        }) else {
            return .toolUnavailable
        }
        let remoteHex = String(digest)
        // Without `head`, the tool hashes no bytes at all and still succeeds.
        if firstBytes != nil, remoteHex.lowercased() == Self.digestOfNothing {
            return .toolUnavailable
        }
        if remoteHex.lowercased() == expectedLocalHex.lowercased() {
            return .verified
        }
        return .mismatch(local: expectedLocalHex, remote: remoteHex)
    }

    private static let digestOfNothing = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    /// Whether `verify` can work for this path. The server needs a hash tool,
    /// and its shell has to see the path that SFTP shows.
    func canVerify(remotePath: String) async throws -> Bool {
        do {
            for tool in ["sha256sum", "shasum -a 256"] {
                let result = try await commandExecutor.execute(
                    "test -r \(ShellQuoting.quote(remotePath)) && \(tool) /dev/null",
                    timeout: 5
                )
                if result.exitStatus == 0 { return true }
            }
        } catch is SSHRequestRefusedError {
            return false
        } catch SSHCoreError.timeout {
            // An account for file transfers only can also take the command and never answer it.
            return false
        }
        return false
    }
}
