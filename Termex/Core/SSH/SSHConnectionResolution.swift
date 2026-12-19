import ConfigKit
import Foundation
@preconcurrency import NIOSSH
import SSHCore
import SwiftData

struct ServerSnapshot: Sendable {
    let id: UUID
    let name: String
    let hostname: String
    let port: Int
    let username: String
    let passwordKeychainID: String?
    let authMode: AuthMode
    let preferredKeyIDs: [String]
    let preferredCertificateIDs: [UUID]
    let identitiesOnly: Bool
    let portForwards: [PortForwardConfig]
    let jumpHostID: UUID?
    let usePersistentTmux: Bool
    let tmuxWorkingDirectory: String?
    let startupCommand: String?
    let startupSnippetCommands: [String]
    let environmentVariables: [ServerEnvironmentVariable]
    let connectionTransport: ConnectionTransport
    let terminalTypeOverride: String?
    let textEncoding: TerminalTextEncoding?
    let mouseReportingOverride: Bool?
    let optionAsMetaOverride: Bool?
    let deleteSendsBackspaceOverride: Bool?
    let forceLineModeOverride: Bool?
    let allowClipboardWritingOverride: Bool?
    let closeOnDisconnectOverride: Bool?
    let keepAliveIntervalOverride: Int?
    let sshfpCheckOverride: Bool?
    let agentForwardingOverride: Bool?

    init(
        id: UUID,
        name: String,
        hostname: String,
        port: Int,
        username: String,
        passwordKeychainID: String?,
        authMode: AuthMode,
        preferredKeyIDs: [String],
        preferredCertificateIDs: [UUID],
        identitiesOnly: Bool,
        portForwards: [PortForwardConfig],
        jumpHostID: UUID?,
        usePersistentTmux: Bool = false,
        tmuxWorkingDirectory: String? = nil,
        startupCommand: String? = nil,
        startupSnippetCommands: [String] = [],
        environmentVariables: [ServerEnvironmentVariable] = [],
        connectionTransport: ConnectionTransport = .ssh,
        terminalTypeOverride: String? = nil,
        textEncoding: TerminalTextEncoding? = nil,
        mouseReportingOverride: Bool? = nil,
        optionAsMetaOverride: Bool? = nil,
        deleteSendsBackspaceOverride: Bool? = nil,
        forceLineModeOverride: Bool? = nil,
        allowClipboardWritingOverride: Bool? = nil,
        closeOnDisconnectOverride: Bool? = nil,
        keepAliveIntervalOverride: Int? = nil,
        sshfpCheckOverride: Bool? = nil,
        agentForwardingOverride: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.hostname = hostname
        self.port = port
        self.username = username
        self.passwordKeychainID = passwordKeychainID
        self.authMode = authMode
        self.preferredKeyIDs = preferredKeyIDs
        self.preferredCertificateIDs = preferredCertificateIDs
        self.identitiesOnly = identitiesOnly
        self.portForwards = portForwards
        self.jumpHostID = jumpHostID
        self.usePersistentTmux = usePersistentTmux
        self.tmuxWorkingDirectory = tmuxWorkingDirectory
        self.startupCommand = startupCommand
        self.startupSnippetCommands = startupSnippetCommands
        self.environmentVariables = environmentVariables
        self.connectionTransport = connectionTransport
        self.terminalTypeOverride = terminalTypeOverride
        self.textEncoding = textEncoding
        self.mouseReportingOverride = mouseReportingOverride
        self.optionAsMetaOverride = optionAsMetaOverride
        self.deleteSendsBackspaceOverride = deleteSendsBackspaceOverride
        self.forceLineModeOverride = forceLineModeOverride
        self.allowClipboardWritingOverride = allowClipboardWritingOverride
        self.closeOnDisconnectOverride = closeOnDisconnectOverride
        self.keepAliveIntervalOverride = keepAliveIntervalOverride
        self.sshfpCheckOverride = sshfpCheckOverride
        self.agentForwardingOverride = agentForwardingOverride
    }

    init(server: ServerProfile) {
        self.init(
            id: server.id,
            name: server.name,
            hostname: server.hostname,
            port: server.port,
            username: server.username,
            passwordKeychainID: server.passwordKeychainID,
            authMode: server.authMode,
            preferredKeyIDs: server.preferredKeyIDs,
            preferredCertificateIDs: server.preferredCertificateIDs,
            identitiesOnly: server.identitiesOnly,
            portForwards: server.portForwards,
            jumpHostID: server.jumpHostID,
            usePersistentTmux: server.usePersistentTmux,
            tmuxWorkingDirectory: server.tmuxWorkingDirectory,
            startupCommand: server.startupCommand,
            startupSnippetCommands: server.startupSnippetCommands,
            environmentVariables: server.environmentVariables,
            connectionTransport: server.connectionTransport,
            terminalTypeOverride: server.terminalTypeOverride,
            textEncoding: server.textEncoding,
            mouseReportingOverride: server.mouseReportingOverride,
            optionAsMetaOverride: server.optionAsMetaOverride,
            deleteSendsBackspaceOverride: server.deleteSendsBackspaceOverride,
            forceLineModeOverride: server.forceLineModeOverride,
            allowClipboardWritingOverride: server.allowClipboardWritingOverride,
            closeOnDisconnectOverride: server.closeOnDisconnectOverride,
            keepAliveIntervalOverride: server.keepAliveIntervalOverride,
            sshfpCheckOverride: server.sshfpCheckOverride,
            agentForwardingOverride: server.agentForwardingOverride
        )
    }

    var displayName: String {
        name.isEmpty ? hostname : name
    }
}

enum AuthResolutionError: LocalizedError {
    case missingPassword
    case missingKeys
    case keyUnlockFailed(String)
    case keyUnreadable([KeyReadFailure])
    case missingProxyJumpCredentials(String)
    case jumpHostNotFound(String)
    case jumpHostCycle(String)

    var errorDescription: String? {
        switch self {
        case .missingPassword:
            return "Password not available for this server."
        case .missingKeys:
            return "No keys available for this server."
        case .keyUnlockFailed(let name):
            return "Failed to unlock \(name)."
        case .keyUnreadable(let failures):
            return failures.map(\.message).joined(separator: "\n")
        case .missingProxyJumpCredentials(let host):
            return "No saved credentials for proxy jump host \(host). Add it as a server profile or specify IdentityFile in SSH config."
        case .jumpHostNotFound(let serverName):
            return "The saved jump host for \(serverName) no longer exists. Edit the server and choose a new jump host."
        case .jumpHostCycle(let serverName):
            return "Jump-host cycle detected while resolving \(serverName). Clear the loop in server settings before reconnecting."
        }
    }
}

struct KeyPrompt: Sendable {
    let keychainID: String
    let displayName: String
}

struct KeyUnlockFailure: Sendable {
    let keychainID: String
    let displayName: String
}

/// A configured key that could not be turned into usable credentials. Unlike
/// `KeyUnlockFailure` this covers every cause, not only a wrong passphrase.
struct KeyReadFailure: Sendable {
    let keychainID: String
    let displayName: String
    let reason: String

    var message: String {
        "Key \(displayName) could not be read: \(reason)."
    }
}

struct KeyResolutionResult: Sendable {
    let materials: [SSHKeyMaterial]
    let unlockFailures: [KeyUnlockFailure]
    var readFailures: [KeyReadFailure] = []
}

struct AuthResolutionOutcome: Sendable {
    let auth: SSHAuthentication
    let unlockFailures: [KeyUnlockFailure]
}

struct KeyMaterialResolver {
    let secureStore: SecureStoreAdapter
    let securityKeyProvider: (any OpenSSHSecurityKeySignProvider)?
    let requestPassphrase: (KeyPrompt) async -> String?

    init(
        secureStore: SecureStoreAdapter = .live,
        securityKeyProvider: (any OpenSSHSecurityKeySignProvider)? = nil,
        _ requestPassphrase: @escaping (KeyPrompt) async -> String?
    ) {
        self.secureStore = secureStore
        self.securityKeyProvider = securityKeyProvider
        self.requestPassphrase = requestPassphrase
    }

    func usingSecureStore(_ secureStore: SecureStoreAdapter) -> KeyMaterialResolver {
        KeyMaterialResolver(
            secureStore: secureStore,
            securityKeyProvider: securityKeyProvider,
            requestPassphrase
        )
    }

    func usingSecurityKeyProvider(
        _ securityKeyProvider: (any OpenSSHSecurityKeySignProvider)?
    ) -> KeyMaterialResolver {
        KeyMaterialResolver(
            secureStore: secureStore,
            securityKeyProvider: securityKeyProvider,
            requestPassphrase
        )
    }

    func loadKeyMaterials(
        records: [KeyRecord],
        certificateLookup: [UUID: CertificateRecord],
        identitiesOnly: Bool,
        preferredKeyIDs: [String],
        preferredCertificateIDs: [UUID]
    ) async -> KeyResolutionResult {
        let orderedKeys = orderedKeyRecords(
            records: records,
            identitiesOnly: identitiesOnly,
            preferredKeyIDs: preferredKeyIDs
        )

        var materials: [SSHKeyMaterial] = []
        var failures: [KeyUnlockFailure] = []
        var readFailures: [KeyReadFailure] = []
        for record in orderedKeys {
            guard let keyData = secureStore.read(record.keychainID) else {
                readFailures.append(
                    KeyReadFailure(
                        keychainID: record.keychainID,
                        displayName: record.displayName,
                        reason: "its data is missing from the keychain"
                    )
                )
                continue
            }

            let prompt = KeyPrompt(keychainID: record.keychainID, displayName: record.displayName)
            let storedPassphrase = loadSecureString(
                id: record.passphraseKeychainID,
                secureStore: secureStore
            )
            let (privateKeys, didFailPassphrase, failureReason) = await resolvePrivateKeys(
                from: keyData,
                prompt: prompt,
                storedPassphrase: storedPassphrase
            )
            if didFailPassphrase {
                failures.append(
                    KeyUnlockFailure(keychainID: record.keychainID, displayName: record.displayName)
                )
            }
            if privateKeys.isEmpty {
                // Never hand an unreadable key on as deferred raw data: it could only
                // fail later, or leave the connection with nothing to offer.
                readFailures.append(
                    KeyReadFailure(
                        keychainID: record.keychainID,
                        displayName: record.displayName,
                        reason: failureReason ?? "it produced no usable signing keys"
                    )
                )
                continue
            }
            let certIDs = preferredCertificateIDs.isEmpty
                ? record.certificateIDs
                : record.certificateIDs.filter { preferredCertificateIDs.contains($0) }
            let certs = certIDs.compactMap { certificateLookup[$0] }
            let certifiedKeys = certs.compactMap { certifiedKey(from: $0) }

            for privateKey in privateKeys {
                for certifiedKey in certifiedKeys {
                    materials.append(
                        SSHKeyMaterial(privateKey: privateKey, certifiedKey: certifiedKey)
                    )
                }
                materials.append(SSHKeyMaterial(privateKey: privateKey))
            }
        }
        return KeyResolutionResult(materials: materials, unlockFailures: failures, readFailures: readFailures)
    }

    /// Returns the usable keys, whether a supplied passphrase failed, and, when
    /// no key is usable, why. A dismissed passphrase prompt is a failure too.
    private func resolvePrivateKeys(
        from keyData: Data,
        prompt: KeyPrompt,
        storedPassphrase: String?
    ) async -> ([NIOSSHPrivateKey], Bool, String?) {
        if SecureEnclaveKeyStore.isStoredReference(keyData) {
            do {
                if let privateKey = try SecureEnclaveKeyStore.privateKey(from: keyData) {
                    await MainActor.run {
                        KeyUnlockCache.shared.markUnlocked(id: prompt.keychainID)
                    }
                    return ([privateKey], false, nil)
                }
            } catch {
                return ([], false, Self.readReason(error))
            }
        }

        do {
            let parsedKeys = try parseAuthenticationPrivateKeys(keyData, passphrase: nil)
            await MainActor.run {
                KeyUnlockCache.shared.markUnlocked(id: prompt.keychainID)
            }
            return (parsedKeys, false, nil)
        } catch OpenSSHKeyParserError.encryptedKeyUnsupported {
        } catch {
            return ([], false, Self.readReason(error))
        }

        if let storedPassphrase {
            do {
                let parsedKeys = try parseAuthenticationPrivateKeys(
                    keyData,
                    passphrase: storedPassphrase
                )
                await MainActor.run {
                    KeyUnlockCache.shared.storePassphrase(storedPassphrase, for: prompt.keychainID)
                }
                return (parsedKeys, false, nil)
            } catch {
                await MainActor.run {
                    KeyUnlockCache.shared.clear(id: prompt.keychainID)
                }
            }
        }

        guard let passphrase = await requestPassphrase(prompt) else {
            return ([], false, "it is encrypted and no passphrase was entered")
        }

        do {
            let parsedKeys = try parseAuthenticationPrivateKeys(
                keyData,
                passphrase: passphrase
            )
            await MainActor.run {
                KeyUnlockCache.shared.storePassphrase(passphrase, for: prompt.keychainID)
            }
            return (parsedKeys, false, nil)
        } catch {
            await MainActor.run {
                KeyUnlockCache.shared.clear(id: prompt.keychainID)
            }
            return ([], true, "the passphrase did not unlock it")
        }
    }

    private static func readReason(_ error: Error) -> String {
        guard let parserError = error as? OpenSSHKeyParserError else {
            return error.localizedDescription
        }
        switch parserError {
        case .invalidFormat:
            return "it is not a valid OpenSSH private key"
        case .unsupportedCipher:
            return "its cipher is not supported"
        case .invalidKeyType:
            return "its key type is not supported"
        case .invalidKeyData:
            return "its data is incomplete or corrupted"
        case .encryptedKeyUnsupported:
            return "it is encrypted"
        case .unsupportedKDFRounds:
            return "it asks for an unreasonable amount of key-derivation work"
        }
    }

    private func parseAuthenticationPrivateKeys(
        _ keyData: Data,
        passphrase: String?
    ) throws -> [NIOSSHPrivateKey] {
        if let securityKeyProvider,
           let privateKey = try? OpenSSHPrivateKeyParser.securityKeyPrivateKey(
               keyData,
               passphrase: passphrase,
               provider: securityKeyProvider
           )
        {
            return [privateKey]
        }
        return try OpenSSHPrivateKeyParser.parseKeyVariants(keyData, passphrase: passphrase)
    }

    /// Loads key materials by reading key files directly from the filesystem.
    /// Used when SSH config specifies IdentityFile paths that don't match any imported key
    /// by name, which is common when keys live in ~/.ssh but haven't been imported into the app.
    func loadFilesystemKeyMaterials(from paths: [String]) async -> KeyResolutionResult {
        var materials: [SSHKeyMaterial] = []
        var unlockFailures: [KeyUnlockFailure] = []
        var readFailures: [KeyReadFailure] = []
        for path in paths {
            let expandedPath = (path as NSString).expandingTildeInPath
            let filename = URL(fileURLWithPath: expandedPath).lastPathComponent
            let prompt = KeyPrompt(keychainID: "fs:\(expandedPath)", displayName: filename)
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: expandedPath)) else {
                readFailures.append(
                    KeyReadFailure(keychainID: prompt.keychainID, displayName: filename, reason: "the file could not be opened")
                )
                continue
            }
            let (privateKeys, didFailPassphrase, failureReason) = await resolvePrivateKeys(
                from: data,
                prompt: prompt,
                storedPassphrase: nil
            )
            if didFailPassphrase {
                unlockFailures.append(KeyUnlockFailure(keychainID: prompt.keychainID, displayName: filename))
            }
            if privateKeys.isEmpty {
                readFailures.append(
                    KeyReadFailure(
                        keychainID: prompt.keychainID,
                        displayName: filename,
                        reason: failureReason ?? "it produced no usable signing keys"
                    )
                )
            } else {
                materials.append(contentsOf: privateKeys.map { SSHKeyMaterial(privateKey: $0) })
            }
        }
        return KeyResolutionResult(materials: materials, unlockFailures: unlockFailures, readFailures: readFailures)
    }

    private func certifiedKey(from record: CertificateRecord) -> NIOSSHCertifiedPublicKey? {
        let encoded = record.publicKeyData.base64EncodedString()
        let line = ([record.certType, encoded, record.comment].compactMap { $0 }).joined(separator: " ")
        guard let publicKey = try? NIOSSHPublicKey(openSSHPublicKey: line) else { return nil }
        return NIOSSHCertifiedPublicKey(publicKey)
    }
}

func resolveSavedConfig(
    name: String,
    hostname: String,
    lookup: (String) throws -> ResolvedHostConfig?
) rethrows -> ResolvedHostConfig? {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !name.isEmpty, let config = try lookup(name),
       config.isExplicitHostAlias ?? (config.hostName != name) {
        return config
    }
    return try lookup(hostname)
}

func resolveConfig(for server: ServerSnapshot) throws -> ResolvedHostConfig? {
    do {
        return try resolveSavedConfig(name: server.name, hostname: server.hostname, lookup: ConfigStore.resolveHost)
    } catch ConfigStoreError.missingBookmark {
        return nil
    }
}

func loadPassword(from server: ServerSnapshot, secureStore: SecureStoreAdapter = .live) -> String? {
    loadSecureString(id: server.passwordKeychainID, secureStore: secureStore)
}

func loadSecureString(id: String?, secureStore: SecureStoreAdapter = .live) -> String? {
    guard let id,
          let data = secureStore.read(id),
          let value = String(data: data, encoding: .utf8),
          !value.isEmpty else {
        return nil
    }
    return value
}

func resolveAuthentication(
    server: ServerSnapshot,
    config: ResolvedHostConfig?,
    context: ModelContext,
    keyResolver: KeyMaterialResolver,
    passwordOverride: String? = nil,
    secureStore: SecureStoreAdapter = .live
) async throws -> AuthResolutionOutcome {
    let password = passwordOverride?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        ?? loadPassword(from: server, secureStore: secureStore)
    let descriptor = FetchDescriptor<KeyRecord>(sortBy: [SortDescriptor(\.name)])
    let records = (try? context.fetch(descriptor)) ?? []
    let certificates = (try? context.fetch(FetchDescriptor<CertificateRecord>(sortBy: [SortDescriptor(\.name)]))) ?? []
    let certificateLookup = Dictionary(certificates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let defaultKeyID = await MainActor.run { AppSettings.shared.defaultKeyID }
    let preferredIDs = preferredKeyIDs(
        from: config,
        server: server,
        records: records,
        globalDefaultKeyID: defaultKeyID
    )
    let preferredCertificateIDs = server.preferredCertificateIDs
    let identitiesOnly = config?.identitiesOnly ?? server.identitiesOnly
    let keyResult = await keyResolver.loadKeyMaterials(
        records: records,
        certificateLookup: certificateLookup,
        identitiesOnly: identitiesOnly,
        preferredKeyIDs: preferredIDs,
        preferredCertificateIDs: preferredCertificateIDs
    )
    // Augment with keys read directly from the filesystem for any IdentityFile paths in SSH
    // config that weren't matched to an imported key by name. This handles the common case
    // where a key lives in ~/.ssh but hasn't been explicitly imported into the app.
    let fsPaths = unmatchedIdentityFilePaths(config: config, records: records)
    let fsResult = await keyResolver.loadFilesystemKeyMaterials(from: fsPaths)
    let keyMaterials = keyResult.materials + fsResult.materials
    let unlockFailures = keyResult.unlockFailures + fsResult.unlockFailures
    let readFailures = keyResult.readFailures + fsResult.readFailures
    let unlockFailureName = unlockFailures.first?.displayName
    // Keys were configured but none is usable: fail naming them rather than try `none`.
    let unusableKeysError: AuthResolutionError? = readFailures.isEmpty ? nil : .keyUnreadable(readFailures)

    let forceKeys = !(config?.identityFiles.isEmpty ?? true)
    if forceKeys {
        guard !keyMaterials.isEmpty else {
            if let unusableKeysError {
                throw unusableKeysError
            }
            if let unlockFailureName {
                throw AuthResolutionError.keyUnlockFailed(unlockFailureName)
            }
            throw AuthResolutionError.missingKeys
        }
        return AuthResolutionOutcome(auth: .keys(keyMaterials), unlockFailures: unlockFailures)
    }

    switch server.authMode {
    case .password:
        guard let password else {
            throw AuthResolutionError.missingPassword
        }
        return AuthResolutionOutcome(auth: .password(password), unlockFailures: unlockFailures)
    case .key:
        guard !keyMaterials.isEmpty else {
            if let unusableKeysError {
                throw unusableKeysError
            }
            if let unlockFailureName {
                throw AuthResolutionError.keyUnlockFailed(unlockFailureName)
            }
            throw AuthResolutionError.missingKeys
        }
        return AuthResolutionOutcome(auth: .keys(keyMaterials), unlockFailures: unlockFailures)
    case .auto:
        if !keyMaterials.isEmpty, let password {
            return AuthResolutionOutcome(
                auth: .keysThenPassword(keys: keyMaterials, password: password),
                unlockFailures: unlockFailures
            )
        }
        if !keyMaterials.isEmpty {
            return AuthResolutionOutcome(auth: .keys(keyMaterials), unlockFailures: unlockFailures)
        }
        if let password {
            return AuthResolutionOutcome(auth: .password(password), unlockFailures: unlockFailures)
        }
        if let unusableKeysError {
            throw unusableKeysError
        }
        if let unlockFailureName {
            throw AuthResolutionError.keyUnlockFailed(unlockFailureName)
        }
        throw AuthResolutionError.missingPassword
    }
}

func resolveProxyHops(
    from config: ResolvedHostConfig?,
    server: ServerSnapshot,
    context: ModelContext,
    keyResolver: KeyMaterialResolver,
    secureStore: SecureStoreAdapter = .live,
    visited: Set<UUID> = []
) async throws -> (hops: [SSHProxyHop], unlockFailures: [KeyUnlockFailure]) {
    var hops: [SSHProxyHop] = []
    var failures: [KeyUnlockFailure] = []
    var visited = visited
    visited.insert(server.id)

    if let jumpHostID = server.jumpHostID {
        if visited.contains(jumpHostID) {
            throw AuthResolutionError.jumpHostCycle(server.displayName)
        }

        let descriptor = FetchDescriptor<ServerProfile>(predicate: #Predicate { $0.id == jumpHostID })
        guard let jumpServer = try? context.fetch(descriptor).first else {
            throw AuthResolutionError.jumpHostNotFound(server.displayName)
        }

        let jumpSnapshot = ServerSnapshot(server: jumpServer)
        let jumpConfig = try? resolveConfig(for: jumpSnapshot)
        let jumpProxyOutcome = try await resolveProxyHops(
            from: jumpConfig,
            server: jumpSnapshot,
            context: context,
            keyResolver: keyResolver,
            secureStore: secureStore,
            visited: visited
        )
        failures.append(contentsOf: jumpProxyOutcome.unlockFailures)
        hops.append(contentsOf: jumpProxyOutcome.hops)

        let jumpHost = SSHHost(
            hostname: jumpConfig?.hostName ?? jumpSnapshot.hostname,
            port: jumpConfig?.port ?? jumpSnapshot.port,
            username: jumpConfig?.user ?? jumpSnapshot.username
        )

        let jumpOutcome = try await resolveAuthentication(
            server: jumpSnapshot,
            config: jumpConfig,
            context: context,
            keyResolver: keyResolver,
            secureStore: secureStore
        )
        failures.append(contentsOf: jumpOutcome.unlockFailures)
        // Hops only carry direct-tcpip channels, so the agent is never offered to a jump host (#33 review M1).
        hops.append(SSHProxyHop(host: jumpHost, authentication: jumpOutcome.auth, forwardAgent: false))
    }

    guard let config, !config.proxyJump.isEmpty else { return (hops, failures) }
    let descriptor = FetchDescriptor<KeyRecord>(sortBy: [SortDescriptor(\.name)])
    let configRecords = (try? context.fetch(descriptor)) ?? []
    let hopDescriptor = FetchDescriptor<ServerProfile>()
    let hopProfiles = (try? context.fetch(hopDescriptor)) ?? []

    for token in config.proxyJump {
        let parsed = parseProxyJumpToken(token)
        let configHost = try ConfigStore.resolveHost(parsed.host)
        let hostname = configHost?.hostName ?? parsed.host
        let username = parsed.user ?? configHost?.user ?? server.username
        let port = parsed.port ?? configHost?.port ?? 22

        if let hopProfile = hopProfiles.first(where: { $0.hostname == hostname && $0.port == port && $0.username == username }) {
            let hopSnapshot = ServerSnapshot(server: hopProfile)
            let hopConfig = configHost ?? (try? resolveConfig(for: hopSnapshot))
            let hopOutcome = try await resolveAuthentication(
                server: hopSnapshot,
                config: hopConfig,
                context: context,
                keyResolver: keyResolver,
                secureStore: secureStore
            )
            failures.append(contentsOf: hopOutcome.unlockFailures)
            let host = SSHHost(hostname: hostname, port: port, username: username)
            hops.append(SSHProxyHop(host: host, authentication: hopOutcome.auth, forwardAgent: false))
            continue
        }

        // OpenSSH's default identity names apply when no IdentityFile is set (#33).
        let hasIdentityFiles = !(configHost?.identityFilesForKeyMatching.isEmpty ?? true)
        guard hasIdentityFiles else {
            throw AuthResolutionError.missingProxyJumpCredentials(hostname)
        }

        let preferredIDs = preferredKeyIDs(from: configHost, records: configRecords)
        let keyResult = await keyResolver.loadKeyMaterials(
            records: configRecords,
            certificateLookup: [:],
            identitiesOnly: true,
            preferredKeyIDs: preferredIDs,
            preferredCertificateIDs: []
        )
        failures.append(contentsOf: keyResult.unlockFailures)
        let hopFsPaths = unmatchedIdentityFilePaths(config: configHost, records: configRecords)
        let hopFsResult = await keyResolver.loadFilesystemKeyMaterials(from: hopFsPaths)
        failures.append(contentsOf: hopFsResult.unlockFailures)
        let hopMaterials = keyResult.materials + hopFsResult.materials

        if !hopMaterials.isEmpty {
            let auth: SSHAuthentication = .keys(hopMaterials)
            let host = SSHHost(hostname: hostname, port: port, username: username)
            hops.append(SSHProxyHop(host: host, authentication: auth, forwardAgent: false))
            continue
        }
        let hopReadFailures = keyResult.readFailures + hopFsResult.readFailures
        if !hopReadFailures.isEmpty {
            throw AuthResolutionError.keyUnreadable(hopReadFailures)
        }
        throw AuthResolutionError.missingProxyJumpCredentials(hostname)
    }
    return (hops, failures)
}

func preferredKeyIDs(
    from config: ResolvedHostConfig?,
    server: ServerSnapshot,
    records: [KeyRecord],
    globalDefaultKeyID: String? = nil
) -> [String] {
    let matchedKeyIDs = matchingImportedKeyIDs(for: config, records: records)
    guard !matchedKeyIDs.isEmpty else {
        if server.preferredKeyIDs.isEmpty,
           let globalDefaultKeyID,
           records.contains(where: { $0.keychainID == globalDefaultKeyID }) {
            return [globalDefaultKeyID]
        }
        return server.preferredKeyIDs
    }
    return effectivePreferredKeyIDs(
        manuallySelected: server.preferredKeyIDs,
        config: config,
        server: server,
        records: records
    )
}

func preferredKeyIDs(
    from config: ResolvedHostConfig?,
    records: [KeyRecord]
) -> [String] {
    matchingImportedKeyIDs(for: config, records: records)
}

/// Returns IdentityFile paths from SSH config that don't have a matching imported key record
/// (matched by filename). These paths are candidates for direct filesystem loading.
func unmatchedIdentityFilePaths(config: ResolvedHostConfig?, records: [KeyRecord]) -> [String] {
    guard let config, !config.identityFiles.isEmpty else { return [] }
    let importedBasenames = Set(records.flatMap { [$0.name, $0.displayName] })
    return config.identityFiles.filter { path in
        let basename = URL(fileURLWithPath: path).lastPathComponent
        return !importedBasenames.contains(basename)
    }
}

func orderedKeyRecords(
    records: [KeyRecord],
    identitiesOnly: Bool,
    preferredKeyIDs: [String]
) -> [KeyRecord] {
    let lookup = Dictionary(records.map { ($0.keychainID, $0) }, uniquingKeysWith: { first, _ in first })
    var seen = Set<String>()
    var ordered: [KeyRecord] = []

    for keyID in preferredKeyIDs {
        guard let record = lookup[keyID], seen.insert(record.keychainID).inserted else { continue }
        ordered.append(record)
    }

    guard preferredKeyIDs.isEmpty else {
        return ordered
    }

    guard !identitiesOnly else {
        return ordered
    }

    for record in records {
        guard ordered.count < 4 else { break }
        guard seen.insert(record.keychainID).inserted else { continue }
        ordered.append(record)
    }

    return ordered
}

func matchingImportedKeyIDs(for config: ResolvedHostConfig?, records: [KeyRecord]) -> [String] {
    // Explicit IdentityFile entries, else OpenSSH's default names, as ssh does (#33).
    guard let config, !config.identityFilesForKeyMatching.isEmpty else { return [] }
    let basenames = Set(config.identityFilesForKeyMatching.map { URL(fileURLWithPath: $0).lastPathComponent })
    return records.compactMap { record in
        if basenames.contains(record.name) || basenames.contains(record.displayName) {
            return record.keychainID
        }
        return nil
    }
}

func effectivePreferredKeyIDs(
    manuallySelected: [String],
    config: ResolvedHostConfig?,
    server: ServerSnapshot,
    records: [KeyRecord]
) -> [String] {
    let matched = matchingImportedKeyIDs(for: config, records: records)
    if !matched.isEmpty {
        return matched
    }
    if !manuallySelected.isEmpty {
        return manuallySelected
    }
    return server.preferredKeyIDs
}

func parseProxyJumpToken(_ token: String) -> (user: String?, host: String, port: Int?) {
    let parts = token.split(separator: "@", maxSplits: 1).map(String.init)
    let hostPart: String
    let userPart: String?
    if parts.count == 2 {
        userPart = parts[0]
        hostPart = parts[1]
    } else {
        userPart = nil
        hostPart = token
    }

    let hostParts = hostPart.split(separator: ":", maxSplits: 1).map(String.init)
    if hostParts.count == 2, let port = Int(hostParts[1]) {
        return (userPart, hostParts[0], port)
    }
    return (userPart, hostPart, nil)
}

func configForwards(from config: ResolvedHostConfig?) -> [SSHForward] {
    guard let config else { return [] }
    var forwards: [SSHForward] = []

    forwards.append(
        contentsOf: config.localForwards.map {
            SSHForward(
                kind: .local,
                bindAddress: $0.bindAddress,
                bindPort: $0.bindPort,
                targetHost: $0.targetHost,
                targetPort: $0.targetPort
            )
        }
    )
    forwards.append(
        contentsOf: config.remoteForwards.map {
            SSHForward(
                kind: .remote,
                bindAddress: $0.bindAddress,
                bindPort: $0.bindPort,
                targetHost: $0.targetHost,
                targetPort: $0.targetPort
            )
        }
    )
    forwards.append(
        contentsOf: config.dynamicForwards.map {
            SSHForward(kind: .dynamic, bindAddress: $0.bindAddress, bindPort: $0.bindPort)
        }
    )

    return forwards
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
