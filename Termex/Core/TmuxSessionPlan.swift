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
            startupCommand: startupCommand
        )
    }
}
