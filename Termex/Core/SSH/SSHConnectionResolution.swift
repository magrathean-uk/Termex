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

/// The login that a typed password was asked for: a password never goes to another one.
struct JumpHostLogin: Hashable, Sendable {
    let hostname: String
    let port: Int
    let username: String

    init(hostname: String, port: Int, username: String) {
        self.hostname = hostname.lowercased()
        self.port = port
        self.username = username
    }

    init(_ host: SSHHost) {
        self.init(hostname: host.hostname, port: host.port, username: host.username)
    }
}

/// What the user typed after refused logins, each password for the one server that refused it.
struct TypedPasswords: Sendable {
    private(set) var destination: String?
    private(set) var jumpHosts: [JumpHostLogin: String] = [:]

    /// `jumpHost` is nil when the destination asked.
    mutating func set(_ password: String, for jumpHost: JumpHostLogin?) {
        if let jumpHost {
            jumpHosts[jumpHost] = password
        } else {
            destination = password
        }
    }
}

/// The credentials of a jump host cannot be used. It says which host needs them, because the user
/// opened another server and must not correct or answer for that one.
struct JumpHostCredentialsError: LocalizedError {
    let name: String
    let host: SSHHost
    let reason: AuthResolutionError

    var login: JumpHostLogin { JumpHostLogin(host) }

    var errorDescription: String? {
        "\(jumpHostLabel(name, host)): \(reason.localizedDescription)"
    }
}

/// A saved password or key exists, or may exist, and could not be read. Nothing is wrong with the
/// server or the key, so the user can simply try again.
struct SecretUnavailableError: LocalizedError, Equatable {
    let message: String

    var errorDescription: String? { message }

    init(message: String) {
        self.message = message
    }

    /// Nil when none of the failures is of this kind.
    init?(_ failures: [KeyReadFailure]) {
        let messages = failures.filter(\.isTemporary).map(\.message)
        guard !messages.isEmpty else { return nil }
        self.init(message: messages.joined(separator: "\n"))
    }

    /// The same for a jump host, so that the user knows which host it is about.
    func naming(jumpHost name: String, _ host: SSHHost) -> SecretUnavailableError {
        SecretUnavailableError(message: "\(jumpHostLabel(name, host)): \(message)")
    }
}

private func jumpHostLabel(_ name: String, _ host: SSHHost) -> String {
    "Jump host \(name) (\(host.username)@\(host.hostname):\(host.port))"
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
    /// The key is stored, or may be, and only could not be read at this moment.
    var isTemporary = false

    var message: String {
        "Key \(displayName) could not be read: \(reason)."
    }
}

struct KeyResolutionResult: Sendable {
    let materials: [SSHKeyMaterial]
    let unlockFailures: [KeyUnlockFailure]
    var readFailures: [KeyReadFailure] = []
    /// Chosen certificates that belong to none of the keys.
    var unusedCertificates: [String] = []
}

struct AuthResolutionOutcome: Sendable {
    let auth: SSHAuthentication
    let unlockFailures: [KeyUnlockFailure]
    /// Keys that were left out while another login method remained.
    var readFailures: [KeyReadFailure] = []
    /// What else the connection report says about the choice of keys and certificates.
    var notes: [String] = []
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
        let attachedCertificateIDs = Set(orderedKeys.flatMap(\.certificateIDs))
        let unusedCertificates = orderedKeys.isEmpty ? [] : preferredCertificateIDs
            .filter { !attachedCertificateIDs.contains($0) }
            .compactMap { certificateLookup[$0]?.displayName }
        for record in orderedKeys {
            func reportUnavailable(_ subject: String, _ cause: SecretUnavailability) {
                readFailures.append(
                    KeyReadFailure(
                        keychainID: record.keychainID,
                        displayName: record.displayName,
                        reason: cause.message(for: subject),
                        isTemporary: true
                    )
                )
            }
            let keyData: Data
            switch secureStore.lookUp(record.keychainID) {
            case .found(let data):
                keyData = data
            case .missing:
                readFailures.append(
                    KeyReadFailure(
                        keychainID: record.keychainID,
                        displayName: record.displayName,
                        reason: "its data is missing from the keychain"
                    )
                )
                continue
            case .unavailable(let cause):
                reportUnavailable("its data", cause)
                continue
            }

            let prompt = KeyPrompt(keychainID: record.keychainID, displayName: record.displayName)
            var storedPassphrase: String?
            switch secureStore.lookUpText(record.passphraseKeychainID) {
            case .found(let passphrase):
                storedPassphrase = passphrase
            case .missing:
                break
            case .unavailable(let cause):
                // Asking for it would look as if none had been saved.
                if (try? OpenSSHPrivateKeyParser.isEncrypted(keyData)) == true {
                    reportUnavailable("its saved passphrase", cause)
                    continue
                }
            }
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
        return KeyResolutionResult(
            materials: materials,
            unlockFailures: failures,
            readFailures: readFailures,
            unusedCertificates: unusedCertificates
        )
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
            let parsedKeys = try await parseAuthenticationPrivateKeys(keyData, passphrase: nil)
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
                let parsedKeys = try await parseAuthenticationPrivateKeys(
                    keyData,
                    passphrase: storedPassphrase
                )
                await MainActor.run {
                    KeyUnlockCache.shared.storePassphrase(storedPassphrase, for: prompt.keychainID)
                }
                return (parsedKeys, false, nil)
            } catch OpenSSHKeyFileError.wrongPassphrase {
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
            let parsedKeys = try await parseAuthenticationPrivateKeys(
                keyData,
                passphrase: passphrase
            )
            await MainActor.run {
                KeyUnlockCache.shared.storePassphrase(passphrase, for: prompt.keychainID)
            }
            return (parsedKeys, false, nil)
        } catch OpenSSHKeyFileError.wrongPassphrase {
            await MainActor.run {
                KeyUnlockCache.shared.clear(id: prompt.keychainID)
            }
            return ([], true, "the passphrase did not unlock it")
        } catch {
            // The prompt may have stored the passphrase already. One that opened nothing must not stay,
            // or the next attempt uses it again without asking.
            await MainActor.run {
                KeyUnlockCache.shared.clear(id: prompt.keychainID)
            }
            return ([], false, Self.readReason(error))
        }
    }

    private static func readReason(_ error: Error) -> String {
        if let fileError = error as? OpenSSHKeyFileError {
            switch fileError {
            case .wrongPassphrase:
                return "the passphrase did not unlock it"
            case .publicKeyMismatch:
                return "its public and private parts do not belong together"
            case .encryptedPEM:
                return "it is encrypted in an older format; run ssh-keygen -p -f <file> on a computer and import the result"
            case .unsupportedRSAKeySize:
                return "it is an RSA key outside the supported 2048 to 8192 bits"
            }
        }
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

    /// A passphrase can take seconds to turn into a key, and the connection is set up on the main actor.
    private func parseAuthenticationPrivateKeys(
        _ keyData: Data,
        passphrase: String?
    ) async throws -> [NIOSSHPrivateKey] {
        try await Self.parsePrivateKeys(
            keyData,
            passphrase: passphrase,
            securityKeyProvider: securityKeyProvider
        ).keys
    }

    /// The library does not mark its keys as Sendable. Nothing else holds these.
    private struct ParsedPrivateKeys: @unchecked Sendable {
        let keys: [NIOSSHPrivateKey]
    }

    @concurrent
    private static func parsePrivateKeys(
        _ keyData: Data,
        passphrase: String?,
        securityKeyProvider: (any OpenSSHSecurityKeySignProvider)?
    ) async throws -> ParsedPrivateKeys {
        if let securityKeyProvider,
           let privateKey = try? OpenSSHPrivateKeyParser.securityKeyPrivateKey(
               keyData,
               passphrase: passphrase,
               provider: securityKeyProvider
           )
        {
            return ParsedPrivateKeys(keys: [privateKey])
        }
        return ParsedPrivateKeys(
            keys: try OpenSSHPrivateKeyParser.parseKeyVariants(keyData, passphrase: passphrase)
        )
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
                let shownPath = (expandedPath as NSString).abbreviatingWithTildeInPath
                readFailures.append(
                    KeyReadFailure(keychainID: prompt.keychainID, displayName: filename, reason: "it is not imported, and \(shownPath) could not be opened")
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

/// Newest first and without the expired ones, because a server counts every refused offer. A
/// renewed certificate from the same authority stands in for an expired ticked one. If none is
/// valid the newest is still offered: the clock of the device may be wrong.
func offeredCertificates(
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

/// The SSH config of a saved server, with the host, port and user that a connection uses. What is
/// saved wins, as an option on the command line does in ssh, so an edit always takes effect and a
/// new config never sends a saved password to another host. The config fills in what is left open:
/// the address behind an alias that is saved as the host name, and the port while the saved one is
/// 22, which is also what a server has whose port nobody entered.
func resolveConfig(
    for server: ServerSnapshot,
    configStorage: ConfigStorage = .standard
) throws -> ResolvedHostConfig? {
    do {
        return try resolveConfig(
            name: server.name, hostname: server.hostname, port: server.port, username: server.username
        ) { try ConfigStore.resolveHost($0, savedPort: server.port, storage: configStorage) }
    } catch ConfigStoreError.missingBookmark {
        return nil
    }
}

/// The same with any config, so that an import compares the routes that connections really take.
func resolveConfig(
    name: String,
    hostname: String,
    port: Int,
    username: String,
    lookup: (String) throws -> ResolvedHostConfig?
) rethrows -> ResolvedHostConfig? {
    let saved = try resolveSavedConfig(name: name, hostname: hostname, lookup: lookup)
    guard var config = expandingLoginTokens(in: saved, user: username, port: port) else { return nil }
    if config.hostAlias != hostname {
        // Found by the name of the server, which stands for no address of its own.
        config.hostName = try lookup(hostname)?.hostName ?? hostname
    }
    if port != 22 {
        config.port = port
    }
    if !username.isEmpty {
        config.user = username
    }
    expandProxyJumpTokens(in: &config, user: config.user ?? username, port: config.port ?? port)
    return config
}

/// Fills in the `%r`, `%h`, `%n` and `%p` of the jump hosts with the login that they lead to, as ssh
/// does. A jump host with any other token stays as written, and `resolveProxyHops` refuses it.
private func expandProxyJumpTokens(in config: inout ResolvedHostConfig, user: String, port: Int) {
    let values: [Character: String] = [
        "%": "%", "r": user, "h": config.hostName, "n": config.hostAlias, "p": String(port)
    ]
    config.proxyJump = config.proxyJump.map { jump in
        var result = ""
        var isToken = false
        for character in jump {
            if isToken {
                guard let value = values[character] else { return jump }
                result += value
                isToken = false
            } else if character == "%" {
                isToken = true
            } else {
                result.append(character)
            }
        }
        return isToken ? jump : result
    }
}

private func expandingLoginTokens(in config: ResolvedHostConfig?, user: String, port: Int) -> ResolvedHostConfig? {
    var config = config
    config?.expandLoginTokens(user: user, port: port)
    return config
}

func loadPassword(from server: ServerSnapshot, secureStore: SecureStoreAdapter = .live) -> String? {
    loadSecureString(id: server.passwordKeychainID, secureStore: secureStore)
}

func loadSecureString(id: String?, secureStore: SecureStoreAdapter = .live) -> String? {
    guard case .found(let value) = secureStore.lookUpText(id) else { return nil }
    return value
}

func resolveAuthentication(
    server: ServerSnapshot,
    config: ResolvedHostConfig?,
    context: any ConnectionRecordSource,
    keyResolver: KeyMaterialResolver,
    passwordOverride: String? = nil,
    secureStore: SecureStoreAdapter = .live
) async throws -> AuthResolutionOutcome {
    // Exactly as typed: a password can start or end with a space.
    var password = passwordOverride?.nonEmpty
    var passwordProblem: SecretUnavailableError?
    // In Auto the SSH config may rule a saved password out. One that the user typed just now counts.
    let mayUseSavedPassword = server.authMode != .auto || config?.allowsPassword ?? true
    if password == nil, mayUseSavedPassword {
        switch secureStore.lookUpText(server.passwordKeychainID) {
        case .found(let saved):
            password = saved
        case .missing:
            break
        case .unavailable(let cause):
            passwordProblem = SecretUnavailableError(
                message: cause.message(for: "The saved password for \(server.displayName)") + "."
            )
        }
    }
    // Before any key is read: unlocking one would ask for a passphrase that this login does not need.
    let needsPassword = server.authMode == .password || (server.authMode == .auto && config?.allowsKeys == false)
    if needsPassword, let password {
        return AuthResolutionOutcome(auth: .password(password), unlockFailures: [])
    }
    if needsPassword, let passwordProblem {
        throw passwordProblem
    }
    if needsPassword, server.authMode == .auto {
        throw AuthResolutionError.missingPassword
    }
    let records: [KeyRecord]
    let certificateLookup: [UUID: CertificateRecord]
    do {
        (records, certificateLookup) = try context.savedCredentials()
    } catch let error as ConnectionStoreReadError {
        // As with a saved password that cannot be read, Auto goes on with what is left: the password
        // and the key files of the SSH config that can be opened.
        guard server.authMode == .auto, let password else { throw error }
        let files = await keyResolver.loadFilesystemKeyMaterials(
            from: unmatchedIdentityFilePaths(config: config, records: [])
        )
        try Task.checkCancellation()
        return AuthResolutionOutcome(
            auth: files.materials.isEmpty
                ? .password(password)
                : .keysThenPassword(keys: files.materials, password: password),
            unlockFailures: files.unlockFailures,
            notes: ["\(error.localizedDescription) None of them was offered."]
        )
    }
    // Without a saved password, only a stored key that the SSH config names for this server can stand in.
    if server.authMode == .password, configuredKeyIDs(for: config, records: records).isEmpty {
        throw AuthResolutionError.missingPassword
    }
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
    var unusableKeysError: (any Error)? = SecretUnavailableError(readFailures)
    if unusableKeysError == nil, !readFailures.isEmpty {
        unusableKeysError = AuthResolutionError.keyUnreadable(readFailures)
    }

    var notes = keyResult.unusedCertificates.map {
        "Certificate \($0) was not offered: it belongs to none of the keys for this login."
    } + identityFilesMatchedByNameOnly(config: config, records: records)
    if server.authMode == .auto, let passwordProblem {
        notes.append(passwordProblem.message)
    }
    func outcome(_ auth: SSHAuthentication) -> AuthResolutionOutcome {
        AuthResolutionOutcome(
            auth: auth,
            unlockFailures: unlockFailures,
            readFailures: readFailures,
            notes: notes
        )
    }

    switch server.authMode {
    case .password:
        guard !keyMaterials.isEmpty else {
            throw unusableKeysError ?? AuthResolutionError.missingPassword
        }
        return outcome(.keys(keyMaterials))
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
        return outcome(.keys(keyMaterials))
    case .auto:
        if !keyMaterials.isEmpty, let password {
            return outcome(.keysThenPassword(keys: keyMaterials, password: password))
        }
        if !keyMaterials.isEmpty {
            return outcome(.keys(keyMaterials))
        }
        if let password {
            return outcome(.password(password))
        }
        if let passwordProblem {
            throw passwordProblem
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

/// The credentials for one login, the destination or a jump host. `typedPassword` is what the user
/// entered for exactly this login after it was refused.
func resolveLogin(
    server: ServerSnapshot,
    config: ResolvedHostConfig?,
    context: any ConnectionRecordSource,
    keyResolver: KeyMaterialResolver,
    typedPassword: String?,
    secureStore: SecureStoreAdapter
) async throws -> AuthResolutionOutcome {
    if server.authMode != .auto, let typedPassword, !typedPassword.isEmpty {
        // It goes alone: sending the refused keys again would use up the attempts that the server
        // allows. Auto keeps its keys, because a server can ask for a key and a password together.
        return AuthResolutionOutcome(auth: .password(typedPassword), unlockFailures: [])
    }
    return try await resolveAuthentication(
        server: server,
        config: config,
        context: context,
        keyResolver: keyResolver,
        passwordOverride: typedPassword,
        secureStore: secureStore
    )
}

/// Like `resolveLogin`, but an error names the jump host. Its missing password must not look like
/// one that the destination asks for.
private func resolveJumpHostLogin(
    server: ServerSnapshot,
    config: ResolvedHostConfig?,
    host: SSHHost,
    context: any ConnectionRecordSource,
    keyResolver: KeyMaterialResolver,
    typedPasswords: [JumpHostLogin: String],
    secureStore: SecureStoreAdapter
) async throws -> AuthResolutionOutcome {
    do {
        return try await resolveLogin(
            server: server,
            config: config,
            context: context,
            keyResolver: keyResolver,
            typedPassword: typedPasswords[JumpHostLogin(host)],
            secureStore: secureStore
        )
    } catch let reason as AuthResolutionError {
        throw JumpHostCredentialsError(name: server.displayName, host: host, reason: reason)
    } catch let error as SecretUnavailableError {
        throw error.naming(jumpHost: server.displayName, host)
    }
}

/// Where a server is reached. `config` comes from `resolveConfig(for:)`, which decides between the
/// saved values and those of the SSH config.
func resolvedEndpoint(
    of server: ServerSnapshot,
    config: ResolvedHostConfig?,
    sshfpCheckDefault: Bool = false
) -> SSHHost {
    SSHHost(
        hostname: config?.hostName ?? server.hostname,
        port: config?.port ?? server.port,
        username: config?.user ?? server.username,
        sshfpCheck: server.sshfpCheckOverride ?? sshfpCheckDefault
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
    fallbackUsername: String,
    configStorage: ConfigStorage
) throws -> ConfiguredJumpHost {
    let parsed = parseProxyJumpToken(token)
    let configHost = try ConfigStore.resolveHost(parsed.host, storage: configStorage)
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
    } else if let id = SSHConfigImportSupport.resolveJumpHostID(
        from: [token],
        availableServers: profiles,
        configLookup: { try? ConfigStore.resolveHost($0, storage: configStorage) }
    ), let named = profiles.first(where: { $0.id == id }) {
        // Linked as the import links it. It is reached where a login to that server goes, so its
        // credentials are not offered to another host.
        let server = ServerSnapshot(server: named)
        let config = try resolveConfig(for: server, configStorage: configStorage)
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
    if var expanded = config {
        expandProxyJumpTokens(in: &expanded, user: host.username, port: host.port)
        config = expanded
    }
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

struct ProxyHopsOutcome {
    var hops: [SSHProxyHop]
    var unlockFailures: [KeyUnlockFailure]
    var readFailures: [KeyReadFailure]
    var notes: [String]
}

/// The jump host saved with the server decides the route. Without one the SSH config does, as in
/// ssh: the first ProxyJump host is reached through its own jump host, each later one through the
/// one before it.
func resolveProxyHops(
    from config: ResolvedHostConfig?,
    server: ServerSnapshot,
    context: any ConnectionRecordSource,
    keyResolver: KeyMaterialResolver,
    secureStore: SecureStoreAdapter = .live,
    typedPasswords: [JumpHostLogin: String] = [:],
    configStorage: ConfigStorage = .standard,
    visited: Set<UUID> = [],
    visitedEndpoints: [SSHHost] = []
) async throws -> ProxyHopsOutcome {
    var hops: [SSHProxyHop] = []
    var failures: [KeyUnlockFailure] = []
    var readFailures: [KeyReadFailure] = []
    var notes: [String] = []
    let sshfpCheckDefault = await MainActor.run { AppSettings.shared.defaultSSHFPCheck }
    var visited = visited
    visited.insert(server.id)
    let ownEndpoint = resolvedEndpoint(of: server, config: config)
    let visitedEndpoints = visitedEndpoints + [ownEndpoint]

    var tokens = config?.proxyJump ?? []
    if tokens.contains(where: { $0.contains("%") }) {
        // A saved jump host decides the route, so the server stays reachable through it.
        guard server.jumpHostID != nil else {
            throw SSHConfigError.invalidConfig(
                "The SSH config reaches \(server.displayName) through a jump host with a % token that Termex cannot fill in. Termex knows %h, %n, %p and %r. Edit the server and choose a jump host, or import a config without that token."
            )
        }
        tokens = []
    }
    let profiles = tokens.isEmpty ? [] : try context.savedServers()
    var jumpHosts = try tokens.map {
        try resolveConfiguredJumpHost(
            $0, profiles: profiles, fallbackUsername: server.username, configStorage: configStorage
        )
    }
    // `Host *` with `ProxyJump bastion` also names the bastion for itself: the list ends there.
    if let own = jumpHosts.firstIndex(where: { isSameEndpoint($0.host, ownEndpoint) }) {
        jumpHosts.removeSubrange(own...)
    }

    if let jumpHostID = server.jumpHostID {
        if visited.contains(jumpHostID) {
            throw AuthResolutionError.jumpHostCycle(server.displayName)
        }

        guard let jumpServer = try context.savedServer(id: jumpHostID) else {
            throw AuthResolutionError.jumpHostNotFound(server.displayName)
        }

        let jumpSnapshot = ServerSnapshot(server: jumpServer)
        let jumpConfig = try resolveConfig(for: jumpSnapshot, configStorage: configStorage)
        let jumpProxyOutcome = try await resolveProxyHops(
            from: jumpConfig,
            server: jumpSnapshot,
            context: context,
            keyResolver: keyResolver,
            secureStore: secureStore,
            typedPasswords: typedPasswords,
            configStorage: configStorage,
            visited: visited,
            visitedEndpoints: visitedEndpoints
        )
        failures.append(contentsOf: jumpProxyOutcome.unlockFailures)
        readFailures.append(contentsOf: jumpProxyOutcome.readFailures)
        notes.append(contentsOf: jumpProxyOutcome.notes)
        hops.append(contentsOf: jumpProxyOutcome.hops)

        let jumpHost = resolvedEndpoint(
            of: jumpSnapshot, config: jumpConfig, sshfpCheckDefault: sshfpCheckDefault
        )
        let jumpOutcome = try await resolveJumpHostLogin(
            server: jumpSnapshot,
            config: jumpConfig,
            host: jumpHost,
            context: context,
            keyResolver: keyResolver,
            typedPasswords: typedPasswords,
            secureStore: secureStore
        )
        failures.append(contentsOf: jumpOutcome.unlockFailures)
        readFailures.append(contentsOf: jumpOutcome.readFailures)
        notes.append(contentsOf: jumpOutcome.notes)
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
    } else if config?.matchSetting != nil {
        throw matchSettingRefusal(for: server.displayName)
    } else if config?.proxyCommand != nil {
        throw SSHConfigError.invalidConfig(
            "The SSH config reaches \(server.displayName) with ProxyCommand, which Termex cannot run. Edit the server and choose a jump host, or import a config without ProxyCommand."
        )
    }

    guard !jumpHosts.isEmpty else {
        return ProxyHopsOutcome(hops: hops, unlockFailures: failures, readFailures: readFailures, notes: notes)
    }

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
                typedPasswords: typedPasswords,
                configStorage: configStorage,
                visited: visited,
                visitedEndpoints: visitedEndpoints
            )
            failures.append(contentsOf: routeOutcome.unlockFailures)
            readFailures.append(contentsOf: routeOutcome.readFailures)
            notes.append(contentsOf: routeOutcome.notes)
            hops.append(contentsOf: routeOutcome.hops)
        }

        // A later hop needs no route of its own, but its address and login must be known.
        if jumpHost.server.jumpHostID == nil, jumpHost.config?.matchSetting != nil {
            throw matchSettingRefusal(for: jumpHost.host.hostname)
        }
        var hopHost = jumpHost.host
        hopHost.sshfpCheck = jumpHost.server.sshfpCheckOverride ?? sshfpCheckDefault

        if jumpHost.isSaved {
            let hopOutcome = try await resolveJumpHostLogin(
                server: jumpHost.server,
                config: jumpHost.config,
                host: hopHost,
                context: context,
                keyResolver: keyResolver,
                typedPasswords: typedPasswords,
                secureStore: secureStore
            )
            failures.append(contentsOf: hopOutcome.unlockFailures)
            readFailures.append(contentsOf: hopOutcome.readFailures)
            notes.append(contentsOf: hopOutcome.notes)
            hops.append(SSHProxyHop(host: hopHost, authentication: hopOutcome.auth, forwardAgent: false))
            continue
        }

        if let typedPassword = typedPasswords[JumpHostLogin(hopHost)], !typedPassword.isEmpty {
            hops.append(SSHProxyHop(host: hopHost, authentication: .password(typedPassword), forwardAgent: false))
            continue
        }
        func unusable(_ reason: AuthResolutionError) -> JumpHostCredentialsError {
            JumpHostCredentialsError(name: jumpHost.host.hostname, host: hopHost, reason: reason)
        }

        // OpenSSH's default identity names apply when no IdentityFile is set (#33).
        let hasIdentityFiles = !(jumpHost.config?.identityFilesForKeyMatching.isEmpty ?? true)
        guard hasIdentityFiles else {
            throw unusable(.missingProxyJumpCredentials(jumpHost.host.hostname))
        }

        let (configRecords, certificateLookup) = try context.savedCredentials()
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
            notes.append(contentsOf: identityFilesMatchedByNameOnly(config: jumpHost.config, records: configRecords))
            let auth: SSHAuthentication = .keys(hopMaterials)
            hops.append(SSHProxyHop(host: hopHost, authentication: auth, forwardAgent: false))
            continue
        }
        if let unavailable = SecretUnavailableError(hopReadFailures) {
            throw unavailable.naming(jumpHost: jumpHost.host.hostname, hopHost)
        }
        if !hopReadFailures.isEmpty {
            throw unusable(.keyUnreadable(hopReadFailures))
        }
        throw unusable(.missingProxyJumpCredentials(jumpHost.host.hostname))
    }
    return ProxyHopsOutcome(hops: hops, unlockFailures: failures, readFailures: readFailures, notes: notes)
}

private func matchSettingRefusal(for name: String) -> SSHConfigError {
    .invalidConfig(
        "The SSH config sets HostName, User, Port or IdentityFile for \(name) in a Match block, which Termex cannot check. Edit the server and choose a jump host, or import a config without that setting in the Match block."
    )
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
    // Two folders can hold a file of the same name. A key named after its folder too, such as
    // `acme/id_ed25519`, is the one meant.
    let folderMatches = records.filter { isNamedAfterFolder($0, of: path) }
    guard folderMatches.isEmpty else { return folderMatches }

    let exactMatches = records.filter { $0.name == fileName || $0.displayName == fileName }
    guard exactMatches.isEmpty else { return exactMatches }

    let stem = (fileName as NSString).deletingPathExtension
    let isDefaultName = ResolvedHostConfig.openSSHDefaultIdentityFiles.contains {
        ($0 as NSString).lastPathComponent == stem
    }
    return isDefaultName ? [] : records.filter { $0.name == stem || $0.displayName == stem }
}

private func isNamedAfterFolder(_ record: KeyRecord, of path: String) -> Bool {
    let suffix = "/" + record.name
    guard record.name.contains("/") else { return false }
    // An import drops the extension of the file name.
    return path.hasSuffix(suffix) || (path as NSString).deletingPathExtension.hasSuffix(suffix)
}

/// For the connection report. A key from the `.ssh` folder is named after its file, so the file of
/// another folder can have the same name and be another key: that choice is only a guess.
private func identityFilesMatchedByNameOnly(config: ResolvedHostConfig?, records: [KeyRecord]) -> [String] {
    guard let config else { return [] }
    return config.identityFiles.compactMap { path in
        let file = URL(fileURLWithPath: path)
        let folder = file.deletingLastPathComponent().lastPathComponent
        guard path.contains("/"), folder != ".ssh",
              let match = importedKeyRecords(matchingIdentityFile: path, in: records).first,
              !isNamedAfterFolder(match, of: path) else { return nil }
        return "Key \(match.displayName) stands for \((path as NSString).abbreviatingWithTildeInPath) "
            + "because of its file name only. If that is another key, import it as \(folder)/\(file.lastPathComponent)."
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
    // In the order of the config lines: a server may allow only a few attempts.
    var seen = Set<String>()
    return config.identityFilesForKeyMatching
        .flatMap { importedKeyRecords(matchingIdentityFile: $0, in: records).map(\.keychainID) }
        .filter { seen.insert($0).inserted }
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
    // The host may be an IPv6 address in brackets.
    let separator = token.lastIndex(of: "@")
    let user = separator.map { String(token[..<$0]) }?.nonEmpty
    let hostPart = separator.map { String(token[token.index(after: $0)...]) } ?? token
    guard let address = SSHConfigAddress(hostPart), !address.host.isEmpty else {
        return (user, hostPart, nil)
    }
    return (user, address.host, address.port)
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
