import Foundation
import SSHCore

extension ServerProfile {
    /// `startupCommands` are the ones that can run as they are. Only a connection that attaches to
    /// tmux needs this.
    func tmuxSessionConfig(startupCommands: [String], terminalIsUTF8: Bool) -> TmuxSessionConfig {
        TmuxSessionConfig(
            id: id,
            name: name,
            username: username,
            hostname: hostname,
            workingDirectory: tmuxWorkingDirectory,
            startupCommand: StartupCommandPlan.joinCommands(startupCommands),
            environment: StartupCommandPlan.environmentDictionary(from: environmentVariables),
            terminalIsUTF8: terminalIsUTF8
        )
    }
}
