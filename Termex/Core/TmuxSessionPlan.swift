import Foundation
import SSHCore

extension ServerProfile {
    var tmuxSessionConfig: TmuxSessionConfig {
        TmuxSessionConfig(
            id: id,
            name: name,
            username: username,
            hostname: hostname,
            workingDirectory: tmuxWorkingDirectory,
            startupCommand: StartupCommandPlan.joinCommands(startupSnippetCommands + [startupCommand].compactMap { $0 }),
            environment: StartupCommandPlan.environmentDictionary(from: environmentVariables)
        )
    }
}
