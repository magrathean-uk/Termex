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
    /// Keys that were left out while another login method remained.
    var readFailures: [KeyReadFailure] = []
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
            let certs = offeredCertificates(
                from: record.certificateIDs.compactMap { certificateLookup[$0] },
                preferredCertificateIDs: preferredCertificateIDs
            )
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
            } catch OpenSSHKeyParserError.invalidKeyData {
                await MainActor.run {
                    KeyUnlockCache.shared.clear(id: prompt.keychainID)
                }
            } catch {
                return ([], false, Self.readReason(error))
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
        } catch OpenSSHKeyParserError.invalidKeyData {
            await MainActor.run {
                KeyUnlockCache.shared.clear(id: prompt.keychainID)
            }
            return ([], true, "the passphrase did not unlock it")
        } catch {
            // The prompt may have stored the passphrase already. One that opened nothing must not stay,
            // or the next attempt uses it again without asking. An empty one fails in the key derivation.
            await MainActor.run {
                KeyUnlockCache.shared.clear(id: prompt.keychainID)
            }
            return passphrase.isEmpty
                ? ([], true, "the passphrase did not unlock it")
                : ([], false, Self.readReason(error))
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

    /// Newest first and without the expired ones, because a server counts every refused offer. A
    /// renewed certificate from the same authority stands in for an expired ticked one. If none is
    /// valid the newest is still offered: the clock of the device may be wrong.
    private func offeredCertificates(
        from certificates: [CertificateRecord],
        preferredCertificateIDs: [UUID]
    ) -> [CertificateRecord] {
        let now = Date()
        func isValid(_ certificate: CertificateRecord) -> Bool {
            (certificate.validAfter ?? .distantPast) <= now && now < (certificate.validBefore ?? .distantFuture)
        }

        let newestFirst = certificates.sorted {
            ($0.validAfter ?? .distantPast) > ($1.validAfter ?? .distantPast)
        }
        let selected = preferredCertificateIDs.isEmpty
            ? newestFirst
            : newestFirst.filter { preferredCertificateIDs.contains($0.id) }
        let valid = selected.filter(isValid)
        guard valid.isEmpty else { return valid }

        let signers = Set(selected.compactMap(\.signerKeyID))
        let renewed = newestFirst.filter { certificate in
            isValid(certificate) && certificate.signerKeyID.map { signers.contains($0) } == true
        }
        return renewed.isEmpty ? Array(selected.prefix(1)) : renewed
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
        let config = try resolveSavedConfig(
            name: server.name,
            hostname: server.hostname,
            lookup: { try ConfigStore.resolveHost($0, savedPort: server.port) }
        )
        return expandingLoginTokens(in: config, user: server.username, port: server.port)
    } catch ConfigStoreError.missingBookmark {
        return nil
    }
}

/// ConfigKit leaves `%r` and `%p` in an IdentityFile when the config sets no User or Port. When it
/// sets one, ConfigKit has expanded that token already, so a remaining one is an escaped `%%`.
private func expandingLoginTokens(in config: ResolvedHostConfig?, user: String, port: Int) -> ResolvedHostConfig? {
    guard var config else { return nil }
    if config.user == nil {
        config.identityFiles = config.identityFiles.map { $0.replacingOccurrences(of: "%r", with: user) }
    }
    if config.port == nil {
        config.identityFiles = config.identityFiles.map { $0.replacingOccurrences(of: "%p", with: String(port)) }
    }
    return config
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
    if server.authMode == .password, let password {
        // Before any key is read: unlocking one would ask for a passphrase that this login does not need.
        return AuthResolutionOutcome(auth: .password(password), unlockFailures: [])
    }
    let descriptor = FetchDescriptor<KeyRecord>(sortBy: [SortDescriptor(\.name)])
    let records = (try? context.fetch(descriptor)) ?? []
    // Without a saved password, only a stored key that the SSH config names for this server can stand in.
    if server.authMode == .password, configuredKeyIDs(for: config, records: records).isEmpty {
        throw AuthResolutionError.missingPassword
    }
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
    let identitiesOnly = server.identitiesOnly || config?.identitiesOnly ?? false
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
    try Task.checkCancellation()
    let keyMaterials = keyResult.materials + fsResult.materials
    let unlockFailures = keyResult.unlockFailures + fsResult.unlockFailures
    let readFailures = keyResult.readFailures + fsResult.readFailures
    let unlockFailureName = unlockFailures.first?.displayName
    // Keys were configured but none is usable: fail naming them rather than try `none`.
    let unusableKeysError: AuthResolutionError? = readFailures.isEmpty ? nil : .keyUnreadable(readFailures)

    switch server.authMode {
    case .password:
        guard !keyMaterials.isEmpty else {
            throw unusableKeysError ?? AuthResolutionError.missingPassword
        }
        return AuthResolutionOutcome(
            auth: .keys(keyMaterials),
            unlockFailures: unlockFailures,
            readFailures: readFailures
        )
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
        return AuthResolutionOutcome(
            auth: .keys(keyMaterials),
            unlockFailures: unlockFailures,
            readFailures: readFailures
        )
    case .auto:
        if !keyMaterials.isEmpty, let password {
            return AuthResolutionOutcome(
                auth: .keysThenPassword(keys: keyMaterials, password: password),
                unlockFailures: unlockFailures,
                readFailures: readFailures
            )
        }
        if !keyMaterials.isEmpty {
            return AuthResolutionOutcome(
                auth: .keys(keyMaterials),
                unlockFailures: unlockFailures,
                readFailures: readFailures
            )
        }
        if let password {
            return AuthResolutionOutcome(
                auth: .password(password),
                unlockFailures: unlockFailures,
                readFailures: readFailures
            )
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

/// A password that the user types after a failed login goes to the destination only. So a jump host
/// without one must not ask for it as the destination does: every retry would fail the same way.
private func resolveJumpHostAuthentication(
    server: ServerSnapshot,
    config: ResolvedHostConfig?,
    context: ModelContext,
    keyResolver: KeyMaterialResolver,
    secureStore: SecureStoreAdapter
) async throws -> AuthResolutionOutcome {
    do {
        return try await resolveAuthentication(
            server: server,
            config: config,
            context: context,
            keyResolver: keyResolver,
            secureStore: secureStore
        )
    } catch AuthResolutionError.missingPassword {
        throw AuthResolutionError.missingProxyJumpCredentials(server.displayName)
    }
}

/// Where a server is reached: the SSH config's values where it has any, else the saved ones.
private func resolvedEndpoint(of server: ServerSnapshot, config: ResolvedHostConfig?) -> SSHHost {
    SSHHost(
        hostname: config?.hostName ?? server.hostname,
        port: config?.port ?? server.port,
        username: config?.user ?? server.username
    )
}

private func isSameEndpoint(_ first: SSHHost, _ second: SSHHost) -> Bool {
    first.port == second.port && first.hostname.caseInsensitiveCompare(second.hostname) == .orderedSame
}

/// A host that the SSH config names in ProxyJump.
private struct ConfiguredJumpHost {
    let host: SSHHost
    let config: ResolvedHostConfig?
    let server: ServerSnapshot
    /// False for a host that only the SSH config knows; it has no credentials of its own.
    let isSaved: Bool
}

private func resolveConfiguredJumpHost(
    _ token: String,
    profiles: [ServerProfile],
    fallbackUsername: String
) throws -> ConfiguredJumpHost {
    let parsed = parseProxyJumpToken(token)
    let configHost = try ConfigStore.resolveHost(parsed.host)
    let username = parsed.user ?? configHost?.user
    var host = SSHHost(
        hostname: configHost?.hostName ?? parsed.host,
        port: parsed.port ?? configHost?.port ?? 22,
        username: username ?? fallbackUsername
    )

    let profilesAtEndpoint = profiles.filter {
        isSameEndpoint(SSHHost(hostname: $0.hostname, port: $0.port, username: $0.username), host)
    }
    var profile = profilesAtEndpoint.first { $0.username == host.username }
    if profile == nil, username == nil {
        profile = profilesAtEndpoint.first
    }
    if let profile {
        host.username = profile.username
    } else if let id = SSHConfigImportSupport.resolveJumpHostID(from: [token], availableServers: profiles),
              let named = profiles.first(where: { $0.id == id }) {
        // Linked as the import links it. It is reached where a login to that server goes, so its
        // credentials are not offered to another host.
        let server = ServerSnapshot(server: named)
        let config = try resolveConfig(for: server)
        return ConfiguredJumpHost(
            host: resolvedEndpoint(of: server, config: config),
            config: config,
            server: server,
            isSaved: true
        )
    }

    var config = expandingLoginTokens(in: configHost, user: host.username, port: host.port)
    config?.hostName = host.hostname
    config?.port = host.port
    config?.user = host.username
    return ConfiguredJumpHost(
        host: host,
        config: config,
        server: profile.map { ServerSnapshot(server: $0) } ?? ServerSnapshot(
            id: UUID(),
            name: "",
            hostname: host.hostname,
            port: host.port,
            username: host.username,
            passwordKeychainID: nil,
            authMode: .key,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: true,
            portForwards: [],
            jumpHostID: nil
        ),
        isSaved: profile != nil
    )
}

/// The jump host saved with the server decides the route. Without one the SSH config does, as in
/// ssh: the first ProxyJump host is reached through its own jump host, each later one through the
/// one before it.
func resolveProxyHops(
    from config: ResolvedHostConfig?,
    server: ServerSnapshot,
    context: ModelContext,
    keyResolver: KeyMaterialResolver,
    secureStore: SecureStoreAdapter = .live,
    visited: Set<UUID> = [],
    visitedEndpoints: [SSHHost] = []
) async throws -> (hops: [SSHProxyHop], unlockFailures: [KeyUnlockFailure], readFailures: [KeyReadFailure]) {
    var hops: [SSHProxyHop] = []
    var failures: [KeyUnlockFailure] = []
    var readFailures: [KeyReadFailure] = []
    var visited = visited
    visited.insert(server.id)
    let ownEndpoint = resolvedEndpoint(of: server, config: config)
    let visitedEndpoints = visitedEndpoints + [ownEndpoint]

    let tokens = config?.proxyJump ?? []
    let profiles = tokens.isEmpty ? [] : (try? context.fetch(FetchDescriptor<ServerProfile>())) ?? []
    var jumpHosts = try tokens.map {
        try resolveConfiguredJumpHost($0, profiles: profiles, fallbackUsername: server.username)
    }
    // `Host *` with `ProxyJump bastion` also names the bastion for itself: the list ends there.
    if let own = jumpHosts.firstIndex(where: { isSameEndpoint($0.host, ownEndpoint) }) {
        jumpHosts.removeSubrange(own...)
    }

    if let jumpHostID = server.jumpHostID {
        if visited.contains(jumpHostID) {
            throw AuthResolutionError.jumpHostCycle(server.displayName)
        }

        let descriptor = FetchDescriptor<ServerProfile>(predicate: #Predicate { $0.id == jumpHostID })
        guard let jumpServer = try? context.fetch(descriptor).first else {
            throw AuthResolutionError.jumpHostNotFound(server.displayName)
        }

        let jumpSnapshot = ServerSnapshot(server: jumpServer)
        let jumpConfig = try resolveConfig(for: jumpSnapshot)
        let jumpProxyOutcome = try await resolveProxyHops(
            from: jumpConfig,
            server: jumpSnapshot,
            context: context,
            keyResolver: keyResolver,
            secureStore: secureStore,
            visited: visited,
            visitedEndpoints: visitedEndpoints
        )
        failures.append(contentsOf: jumpProxyOutcome.unlockFailures)
        readFailures.append(contentsOf: jumpProxyOutcome.readFailures)
        hops.append(contentsOf: jumpProxyOutcome.hops)

        let jumpHost = resolvedEndpoint(of: jumpSnapshot, config: jumpConfig)
        let jumpOutcome = try await resolveJumpHostAuthentication(
            server: jumpSnapshot,
            config: jumpConfig,
            context: context,
            keyResolver: keyResolver,
            secureStore: secureStore
        )
        failures.append(contentsOf: jumpOutcome.unlockFailures)
        readFailures.append(contentsOf: jumpOutcome.readFailures)
        // Hops only carry direct-tcpip channels, so the agent is never offered to a jump host (#33 review M1).
        hops.append(SSHProxyHop(host: jumpHost, authentication: jumpOutcome.auth, forwardAgent: false))

        // The import saves only the first ProxyJump host, so the hosts after the saved one still count.
        if let saved = jumpHosts.firstIndex(where: {
            $0.server.id == jumpHostID || isSameEndpoint($0.host, jumpHost)
        }) {
            jumpHosts.removeSubrange(...saved)
        } else {
            jumpHosts.removeAll()
        }
    } else if config?.proxyCommand != nil {
        throw SSHConfigError.invalidConfig(
            "The SSH config reaches \(server.displayName) with ProxyCommand, which Termex cannot run. Edit the server and choose a jump host, or import a config without ProxyCommand."
        )
    }

    guard !jumpHosts.isEmpty else { return (hops, failures, readFailures) }
    let descriptor = FetchDescriptor<KeyRecord>(sortBy: [SortDescriptor(\.name)])
    let configRecords = (try? context.fetch(descriptor)) ?? []
    let certificates = (try? context.fetch(FetchDescriptor<CertificateRecord>(sortBy: [SortDescriptor(\.name)]))) ?? []
    let certificateLookup = Dictionary(certificates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    for jumpHost in jumpHosts {
        if hops.isEmpty {
            if visited.contains(jumpHost.server.id)
                || visitedEndpoints.contains(where: { isSameEndpoint($0, jumpHost.host) }) {
                throw AuthResolutionError.jumpHostCycle(server.displayName)
            }
            let routeOutcome = try await resolveProxyHops(
                from: jumpHost.config,
                server: jumpHost.server,
                context: context,
                keyResolver: keyResolver,
                secureStore: secureStore,
                visited: visited,
                visitedEndpoints: visitedEndpoints
            )
            failures.append(contentsOf: routeOutcome.unlockFailures)
            readFailures.append(contentsOf: routeOutcome.readFailures)
            hops.append(contentsOf: routeOutcome.hops)
        }

        if jumpHost.isSaved {
            let hopOutcome = try await resolveJumpHostAuthentication(
                server: jumpHost.server,
                config: jumpHost.config,
                context: context,
                keyResolver: keyResolver,
                secureStore: secureStore
            )
            failures.append(contentsOf: hopOutcome.unlockFailures)
            readFailures.append(contentsOf: hopOutcome.readFailures)
            hops.append(SSHProxyHop(host: jumpHost.host, authentication: hopOutcome.auth, forwardAgent: false))
            continue
        }

        // OpenSSH's default identity names apply when no IdentityFile is set (#33).
        let hasIdentityFiles = !(jumpHost.config?.identityFilesForKeyMatching.isEmpty ?? true)
        guard hasIdentityFiles else {
            throw AuthResolutionError.missingProxyJumpCredentials(jumpHost.host.hostname)
        }

        let preferredIDs = preferredKeyIDs(from: jumpHost.config, records: configRecords)
        let keyResult = await keyResolver.loadKeyMaterials(
            records: configRecords,
            certificateLookup: certificateLookup,
            identitiesOnly: true,
            preferredKeyIDs: preferredIDs,
            preferredCertificateIDs: []
        )
        failures.append(contentsOf: keyResult.unlockFailures)
        let hopFsPaths = unmatchedIdentityFilePaths(config: jumpHost.config, records: configRecords)
        let hopFsResult = await keyResolver.loadFilesystemKeyMaterials(from: hopFsPaths)
        failures.append(contentsOf: hopFsResult.unlockFailures)
        let hopMaterials = keyResult.materials + hopFsResult.materials
        let hopReadFailures = keyResult.readFailures + hopFsResult.readFailures

        if !hopMaterials.isEmpty {
            readFailures.append(contentsOf: hopReadFailures)
            let auth: SSHAuthentication = .keys(hopMaterials)
            hops.append(SSHProxyHop(host: jumpHost.host, authentication: auth, forwardAgent: false))
            continue
        }
        if !hopReadFailures.isEmpty {
            throw AuthResolutionError.keyUnreadable(hopReadFailures)
        }
        throw AuthResolutionError.missingProxyJumpCredentials(jumpHost.host.hostname)
    }
    return (hops, failures, readFailures)
}

func preferredKeyIDs(
    from config: ResolvedHostConfig?,
    server: ServerSnapshot,
    records: [KeyRecord],
    globalDefaultKeyID: String? = nil
) -> [String] {
    let preferredIDs = effectivePreferredKeyIDs(
        manuallySelected: server.preferredKeyIDs,
        config: config,
        server: server,
        records: records
    )
    // Nothing is chosen for this server, so the Default Key goes before a key that merely has one
    // of OpenSSH's default names.
    guard server.preferredKeyIDs.isEmpty,
          configuredKeyIDs(for: config, records: records).isEmpty,
          let globalDefaultKeyID,
          records.contains(where: { $0.keychainID == globalDefaultKeyID }) else {
        return preferredIDs
    }
    return [globalDefaultKeyID] + preferredIDs.filter { $0 != globalDefaultKeyID }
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
    // `IdentityFile none` names no file.
    return config.identityFiles.filter { path in
        path.lowercased() != "none" && importedKeyRecords(matchingIdentityFile: path, in: records).isEmpty
    }
}

/// Imports name a key after its file without the extension, so that form counts when no key has the
/// full file name. A default name never does: `id_ed25519.work` is not the key `id_ed25519`.
private func importedKeyRecords(matchingIdentityFile path: String, in records: [KeyRecord]) -> [KeyRecord] {
    let fileName = URL(fileURLWithPath: path).lastPathComponent
    let exactMatches = records.filter { $0.name == fileName || $0.displayName == fileName }
    guard exactMatches.isEmpty else { return exactMatches }

    let stem = (fileName as NSString).deletingPathExtension
    let isDefaultName = ResolvedHostConfig.openSSHDefaultIdentityFiles.contains {
        ($0 as NSString).lastPathComponent == stem
    }
    return isDefaultName ? [] : records.filter { $0.name == stem || $0.displayName == stem }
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
    let matchedIDs = Set(config.identityFilesForKeyMatching.flatMap {
        importedKeyRecords(matchingIdentityFile: $0, in: records).map(\.keychainID)
    })
    return records.map(\.keychainID).filter { matchedIDs.contains($0) }
}

/// The stored keys that an explicit IdentityFile names, without OpenSSH's default names.
private func configuredKeyIDs(for config: ResolvedHostConfig?, records: [KeyRecord]) -> [String] {
    guard let config, !config.identityFiles.isEmpty else { return [] }
    return matchingImportedKeyIDs(for: config, records: records)
}

func effectivePreferredKeyIDs(
    manuallySelected: [String],
    config: ResolvedHostConfig?,
    server: ServerSnapshot,
    records: [KeyRecord]
) -> [String] {
    let selected = manuallySelected.isEmpty ? server.preferredKeyIDs : manuallySelected
    guard !selected.isEmpty else {
        return matchingImportedKeyIDs(for: config, records: records)
    }
    // The keys ticked for the server come first, led by those that the config names too. A default
    // name is only a guess and never joins them.
    let configured = configuredKeyIDs(for: config, records: records)
    let confirmed = selected.filter { configured.contains($0) }
    let others = selected.filter { !configured.contains($0) }
    return confirmed + others + configured.filter { !selected.contains($0) }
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
