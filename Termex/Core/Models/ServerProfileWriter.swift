import ConfigKit
import Foundation
import SwiftData

enum ServerProfileWriterMode {
    case insert
    case update(ServerProfile)
}

enum ServerProfileWriterError: LocalizedError, Equatable {
    case missingHostname
    case missingUsername
    case invalidPort
    case missingPassword
    case missingKey
    case invalidPortForward
    case invalidJumpHost(String)
    case jumpHostSavedWithOtherLogin(name: String, address: String)
    case unavailableTransport(String)

    var errorDescription: String? {
        switch self {
        case .missingHostname:
            return "Hostname is required."
        case .missingUsername:
            return "Username is required."
        case .invalidPort:
            return "Port must be between 1 and 65535."
        case .missingPassword:
            return "Password is required for password authentication."
        case .missingKey:
            return "Key auth requires at least one imported key that matches this server."
        case .invalidPortForward:
            return "Port forwards need valid bind and target ports."
        case .invalidJumpHost(let message):
            return message
        case .jumpHostSavedWithOtherLogin(let name, let address):
            return "The jump host \(address) is already saved as “\(name)” with other login details. Choose that server as the jump host, or change its login details in the server list first."
        case .unavailableTransport(let message):
            return message
        }
    }
}

/// The sign-in part of a server form, to notice whether the user changed it.
struct SignInChoice: Equatable {
    private let authMode: AuthMode
    private let keyIDs: Set<String>
    private let certificateIDs: Set<UUID>
    private let identitiesOnly: Bool

    init(_ server: ServerProfile) {
        self.init(
            server.authMode, keyIDs: server.preferredKeyIDs, certificateIDs: server.preferredCertificateIDs,
            identitiesOnly: server.identitiesOnly
        )
    }

    init(_ draft: OnboardingServerDraft) {
        self.init(
            draft.authMode, keyIDs: draft.preferredKeyIDs, certificateIDs: draft.preferredCertificateIDs,
            identitiesOnly: draft.identitiesOnly
        )
    }

    /// The form does not show the key settings of a password login, so they are not the user's choice there.
    private init(_ mode: AuthMode, keyIDs: [String], certificateIDs: [UUID], identitiesOnly: Bool) {
        let usesKeys = mode != .password
        authMode = mode
        self.keyIDs = usesKeys ? Set(keyIDs) : []
        self.certificateIDs = usesKeys ? Set(certificateIDs) : []
        self.identitiesOnly = usesKeys && identitiesOnly
    }
}

private extension OnboardingServerDraft {
    /// Takes a newer sign-in choice of `server` when the user left that part of a form alone that was opened
    /// with `opened`. Another window or iCloud can have saved it meanwhile, and writing the old one back would
    /// also delete the newer password.
    mutating func keepStoredSignIn(of server: ServerProfile, openedWith opened: SignInChoice) {
        // A password that was typed and then hidden by choosing keys is not used.
        guard password.isEmpty || authMode == .key,
              SignInChoice(self) == opened, SignInChoice(server) != opened else { return }
        password = ""
        authMode = server.authMode
        preferredKeyIDs = server.preferredKeyIDs
        preferredCertificateIDs = server.preferredCertificateIDs
        identitiesOnly = server.identitiesOnly
    }
}

@MainActor
enum ServerProfileWriter {
    /// Inserts already-built profiles (Tailnet import, Quick Connect) as one batch.
    @discardableResult
    static func insertImported(
        _ profiles: [ServerProfile],
        context: ModelContext,
        commit: (ModelContext) throws -> Void = { try $0.save() }
    ) throws -> Int {
        guard !profiles.isEmpty else { return 0 }
        do {
            profiles.forEach { context.insert($0) }
            try commit(context)
            return profiles.count
        } catch {
            context.rollback()
            throw error
        }
    }

    @discardableResult
    static func save(
        _ draft: OnboardingServerDraft,
        mode: ServerProfileWriterMode,
        openedWith openedSignIn: SignInChoice? = nil,
        context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        commit: (ModelContext) throws -> Void = { try $0.save() },
        configLookup: (String) throws -> ResolvedHostConfig? = TermexArchiveImportOptions.liveConfigLookup
    ) throws -> UUID {
        switch mode {
        case .insert:
            return try insert(draft, context: context, secureStore: secureStore, commit: commit)
        case .update(let server):
            return try update(
                draft, server: server, openedSignIn: openedSignIn, context: context, secureStore: secureStore,
                commit: commit, configLookup: configLookup
            )
        }
    }

    private static func insert(
        _ draft: OnboardingServerDraft,
        context: ModelContext,
        secureStore: SecureStoreAdapter,
        commit: (ModelContext) throws -> Void
    ) throws -> UUID {
        try validate(draft, existing: nil, context: context)

        var stagedSecureIDs: [String] = []
        do {
            let passwordKeychainID = try storePasswordIfNeeded(
                password: draft.password,
                authMode: draft.authMode,
                secureStore: secureStore,
                stagedIDs: &stagedSecureIDs
            )

            let resolvedJumpHostID = try resolveJumpHostID(
                selectedID: draft.jumpHostID,
                customJumpHost: draft.customJumpHost,
                context: context,
                secureStore: secureStore,
                stagedIDs: &stagedSecureIDs
            )

            let profile = ServerProfile(
                name: normalizedRequired(draft.name),
                hostname: normalizedRequired(draft.hostname),
                port: draft.port,
                username: normalizedRequired(draft.username),
                passwordKeychainID: passwordKeychainID,
                authModeRaw: draft.authMode.rawValue,
                preferredKeyIDsData: try? JSONEncoder().encode(draft.preferredKeyIDs),
                preferredCertificateIDsData: try? JSONEncoder().encode(draft.preferredCertificateIDs),
                identitiesOnly: draft.identitiesOnly,
                portForwardsData: try? JSONEncoder().encode(draft.portForwards),
                jumpHostID: resolvedJumpHostID,
                usePersistentTmux: draft.usePersistentTmux,
                tmuxWorkingDirectory: normalizedOptional(draft.tmuxWorkingDirectory),
                startupCommand: normalizedOptional(draft.startupCommand),
                startupSnippetIDsData: try? JSONEncoder().encode(draft.startupSnippetIDs),
                startupSnippetCommandsData: try? JSONEncoder().encode(normalizedStartupCommands(draft.startupSnippetCommands)),
                environmentVariablesData: try? JSONEncoder().encode(normalizedEnvironmentVariables(draft.environmentVariables)),
                connectionTransportRaw: draft.connectionTransport == .ssh ? nil : draft.connectionTransport.rawValue,
                terminalTypeOverride: normalizedOptional(draft.terminalTypeOverride),
                textEncodingRaw: draft.textEncoding?.rawValue,
                mouseReportingOverride: draft.mouseReportingOverride,
                optionAsMetaOverride: draft.optionAsMetaOverride,
                deleteSendsBackspaceOverride: draft.deleteSendsBackspaceOverride,
                forceLineModeOverride: draft.forceLineModeOverride,
                allowClipboardWritingOverride: draft.allowClipboardWritingOverride,
                closeOnDisconnectOverride: draft.closeOnDisconnectOverride,
                keepAliveIntervalOverride: draft.keepAliveIntervalOverride,
                sshfpCheckOverride: draft.sshfpCheckOverride,
                agentForwardingOverride: draft.agentForwardingOverride
            )
            context.insert(profile)
            try validateJumpHostSelection(
                serverID: profile.id,
                selectedJumpHostID: resolvedJumpHostID,
                transport: draft.connectionTransport,
                context: context
            )
            try commit(context)
            return profile.id
        } catch {
            rollbackSecureIDs(stagedSecureIDs, secureStore: secureStore)
            context.rollback()
            throw error
        }
    }

    private static func update(
        _ form: OnboardingServerDraft,
        server: ServerProfile,
        openedSignIn: SignInChoice?,
        context: ModelContext,
        secureStore: SecureStoreAdapter,
        commit: (ModelContext) throws -> Void,
        configLookup: (String) throws -> ResolvedHostConfig?
    ) throws -> UUID {
        var draft = form
        let keepsDestination = keepsDestination(draft, of: server, configLookup: configLookup)
        // A newer password belongs to the old destination and must not be sent to a new one.
        if keepsDestination, let openedSignIn {
            draft.keepStoredSignIn(of: server, openedWith: openedSignIn)
        }
        try validate(draft, existing: server, context: context)

        let original = ServerProfileSnapshot(server)
        var stagedSecureIDs: [String] = []
        var replacedPassword: ReplacedPassword?
        var oldSecureIDsToDeleteAfterCommit: [String] = []

        do {
            let passwordKeychainID = try resolvedPasswordKeychainID(
                draft: draft,
                existingPasswordID: server.passwordKeychainID,
                keepsDestination: keepsDestination,
                secureStore: secureStore,
                stagedIDs: &stagedSecureIDs,
                replacedPassword: &replacedPassword,
                oldIDsToDeleteAfterCommit: &oldSecureIDsToDeleteAfterCommit
            )

            let resolvedJumpHostID = try resolveJumpHostID(
                selectedID: draft.jumpHostID,
                customJumpHost: draft.customJumpHost,
                context: context,
                secureStore: secureStore,
                stagedIDs: &stagedSecureIDs,
                excludingID: server.id
            )

            apply(draft, to: server, passwordKeychainID: passwordKeychainID, jumpHostID: resolvedJumpHostID)
            try validateJumpHostSelection(
                serverID: server.id,
                selectedJumpHostID: resolvedJumpHostID,
                transport: draft.connectionTransport,
                context: context
            )
            try AppDataMaintenance.commitRemovingSecrets(
                Set(oldSecureIDsToDeleteAfterCommit), in: context, secureStore: secureStore
            ) { try commit(context) }
            return server.id
        } catch {
            original.restore(to: server)
            rollbackSecureIDs(stagedSecureIDs, secureStore: secureStore)
            if let replacedPassword {
                if let previous = replacedPassword.previous {
                    try? secureStore.save(replacedPassword.id, previous)
                } else {
                    secureStore.delete(replacedPassword.id)
                }
            }
            context.rollback()
            throw error
        }
    }

    private static func validate(
        _ draft: OnboardingServerDraft,
        existing: ServerProfile?,
        context: ModelContext
    ) throws {
        if let message = draft.connectionTransport.unavailableReason() {
            throw ServerProfileWriterError.unavailableTransport(message)
        }

        if draft.connectionTransport != .local {
            guard !normalizedRequired(draft.hostname).isEmpty else {
                throw ServerProfileWriterError.missingHostname
            }
            guard !normalizedRequired(draft.username).isEmpty else {
                throw ServerProfileWriterError.missingUsername
            }
            guard (1...65_535).contains(draft.port) else {
                throw ServerProfileWriterError.invalidPort
            }

            if let missing = missingCredential(
                authMode: draft.authMode,
                hasPassword: !normalizedRequired(draft.password).isEmpty || existing?.passwordKeychainID != nil,
                hasKey: !draft.preferredKeyIDs.isEmpty
            ), !wasAlreadyMissingCredential(existing, authMode: draft.authMode) {
                throw missing
            }
        }

        for forward in draft.portForwards {
            guard (1...65_535).contains(forward.bindPort) else {
                throw ServerProfileWriterError.invalidPortForward
            }
            if forward.type != .dynamic {
                guard !normalizedRequired(forward.targetAddress).isEmpty,
                      (1...65_535).contains(forward.targetPort) else {
                    throw ServerProfileWriterError.invalidPortForward
                }
            }
        }

        if let customJumpHost = draft.customJumpHost {
            try validate(customJumpHost)
        }
        try validateJumpHostSelection(
            serverID: existing?.id,
            selectedJumpHostID: draft.jumpHostID,
            transport: draft.connectionTransport,
            context: context
        )
    }

    private static func missingCredential(
        authMode: AuthMode,
        hasPassword: Bool,
        hasKey: Bool
    ) -> ServerProfileWriterError? {
        switch authMode {
        case .password where !hasPassword:
            return .missingPassword
        case .key where !hasKey:
            return .missingKey
        case .auto where !hasPassword && !hasKey:
            return .missingPassword
        default:
            return nil
        }
    }

    /// Quick Connect, Tailnet and archive imports store servers without a
    /// credential; those must stay editable as long as the login mode is kept.
    private static func wasAlreadyMissingCredential(_ server: ServerProfile?, authMode: AuthMode) -> Bool {
        guard let server, server.connectionTransport != .local, server.authMode == authMode else { return false }
        return missingCredential(
            authMode: authMode,
            hasPassword: server.passwordKeychainID != nil,
            hasKey: !server.preferredKeyIDs.isEmpty
        ) != nil
    }

    private static func validate(_ draft: OnboardingJumpHostDraft) throws {
        guard !normalizedRequired(draft.hostname).isEmpty else {
            throw ServerProfileWriterError.missingHostname
        }
        guard !normalizedRequired(draft.username).isEmpty else {
            throw ServerProfileWriterError.missingUsername
        }
        guard (1...65_535).contains(draft.port) else {
            throw ServerProfileWriterError.invalidPort
        }

        if let missing = missingCredential(
            authMode: draft.authMode,
            hasPassword: !normalizedRequired(draft.password).isEmpty,
            hasKey: !draft.preferredKeyIDs.isEmpty
        ) {
            throw missing
        }
    }

    private static func resolveJumpHostID(
        selectedID: UUID?,
        customJumpHost: OnboardingJumpHostDraft?,
        context: ModelContext,
        secureStore: SecureStoreAdapter,
        stagedIDs: inout [String],
        excludingID: UUID? = nil
    ) throws -> UUID? {
        guard let customJumpHost else { return selectedID }

        if let saved = try savedJumpHost(
            for: customJumpHost, context: context, secureStore: secureStore, excludingID: excludingID
        ) {
            return saved.id
        }

        let host = normalizedRequired(customJumpHost.hostname)
        let username = normalizedRequired(customJumpHost.username)
        let port = customJumpHost.port
        let passwordKeychainID = try storePasswordIfNeeded(
            password: customJumpHost.password,
            authMode: customJumpHost.authMode,
            secureStore: secureStore,
            stagedIDs: &stagedIDs
        )
        let profile = ServerProfile(
            name: normalizedOptional(customJumpHost.name) ?? host,
            hostname: host,
            port: port,
            username: username,
            passwordKeychainID: passwordKeychainID,
            authModeRaw: customJumpHost.authMode.rawValue,
            preferredKeyIDsData: try? JSONEncoder().encode(customJumpHost.preferredKeyIDs),
            preferredCertificateIDsData: try? JSONEncoder().encode(customJumpHost.preferredCertificateIDs),
            identitiesOnly: customJumpHost.identitiesOnly
        )
        context.insert(profile)
        return profile.id
    }

    /// The saved server that a typed jump host stands for, or nil when there is none. Throws when it
    /// is saved with another login: the typed one would be lost, and the old one used instead.
    /// Compares hosts as the SSH config import does.
    @discardableResult
    static func savedJumpHost(
        for jumpHost: OnboardingJumpHostDraft,
        context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        excludingID: UUID? = nil
    ) throws -> ServerProfile? {
        let host = normalizedRequired(jumpHost.hostname)
        let username = normalizedRequired(jumpHost.username)
        let port = jumpHost.port
        let descriptor = FetchDescriptor<ServerProfile>(
            predicate: #Predicate { $0.port == port && $0.username == username }
        )
        let saved = try context.fetch(descriptor).filter {
            $0.id != excludingID && $0.hostname.caseInsensitiveCompare(host) == .orderedSame
        }
        guard let first = saved.first else { return nil }
        if let match = saved.first(where: { coversLogin(of: jumpHost, $0, secureStore: secureStore) }) {
            return match
        }
        throw ServerProfileWriterError.jumpHostSavedWithOtherLogin(
            name: first.displayName,
            address: "\(username)@\(host):\(port)"
        )
    }

    /// Whether a login to the saved server offers everything that was typed for the jump host.
    private static func coversLogin(
        of jumpHost: OnboardingJumpHostDraft,
        _ server: ServerProfile,
        secureStore: SecureStoreAdapter
    ) -> Bool {
        if jumpHost.authMode != .key, !normalizedRequired(jumpHost.password).isEmpty {
            guard server.authMode != .key,
                  let id = server.passwordKeychainID,
                  secureStore.read(id) == Data(jumpHost.password.utf8) else { return false }
        }
        if jumpHost.authMode != .password, !jumpHost.preferredKeyIDs.isEmpty {
            let certificateIDs = server.preferredCertificateIDs
            guard server.authMode != .password,
                  Set(jumpHost.preferredKeyIDs).isSubset(of: server.preferredKeyIDs),
                  // A server without a chosen certificate offers all that belong to its keys.
                  certificateIDs.isEmpty || Set(jumpHost.preferredCertificateIDs).isSubset(of: certificateIDs)
            else { return false }
        }
        return true
    }

    /// Whether the edited server still logs in at the same place, over the same jump host. A new
    /// name counts when ssh_config sends it elsewhere, since a connection looks the name up first.
    private static func keepsDestination(
        _ draft: OnboardingServerDraft,
        of server: ServerProfile,
        configLookup: (String) throws -> ResolvedHostConfig?
    ) -> Bool {
        guard normalizedRequired(draft.hostname) == server.hostname,
              draft.port == server.port,
              normalizedRequired(draft.username) == server.username,
              draft.customJumpHost == nil,
              draft.jumpHostID == server.jumpHostID else {
            return false
        }
        let name = normalizedRequired(draft.name)
        guard name != server.name else { return true }
        do {
            let old = try resolveSavedConfig(name: server.name, hostname: server.hostname, lookup: configLookup)
            let new = try resolveSavedConfig(name: name, hostname: server.hostname, lookup: configLookup)
            return (old?.hostName ?? server.hostname) == (new?.hostName ?? server.hostname)
                && (old?.port ?? server.port) == (new?.port ?? server.port)
                && (old?.user ?? server.username) == (new?.user ?? server.username)
                && (old?.proxyJump ?? []) == (new?.proxyJump ?? [])
        } catch {
            // Where the new name leads is unknown.
            return false
        }
    }

    private static func resolvedPasswordKeychainID(
        draft: OnboardingServerDraft,
        existingPasswordID: String?,
        keepsDestination: Bool,
        secureStore: SecureStoreAdapter,
        stagedIDs: inout [String],
        replacedPassword: inout ReplacedPassword?,
        oldIDsToDeleteAfterCommit: inout [String]
    ) throws -> String? {
        if draft.authMode == .key {
            if let existingPasswordID {
                oldIDsToDeleteAfterCommit.append(existingPasswordID)
            }
            return nil
        }

        // The identifier syncs but the password does not: a new identifier would
        // cut other devices off from the password they hold under this one. A new
        // destination needs one, or another device sends the old server's password there.
        if let existingPasswordID {
            guard !normalizedRequired(draft.password).isEmpty else { return existingPasswordID }
            guard keepsDestination else {
                let newID = try storePasswordIfNeeded(
                    password: draft.password,
                    authMode: draft.authMode,
                    secureStore: secureStore,
                    stagedIDs: &stagedIDs
                )
                oldIDsToDeleteAfterCommit.append(existingPasswordID)
                return newID
            }
            let previous = secureStore.read(existingPasswordID)
            try secureStore.save(existingPasswordID, Data(draft.password.utf8))
            replacedPassword = ReplacedPassword(id: existingPasswordID, previous: previous)
            return existingPasswordID
        }

        return try storePasswordIfNeeded(
            password: draft.password,
            authMode: draft.authMode,
            secureStore: secureStore,
            stagedIDs: &stagedIDs
        )
    }

    private static func apply(
        _ draft: OnboardingServerDraft,
        to server: ServerProfile,
        passwordKeychainID: String?,
        jumpHostID: UUID?
    ) {
        server.name = normalizedRequired(draft.name)
        server.hostname = normalizedRequired(draft.hostname)
        server.port = draft.port
        server.username = normalizedRequired(draft.username)
        server.passwordKeychainID = passwordKeychainID
        server.authMode = draft.authMode
        server.preferredKeyIDs = draft.preferredKeyIDs
        server.preferredCertificateIDs = draft.preferredCertificateIDs
        server.identitiesOnly = draft.identitiesOnly
        server.portForwards = draft.portForwards
        server.jumpHostID = jumpHostID
        server.usePersistentTmux = draft.usePersistentTmux
        server.tmuxWorkingDirectory = normalizedOptional(draft.tmuxWorkingDirectory)
        server.startupCommand = normalizedOptional(draft.startupCommand)
        server.startupSnippetIDs = draft.startupSnippetIDs
        server.startupSnippetCommands = normalizedStartupCommands(draft.startupSnippetCommands)
        server.environmentVariables = normalizedEnvironmentVariables(draft.environmentVariables)
        server.connectionTransport = draft.connectionTransport
        server.terminalTypeOverride = normalizedOptional(draft.terminalTypeOverride)
        server.textEncoding = draft.textEncoding
        server.mouseReportingOverride = draft.mouseReportingOverride
        server.optionAsMetaOverride = draft.optionAsMetaOverride
        server.deleteSendsBackspaceOverride = draft.deleteSendsBackspaceOverride
        server.forceLineModeOverride = draft.forceLineModeOverride
        server.allowClipboardWritingOverride = draft.allowClipboardWritingOverride
        server.closeOnDisconnectOverride = draft.closeOnDisconnectOverride
        server.keepAliveIntervalOverride = draft.keepAliveIntervalOverride
        server.sshfpCheckOverride = draft.sshfpCheckOverride
        server.agentForwardingOverride = draft.agentForwardingOverride
    }

    private static func storePasswordIfNeeded(
        password: String,
        authMode: AuthMode,
        secureStore: SecureStoreAdapter,
        stagedIDs: inout [String]
    ) throws -> String? {
        guard authMode != .key else { return nil }
        let trimmed = normalizedRequired(password)
        guard !trimmed.isEmpty else { return nil }
        let id = UUID().uuidString
        try secureStore.save(id, Data(password.utf8))
        stagedIDs.append(id)
        return id
    }

    private static func validateJumpHostSelection(
        serverID: UUID?,
        selectedJumpHostID: UUID?,
        transport: ConnectionTransport,
        context: ModelContext
    ) throws {
        // The form does not show the jump host of a Local server. The choice is kept for a switch back.
        guard selectedJumpHostID != nil, transport != .local else { return }
        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        if let message = ServerGraphValidator.validationMessage(
            serverID: serverID,
            selectedJumpHostID: selectedJumpHostID,
            in: servers
        ) {
            throw ServerProfileWriterError.invalidJumpHost(message)
        }
    }

    private static func normalizedRequired(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizedOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = normalizedRequired(value)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizedStartupCommands(_ commands: [String]) -> [String] {
        commands
            .map { normalizedRequired($0) }
            .filter { !$0.isEmpty }
    }

    private static func normalizedEnvironmentVariables(_ variables: [ServerEnvironmentVariable]) -> [ServerEnvironmentVariable] {
        variables.compactMap { variable in
            let key = normalizedRequired(variable.key)
            guard !key.isEmpty else { return nil }
            return ServerEnvironmentVariable(id: variable.id, key: key, value: variable.value, enabled: variable.enabled)
        }
    }

    private static func rollbackSecureIDs(_ ids: [String], secureStore: SecureStoreAdapter) {
        for id in ids.reversed() {
            secureStore.delete(id)
        }
    }
}

/// A password overwritten in place, kept until the server's new details are saved.
private struct ReplacedPassword {
    let id: String
    let previous: Data?
}

private struct ServerProfileSnapshot {
    let name: String
    let hostname: String
    let port: Int
    let username: String
    let passwordKeychainID: String?
    let authModeRaw: String
    let preferredKeyIDsData: Data?
    let preferredCertificateIDsData: Data?
    let identitiesOnly: Bool
    let portForwardsData: Data?
    let jumpHostID: UUID?
    let usePersistentTmux: Bool
    let tmuxWorkingDirectory: String?
    let startupCommand: String?
    let startupSnippetIDsData: Data?
    let startupSnippetCommandsData: Data?
    let environmentVariablesData: Data?
    let connectionTransportRaw: String?
    let terminalTypeOverride: String?
    let textEncodingRaw: String?
    let mouseReportingOverride: Bool?
    let optionAsMetaOverride: Bool?
    let deleteSendsBackspaceOverride: Bool?
    let forceLineModeOverride: Bool?
    let allowClipboardWritingOverride: Bool?
    let closeOnDisconnectOverride: Bool?
    let keepAliveIntervalOverride: Int?
    let sshfpCheckOverride: Bool?
    let agentForwardingOverride: Bool?

    init(_ server: ServerProfile) {
        name = server.name
        hostname = server.hostname
        port = server.port
        username = server.username
        passwordKeychainID = server.passwordKeychainID
        authModeRaw = server.authModeRaw
        preferredKeyIDsData = server.preferredKeyIDsData
        preferredCertificateIDsData = server.preferredCertificateIDsData
        identitiesOnly = server.identitiesOnly
        portForwardsData = server.portForwardsData
        jumpHostID = server.jumpHostID
        usePersistentTmux = server.usePersistentTmux
        tmuxWorkingDirectory = server.tmuxWorkingDirectory
        startupCommand = server.startupCommand
        startupSnippetIDsData = server.startupSnippetIDsData
        startupSnippetCommandsData = server.startupSnippetCommandsData
        environmentVariablesData = server.environmentVariablesData
        connectionTransportRaw = server.connectionTransportRaw
        terminalTypeOverride = server.terminalTypeOverride
        textEncodingRaw = server.textEncodingRaw
        mouseReportingOverride = server.mouseReportingOverride
        optionAsMetaOverride = server.optionAsMetaOverride
        deleteSendsBackspaceOverride = server.deleteSendsBackspaceOverride
        forceLineModeOverride = server.forceLineModeOverride
        allowClipboardWritingOverride = server.allowClipboardWritingOverride
        closeOnDisconnectOverride = server.closeOnDisconnectOverride
        keepAliveIntervalOverride = server.keepAliveIntervalOverride
        sshfpCheckOverride = server.sshfpCheckOverride
        agentForwardingOverride = server.agentForwardingOverride
    }

    func restore(to server: ServerProfile) {
        server.name = name
        server.hostname = hostname
        server.port = port
        server.username = username
        server.passwordKeychainID = passwordKeychainID
        server.authModeRaw = authModeRaw
        server.preferredKeyIDsData = preferredKeyIDsData
        server.preferredCertificateIDsData = preferredCertificateIDsData
        server.identitiesOnly = identitiesOnly
        server.portForwardsData = portForwardsData
        server.jumpHostID = jumpHostID
        server.usePersistentTmux = usePersistentTmux
        server.tmuxWorkingDirectory = tmuxWorkingDirectory
        server.startupCommand = startupCommand
        server.startupSnippetIDsData = startupSnippetIDsData
        server.startupSnippetCommandsData = startupSnippetCommandsData
        server.environmentVariablesData = environmentVariablesData
        server.connectionTransportRaw = connectionTransportRaw
        server.terminalTypeOverride = terminalTypeOverride
        server.textEncodingRaw = textEncodingRaw
        server.mouseReportingOverride = mouseReportingOverride
        server.optionAsMetaOverride = optionAsMetaOverride
        server.deleteSendsBackspaceOverride = deleteSendsBackspaceOverride
        server.forceLineModeOverride = forceLineModeOverride
        server.allowClipboardWritingOverride = allowClipboardWritingOverride
        server.closeOnDisconnectOverride = closeOnDisconnectOverride
        server.keepAliveIntervalOverride = keepAliveIntervalOverride
        server.sshfpCheckOverride = sshfpCheckOverride
        server.agentForwardingOverride = agentForwardingOverride
    }
}
