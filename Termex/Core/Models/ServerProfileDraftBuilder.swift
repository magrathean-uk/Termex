import Foundation

struct ServerProfileDraftBuilder {
    enum JumpHost {
        case direct
        case existing(UUID?)
        case custom(JumpHostFields)
    }

    struct JumpHostFields {
        var name: String
        var hostname: String
        var port: String
        var username: String
        var password: String
        var authMode: AuthMode
        var selectedKeyIDs: [String]
        var selectedCertificateIDs: [UUID]
        var identitiesOnly: Bool
    }

    var name: String
    var hostname: String
    var port: String
    var username: String
    var password: String
    var authMode: AuthMode
    var selectedKeyIDs: [String]
    var selectedCertificateIDs: [UUID]
    var identitiesOnly: Bool
    var portForwards: [PortForwardConfig]
    var jumpHost: JumpHost
    var usePersistentTmux: Bool = false
    var tmuxWorkingDirectory: String = ""
    var startupCommand: String = ""
    var startupSnippetIDs: [UUID] = []
    var startupSnippetCommands: [String] = []
    var environmentVariables: [ServerEnvironmentVariable] = []
    var connectionTransport: ConnectionTransport = .ssh
    var terminalTypeOverride: String?
    var textEncoding: TerminalTextEncoding?
    var mouseReportingOverride: Bool?
    var optionAsMetaOverride: Bool?
    var deleteSendsBackspaceOverride: Bool?
    var forceLineModeOverride: Bool?
    var allowClipboardWritingOverride: Bool?
    var closeOnDisconnectOverride: Bool?
    var keepAliveIntervalOverride: Int?
    var sshfpCheckOverride: Bool?
    var agentForwardingOverride: Bool?
    var configForwards: [PortForwardConfig] = []

    /// The first-run setup keeps the ticked keys as sets, which have no order. The keys are offered to the server in
    /// the saved order, so both the server and its jump host get the order of the list.
    func orderingKeys(listed: [String]) -> Self {
        func ordered(_ ids: [String]) -> [String] {
            ServerKeySelection.ordered(Set(ids), stored: [], listed: listed)
        }
        var builder = self
        builder.selectedKeyIDs = ordered(selectedKeyIDs)
        if case var .custom(fields) = jumpHost {
            fields.selectedKeyIDs = ordered(fields.selectedKeyIDs)
            builder.jumpHost = .custom(fields)
        }
        return builder
    }

    func makeDraft() -> OnboardingServerDraft? {
        let trimmedHost = hostname.trimmedForDraft
        let trimmedUser = username.trimmedForDraft
        // A local profile has no remote endpoint, so it may be saved without a host or login.
        guard connectionTransport == .local || (!trimmedHost.isEmpty && !trimmedUser.isEmpty) else { return nil }

        let trimmedTmux = tmuxWorkingDirectory.trimmedForDraft
        return OnboardingServerDraft(
            name: name.trimmedForDraft,
            hostname: trimmedHost,
            port: Int(port.trimmedForDraft) ?? 22,
            username: trimmedUser,
            password: password,
            authMode: authMode,
            preferredKeyIDs: selectedKeyIDs,
            preferredCertificateIDs: selectedCertificateIDs,
            identitiesOnly: identitiesOnly,
            portForwards: portForwards,
            jumpHostID: existingJumpHostID,
            usePersistentTmux: usePersistentTmux,
            tmuxWorkingDirectory: trimmedTmux.isEmpty ? nil : trimmedTmux,
            startupCommand: startupCommand,
            startupSnippetIDs: startupSnippetIDs,
            startupSnippetCommands: startupSnippetCommands,
            environmentVariables: environmentVariables,
            connectionTransport: connectionTransport,
            terminalTypeOverride: terminalTypeOverride,
            textEncoding: textEncoding,
            mouseReportingOverride: mouseReportingOverride,
            optionAsMetaOverride: optionAsMetaOverride,
            deleteSendsBackspaceOverride: deleteSendsBackspaceOverride,
            forceLineModeOverride: forceLineModeOverride,
            allowClipboardWritingOverride: allowClipboardWritingOverride,
            closeOnDisconnectOverride: closeOnDisconnectOverride,
            keepAliveIntervalOverride: keepAliveIntervalOverride,
            sshfpCheckOverride: sshfpCheckOverride,
            agentForwardingOverride: agentForwardingOverride,
            configForwards: configForwards,
            customJumpHost: customJumpHost
        )
    }

    private var existingJumpHostID: UUID? {
        if case let .existing(id) = jumpHost { return id }
        return nil
    }

    private var customJumpHost: OnboardingJumpHostDraft? {
        guard case let .custom(fields) = jumpHost else { return nil }
        return OnboardingJumpHostDraft(
            name: fields.name.trimmedForDraft,
            hostname: fields.hostname.trimmedForDraft,
            port: Int(fields.port.trimmedForDraft) ?? 22,
            username: fields.username.trimmedForDraft,
            password: fields.password,
            authMode: fields.authMode,
            preferredKeyIDs: fields.selectedKeyIDs,
            preferredCertificateIDs: fields.selectedCertificateIDs,
            identitiesOnly: fields.identitiesOnly
        )
    }
}

private extension String {
    var trimmedForDraft: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
