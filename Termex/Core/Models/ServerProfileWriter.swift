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
    case unavailableTransport(String)
    /// Free tier cannot hold `requested` more servers; `remaining` slots are left.
    case serverLimitReached(requested: Int, remaining: Int)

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
        case .unavailableTransport(let message):
            return message
        case .serverLimitReached(let requested, let remaining):
            if requested <= 1 || remaining <= 0 {
                return PremiumFeature.unlimitedServers.upgradeReason
            }
            return "The free plan has room for \(remaining) more server\(remaining == 1 ? "" : "s"), but this adds \(requested). Upgrade to Full Access, or import fewer."
        }
    }
}

@MainActor
enum ServerProfileWriter {
    // MARK: Free-tier server limit
    //
    // Every path that creates a saved server goes through `save(mode: .insert)` or
    // `insertImported`, which both call `requireRoom`. Views only pre-check
    // (`hasRoom`) to avoid sending the user through a form that will be refused.
    // All of them read the same `ServerLimitAccess`: only a settled non-Pro state refuses (D29).

    /// Whether `count` more servers fit under the free-tier limit (always true unless the
    /// limit is enforced, i.e. settled non-Pro).
    static func hasRoom(
        forNew count: Int = 1,
        context: ModelContext,
        access: ServerLimitAccess = SubscriptionManager.shared.serverLimitAccess
    ) -> Bool {
        guard access.enforcesLimit else { return true }
        guard let current = try? context.fetchCount(FetchDescriptor<ServerProfile>()) else { return false }
        return FreemiumPolicy.remainingServerSlots(isPro: false, currentServerCount: current) >= count
    }

    /// Servers an insert creates: the server itself plus a custom jump host (onboarding) that
    /// does not already exist, since `resolveJumpHostID` saves that as a server too.
    private static func newServerCount(for draft: OnboardingServerDraft, context: ModelContext) throws -> Int {
        guard let jump = draft.customJumpHost else { return 1 }
        let host = normalizedRequired(jump.hostname)
        let username = normalizedRequired(jump.username)
        let port = jump.port
        let existing = try context.fetchCount(FetchDescriptor<ServerProfile>(
            predicate: #Predicate { $0.hostname == host && $0.port == port && $0.username == username }
        ))
        return existing > 0 ? 1 : 2
    }

    private static func requireRoom(forNew count: Int, context: ModelContext, access: ServerLimitAccess) throws {
        guard access.enforcesLimit else { return }
        let current = try context.fetchCount(FetchDescriptor<ServerProfile>())
        let remaining = FreemiumPolicy.remainingServerSlots(isPro: false, currentServerCount: current)
        guard remaining >= count else {
            throw ServerProfileWriterError.serverLimitReached(requested: count, remaining: remaining)
        }
    }

    /// Inserts already-built profiles (Tailnet import, Quick Connect) as one batch. The whole
    /// batch is refused when it does not fit the free allowance; nothing is inserted then.
    @discardableResult
    static func insertImported(
        _ profiles: [ServerProfile],
        context: ModelContext,
        access: ServerLimitAccess = SubscriptionManager.shared.serverLimitAccess,
        commit: (ModelContext) throws -> Void = { try $0.save() }
    ) throws -> Int {
        guard !profiles.isEmpty else { return 0 }
        try requireRoom(forNew: profiles.count, context: context, access: access)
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
        context: ModelContext,
        secureStore: SecureStoreAdapter = .live,
        access: ServerLimitAccess = SubscriptionManager.shared.serverLimitAccess,
        commit: (ModelContext) throws -> Void = { try $0.save() }
    ) throws -> UUID {
        switch mode {
        case .insert:
            try requireRoom(forNew: newServerCount(for: draft, context: context), context: context, access: access)
            return try insert(draft, context: context, secureStore: secureStore, commit: commit)
        case .update(let server):
            return try update(draft, server: server, context: context, secureStore: secureStore, commit: commit)
        }
    }

    private static func insert(
        _ draft: OnboardingServerDraft,
        context: ModelContext,
        secureStore: SecureStoreAdapter,
        commit: (ModelContext) throws -> Void
    ) throws -> UUID {
        try validate(draft, existingPasswordID: nil, serverID: nil, context: context)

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
            try validateJumpHostSelection(serverID: profile.id, selectedJumpHostID: resolvedJumpHostID, context: context)
            try commit(context)
            return profile.id
        } catch {
            rollbackSecureIDs(stagedSecureIDs, secureStore: secureStore)
            context.rollback()
            throw error
        }
    }

    private static func update(
        _ draft: OnboardingServerDraft,
        server: ServerProfile,
        context: ModelContext,
        secureStore: SecureStoreAdapter,
        commit: (ModelContext) throws -> Void
    ) throws -> UUID {
        try validate(
            draft,
            existingPasswordID: server.passwordKeychainID,
            serverID: server.id,
            context: context
        )

        let original = ServerProfileSnapshot(server)
        var stagedSecureIDs: [String] = []
        var oldSecureIDsToDeleteAfterCommit: [String] = []

        do {
            let passwordKeychainID = try resolvedPasswordKeychainID(
                draft: draft,
                existingPasswordID: server.passwordKeychainID,
                secureStore: secureStore,
                stagedIDs: &stagedSecureIDs,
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
            try validateJumpHostSelection(serverID: server.id, selectedJumpHostID: resolvedJumpHostID, context: context)
            try commit(context)

            oldSecureIDsToDeleteAfterCommit.forEach { secureStore.delete($0) }
            return server.id
        } catch {
            original.restore(to: server)
            rollbackSecureIDs(stagedSecureIDs, secureStore: secureStore)
            context.rollback()
            throw error
        }
    }

    private static func validate(
        _ draft: OnboardingServerDraft,
        existingPasswordID: String?,
        serverID: UUID?,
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

            let hasPassword = !normalizedRequired(draft.password).isEmpty || existingPasswordID != nil
            let hasKey = !draft.preferredKeyIDs.isEmpty
            switch draft.authMode {
            case .password where !hasPassword:
                throw ServerProfileWriterError.missingPassword
            case .key where !hasKey:
                throw ServerProfileWriterError.missingKey
            case .auto where !hasPassword && !hasKey:
                throw ServerProfileWriterError.missingPassword
            default:
                break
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
        try validateJumpHostSelection(serverID: serverID, selectedJumpHostID: draft.jumpHostID, context: context)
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

        let hasPassword = !normalizedRequired(draft.password).isEmpty
        let hasKey = !draft.preferredKeyIDs.isEmpty
        switch draft.authMode {
        case .password where !hasPassword:
            throw ServerProfileWriterError.missingPassword
        case .key where !hasKey:
            throw ServerProfileWriterError.missingKey
        case .auto where !hasPassword && !hasKey:
            throw ServerProfileWriterError.missingPassword
        default:
            break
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

        let host = normalizedRequired(customJumpHost.hostname)
        let username = normalizedRequired(customJumpHost.username)
        let port = customJumpHost.port
        let descriptor = FetchDescriptor<ServerProfile>(
            predicate: #Predicate {
                $0.hostname == host && $0.port == port && $0.username == username
            }
        )
        if let existing = try context.fetch(descriptor).first,
           existing.id != excludingID {
            return existing.id
        }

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

    private static func resolvedPasswordKeychainID(
        draft: OnboardingServerDraft,
        existingPasswordID: String?,
        secureStore: SecureStoreAdapter,
        stagedIDs: inout [String],
        oldIDsToDeleteAfterCommit: inout [String]
    ) throws -> String? {
        if draft.authMode == .key {
            if let existingPasswordID {
                oldIDsToDeleteAfterCommit.append(existingPasswordID)
            }
            return nil
        }

        let newPasswordID = try storePasswordIfNeeded(
            password: draft.password,
            authMode: draft.authMode,
            secureStore: secureStore,
            stagedIDs: &stagedIDs
        )
        if let newPasswordID {
            if let existingPasswordID {
                oldIDsToDeleteAfterCommit.append(existingPasswordID)
            }
            return newPasswordID
        }
        return existingPasswordID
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
        context: ModelContext
    ) throws {
        guard selectedJumpHostID != nil else { return }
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
