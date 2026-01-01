import Foundation

enum SSHError: Error, LocalizedError {
    case notImplemented
    case connectionFailed(String)
    case commandFailed(String)
    case parseError(String)
    case timeout

    var errorDescription: String? {
        switch self {
        case .notImplemented:
            return "SSH is not yet implemented."
        case .connectionFailed(let message):
            return "SSH connection failed: \(message)"
        case .commandFailed(let message):
            return "SSH command failed: \(message)"
        case .parseError(let message):
            return "Failed to parse response: \(message)"
        case .timeout:
            return "SSH command timed out."
        }
    }
}

protocol SSHExecuting {
    /// Run a single command on the remote host and return stdout as UTF-8 string.
    /// - Parameters:
    ///   - host: Host configuration including credentials.
    ///   - command: Shell command to execute (assumed safe).
    func execute(host: HostConfig, command: SSHCommand) async throws -> String
}

struct UnimplementedSSHExecutor: SSHExecuting {
    func execute(host: HostConfig, command: SSHCommand) async throws -> String {
        throw SSHError.notImplemented
    }
}
