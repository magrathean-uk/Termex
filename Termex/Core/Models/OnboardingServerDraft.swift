import Foundation

struct OnboardingJumpHostDraft: Equatable {
    var name: String
    var hostname: String
    var port: Int
    var username: String
    var password: String
    var authMode: AuthMode
    var preferredKeyIDs: [String]
    var preferredCertificateIDs: [UUID]
    var identitiesOnly: Bool
}

struct OnboardingServerDraft: Equatable {
    var name: String
    var hostname: String
    var port: Int
    var username: String
    var password: String
    var authMode: AuthMode
    var preferredKeyIDs: [String]
    var preferredCertificateIDs: [UUID]
    var identitiesOnly: Bool
    var portForwards: [PortForwardConfig]
    var jumpHostID: UUID?
    var usePersistentTmux: Bool = false
    var tmuxWorkingDirectory: String? = nil
    var startupCommand: String = ""
    var startupSnippetIDs: [UUID] = []
    var startupSnippetCommands: [String] = []
    var environmentVariables: [ServerEnvironmentVariable] = []
    var connectionTransport: ConnectionTransport = .ssh
    var terminalTypeOverride: String? = nil
    var textEncoding: TerminalTextEncoding? = nil
    var mouseReportingOverride: Bool? = nil
    var optionAsMetaOverride: Bool? = nil
    var deleteSendsBackspaceOverride: Bool? = nil
    var forceLineModeOverride: Bool? = nil
    var allowClipboardWritingOverride: Bool? = nil
    var closeOnDisconnectOverride: Bool? = nil
    var keepAliveIntervalOverride: Int? = nil
    var sshfpCheckOverride: Bool? = nil
    var agentForwardingOverride: Bool? = nil
    /// The forwards that the last applied SSH config entry offered. One that is not in `portForwards` was removed.
    var configForwards: [PortForwardConfig] = []
    var customJumpHost: OnboardingJumpHostDraft?
}

enum OnboardingSSHProbeStatus: Equatable {
    case idle
    case testing
    case success(String)
    case failure(String)

    var isTesting: Bool {
        if case .testing = self {
            return true
        }
        return false
    }
}
