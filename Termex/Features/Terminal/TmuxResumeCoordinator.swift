import Foundation
import SSHCore

enum TmuxResumeMode: Equatable {
    case initial
    case reconnect
}

struct TmuxResumePresentation: Equatable {
    var title: String
    var message: String
}

struct TmuxResumeConsumeResult: Equatable {
    var attachResult: TmuxAttachResult?
    var cleanedOutput: [UInt8]
    var startupCommandFailed: Bool
    var scriptReady: Bool
    var clientEnd: TmuxClientEnd?
}

struct TmuxResumeCoordinator {
    var mode: TmuxResumeMode
    private var buffer: [UInt8] = []

    init(mode: TmuxResumeMode) {
        self.mode = mode
    }

    mutating func consume(_ output: [UInt8]) -> TmuxResumeConsumeResult {
        buffer.append(contentsOf: output)
        let resolution = TmuxAttachMonitor.resolve(buffer: buffer)
        buffer = resolution.attachResult == nil ? resolution.cleanedBuffer : []
        return TmuxResumeConsumeResult(
            attachResult: resolution.attachResult,
            cleanedOutput: resolution.cleanedBuffer,
            startupCommandFailed: resolution.startupCommandFailed,
            scriptReady: resolution.scriptReady,
            clientEnd: resolution.clientEnd
        )
    }

    mutating func timeout() -> TmuxResumePresentation {
        buffer.removeAll()
        return Self.presentation(for: .attachFailed)
    }

    static func presentation(for result: TmuxAttachResult) -> TmuxResumePresentation {
        switch result {
        case .attached:
            return TmuxResumePresentation(title: "tmux attached", message: "Resumed the saved tmux session.")
        case .created:
            return TmuxResumePresentation(title: "New tmux session", message: "Started a new tmux session.")
        case .sessionGone:
            return TmuxResumePresentation(
                title: "tmux session not found",
                message: "The saved tmux session has ended. Start a new one or close this terminal."
            )
        case .tmuxMissing:
            return TmuxResumePresentation(title: "tmux unavailable", message: "Install tmux on this server, then reconnect.")
        case .tmuxTooOld:
            return TmuxResumePresentation(
                title: "tmux too old",
                message: "Install tmux \(TmuxSessionPlan.minimumTmuxVersion) or later on this server, then reconnect."
            )
        case .workingDirectoryMissing:
            return TmuxResumePresentation(title: "Working directory missing", message: "The saved tmux working directory was not found.")
        case .attachFailed:
            return TmuxResumePresentation(title: "tmux attach failed", message: "Termex opened a normal shell instead.")
        case .startupCommandFailed:
            return TmuxResumePresentation(title: "Startup command failed", message: "The shell opened, but the startup command returned an error.")
        }
    }
}

