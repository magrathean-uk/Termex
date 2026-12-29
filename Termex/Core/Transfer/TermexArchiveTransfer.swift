import CommonCrypto
import ConfigKit
import Crypto
import Foundation
import SSHCore
import SwiftData

struct TermexImportSummary {
    var insertedServers = 0
    var updatedServers = 0
    var insertedKeys = 0
    var updatedKeys = 0
    var insertedCertificates = 0
    var updatedCertificates = 0
    /// Known hosts are only ever added: a trusted key is never updated by an import.
    /// Hostname spelling does not matter, connect-time lookup is case-insensitive.
    var insertedKnownHosts = 0
    var insertedWorkplaces = 0
    var updatedWorkplaces = 0
    var insertedSnippets = 0
    var updatedSnippets = 0
    /// Servers whose login target (see `LoginTargets`) changed without a password in the archive; their
    /// password binding was cleared (the Keychain item is kept) and the password is asked for on next connect.
    var unboundServerPasswords = 0
    /// Servers whose own destination changed while agent forwarding was on. It was switched off,
    /// because the user allowed it for the old destination.
    var disabledAgentForwarding = 0
    /// Servers for which the archive allows agent forwarding and this device did not, or did for
    /// another destination.
    var enabledAgentForwarding = 0
    /// Servers in an archive made before the per-server settings were archived.
    var serversWithoutSettings = 0
    /// The archive was made before snippets were archived.
    var archiveLacksSnippets = false
    /// The plan this import applied; conflicts in it were left unapplied.
    var plan = ImportPlan()

    var summaryText: String {
        let parts = [
            countText(insertedServers + updatedServers, noun: "server"),
            countText(insertedKeys + updatedKeys, noun: "key"),
            countText(insertedCertificates + updatedCertificates, noun: "certificate"),
            countText(insertedKnownHosts, noun: "known host"),
            countText(insertedWorkplaces + updatedWorkplaces, noun: "workspace"),
            countText(insertedSnippets + updatedSnippets, noun: "snippet")
        ].filter { !$0.hasPrefix("0 ") }

        var text = parts.isEmpty ? "Archive imported." : "Imported \(parts.joined(separator: ", "))."
        let conflicts = plan.conflicts.count
        if conflicts > 0 {
            text += " Skipped \(countText(conflicts, noun: "conflicting host key")); the keys this device already trusts were kept."
        }
        if unboundServerPasswords > 0 {
            text += " Cleared the saved password binding for \(countText(unboundServerPasswords, noun: "server")) whose route (host, port, username, jump host chain or ssh_config) changed; add the password again in the server's settings before connecting."
        }
        if disabledAgentForwarding > 0 {
            text += " Switched off agent forwarding for \(countText(disabledAgentForwarding, noun: "server")) whose destination (host, port, username, jump host or ssh_config) changed; switch it on again in the server's settings if you trust the new destination."
        }
        if enabledAgentForwarding > 0 {
            text += " Agent forwarding is now on for \(countText(enabledAgentForwarding, noun: "server")), as set in the archive; switch it off in the server's settings if you do not trust the destination."
        }
        let skippedKeys = plan.duplicates.filter { $0.kind == .key }.flatMap(\.skipped)
        if !skippedKeys.isEmpty {
            let list = skippedKeys
                .map { "\($0.label) (\($0.fingerprint ?? "no fingerprint"))" }
                .joined(separator: ", ")
            let verb = skippedKeys.count == 1 ? "shares its" : "share their"
            text += " Skipped \(countText(skippedKeys.count, noun: "key")) that \(verb) id with another key copy: \(list)."
        }
        let differentKeys = plan.rejectedLabels(.differentPrivateKey)
        if !differentKeys.isEmpty {
            text += " Skipped \(countText(differentKeys.count, noun: "key")) whose private key does not match this device's copy, which was kept: \(differentKeys.joined(separator: ", "))."
        }
        let enclaveKeys = plan.rejectedLabels(.secureEnclaveKey)
        if !enclaveKeys.isEmpty {
            text += " Left out \(countText(enclaveKeys.count, noun: "Secure Enclave key")) that this device cannot open: \(enclaveKeys.joined(separator: ", ")). Such a key works only on the device that made it; use another key for the servers that need it."
        }
        let invalidServers = plan.rejectedLabels(.serverPort)
        if !invalidServers.isEmpty {
            text += " Skipped \(countText(invalidServers.count, noun: "server")) with a port outside 1 to 65535: \(invalidServers.joined(separator: ", "))."
        }
        let invalidForwards = plan.rejectedLabels(.forwardPort)
        if !invalidForwards.isEmpty {
            text += " Left out \(countText(invalidForwards.count, noun: "port forward")) with a port outside 1 to 65535: \(invalidForwards.joined(separator: ", "))."
        }
        let repeated = plan.duplicates.filter { $0.source == .incoming }.reduce(0) { $0 + $1.count - 1 }
        if repeated > 0 {
            text += " Ignored \(countText(repeated, noun: "repeated archive item"))."
        }
        if serversWithoutSettings > 0 {
            text += " This archive comes from an older version of Termex and does not hold the connection type, terminal options, keepalive, SSHFP check, agent forwarding and favourite mark of \(countText(serversWithoutSettings, noun: "server")). New servers use the defaults; servers that were already on this device keep theirs."
        }
        if archiveLacksSnippets {
            text += " It holds no snippets."
        }
        return text + " App settings are never part of an archive."
    }

    private func countText(_ count: Int, noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}

/// What an import reads from, or does to, the rest of the device besides the model
/// context and secure store. Production uses the live values; tests replace them.
struct TermexArchiveImportOptions {
    /// The ssh_config lookup `resolveConfig(for:)` performs (SSHConnectionResolution.swift),
    /// nil when no ssh_config is set up on this device.
    var configLookup: (String) throws -> ResolvedHostConfig? = Self.liveConfigLookup
    var saveModel: (ModelContext) throws -> Void = { try $0.save() }
    /// Whether this device's Secure Enclave can open an archived key reference.
    var canOpenSecureEnclaveKey: (Data) -> Bool = { (try? SecureEnclaveKeyStore.privateKey(from: $0)) != nil }

    static func liveConfigLookup(_ host: String) throws -> ResolvedHostConfig? {
        do {
            return try ConfigStore.resolveHost(host)
        } catch ConfigStoreError.missingBookmark {
            return nil
        }
    }
}

enum TermexArchiveTransferError: LocalizedError {
    case emptyPassword
    case passwordTooShort(minimum: Int)
    case passwordMismatch
    case invalidArchive
    case invalidPassword
    case futureArchiveVersion(Int)
    case inaccessibleSecret(String)
    case archiveTooLarge
    case exportTooLarge(maximumBytes: Int)
    case unsupportedSecurityParameters

    var errorDescription: String? {
        switch self {
        case .emptyPassword:
            return "Enter an archive password first."
        case .passwordTooShort(let minimum):
            return "Use an archive password of at least \(minimum) characters. The archive holds your private keys and passwords, and anyone who gets the file can try to guess a short password."
        case .passwordMismatch:
            return "The archive passwords do not match."
        case .invalidArchive:
            return "This file is not a valid Termex archive."
        case .invalidPassword:
            return "The archive password is incorrect, or the file is corrupted."
        case .futureArchiveVersion(let version):
            return "This archive was made by Termex archive format \(version), which is newer than this app can read. Update Termex and try again."
        case .inaccessibleSecret(let label):
            return "Couldn't read \(label) from secure storage. Unlock the device and try again."
        case .archiveTooLarge:
            return "This archive is too large to import on-device."
        case .exportTooLarge(let maximumBytes):
            let limit = Int64(maximumBytes).formatted(.byteCount(style: .memory))
            return "Nothing was exported. The archive would be larger than \(limit), and Termex could not import it again. Shorten or delete very long snippets, startup commands or environment variables, then export again."
        case .unsupportedSecurityParameters:
            return "This archive uses unsupported security parameters."
        }
    }
}

private struct TermexArchivePayload: Codable {
    var version: Int
    var createdAt: Date
    var appVersion: String
    var servers: [ArchivedServer]
    var keys: [ArchivedKey]
    var certificates: [ArchivedCertificate]
    var knownHosts: [ArchivedKnownHost]
    var workplaces: [ArchivedWorkplace]
    // Later additions are optional and keep the payload version, so that released versions still
    // read the archive and an older archive says "not known" instead of "empty".
    /// Always written, also when empty: nil means that the archive was made before snippets were archived.
    var snippets: [ArchivedSnippet]?
    /// Random bytes. The manifest holds a plain digest of this payload, which released versions
    /// require; without these bytes anyone could test a guess about the contents against it.
    var digestSalt: Data?
}

/// The five counts released versions compare. A new kind of item must not be added here.
struct TermexArchiveCountsV2: Codable, Hashable {
    var servers: Int
    var keys: Int
    var certificates: Int
    var knownHosts: Int
    var workplaces: Int
}

struct TermexArchiveChecksumV2: Codable, Hashable {
    var algorithm: String
    var payloadDigest: Data
}

struct TermexArchiveManifestV2: Codable, Hashable {
    var appVersion: String
    var archiveVersion: Int
    var createdAt: Date
    var counts: TermexArchiveCountsV2
    var checksum: TermexArchiveChecksumV2
}

private struct TermexArchiveDocumentV2: Codable {
    var manifest: TermexArchiveManifestV2
    var envelope: TermexArchiveEnvelope
}

private struct ArchivedServer: Codable {
    var id: UUID
    var name: String
    var hostname: String
    var port: Int
    var username: String
    var authModeRaw: String
    var identitiesOnly: Bool
    var portForwards: [PortForwardConfig]
    var jumpHostID: UUID?
    var usePersistentTmux: Bool
    var tmuxWorkingDirectory: String?
    var startupCommand: String?
    var startupSnippetIDs: [UUID]?
    var startupSnippetCommands: [String]?
    var environmentVariables: [ServerEnvironmentVariable]?
    var preferredKeyRecordIDs: [UUID]
    var preferredCertificateIDs: [UUID]
    var passwordData: Data?
    /// Always written: nil means that the archive was made before these settings were archived.
    var settings: ArchivedServerSettings?
}

/// The settings of one server that archives left out at first. One value holds them all, because
/// JSON leaves out nil: inside it an absent field means "not set", and only when the whole value
/// is absent are the settings unknown.
private struct ArchivedServerSettings: Codable {
    var connectionTransportRaw: String?
    var terminalTypeOverride: String?
    var textEncodingRaw: String?
    var mouseReportingOverride: Bool?
    var optionAsMetaOverride: Bool?
    var deleteSendsBackspaceOverride: Bool?
    var forceLineModeOverride: Bool?
    var allowClipboardWritingOverride: Bool?
    var closeOnDisconnectOverride: Bool?
    var keepAliveIntervalOverride: Int?
    var sshfpCheckOverride: Bool?
    var agentForwardingOverride: Bool?
    var isFavorite: Bool

    init(_ server: ServerProfile) {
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
        isFavorite = server.isFavorite
    }

    func apply(to server: ServerProfile) {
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
        server.isFavorite = isFavorite
    }
}

private extension ArchivedServer {
    var secretCount: Int { passwordData == nil ? 0 : 1 }
    var displayName: String { name.isEmpty ? hostname : name }
}

private struct ArchivedKey: Codable {
    var id: UUID
    var name: String
    var keyType: String
    var publicKeyData: Data?
    var fingerprint: String?
    var comment: String?
    var certificateIDs: [UUID]
    var privateKeyData: Data?
    var passphraseData: Data?
}

/// How an archived private key relates to the stored copies of its id.
private enum PrivateKeyFit {
    /// No stored copy holds a private key with other bytes, so the archived one is written.
    case writable
    /// A stored copy holds the same key in other bytes, such as another passphrase; it is kept.
    case sameKey
    /// It is another key than a stored copy, or cannot be told to be the same.
    case different
}

private extension ArchivedKey {
    /// A private key outweighs a passphrase: a passphrase alone cannot sign anything.
    var secretCount: Int { (privateKeyData == nil ? 0 : 2) + (passphraseData == nil ? 0 : 1) }

    /// Copies are the same key unless some key material both carry differs. A copy
    /// without a private key (or fingerprint) is compatible with one that has it.
    func isSameKey(as other: ArchivedKey) -> Bool {
        func agree<Value: Equatable>(_ lhs: Value?, _ rhs: Value?) -> Bool {
            guard let lhs, let rhs else { return true }
            return lhs == rhs
        }
        return agree(fingerprint, other.fingerprint)
            && agree(publicKeyData, other.publicKeyData)
            && agree(privateKeyData, other.privateKeyData)
    }

    /// Whether this could be the key a stored record holds: a fingerprint or public key both
    /// carry is equal (a field either lacks is compatible). The private key stays in the
    /// Keychain and is not compared. Only a compatible incoming copy may write a record's secrets.
    func isCompatible(with record: KeyRecord) -> Bool {
        func agree<Value: Equatable>(_ lhs: Value?, _ rhs: Value?) -> Bool {
            guard let lhs, let rhs else { return true }
            return lhs == rhs
        }
        return agree(fingerprint, record.fingerprint) && agree(publicKeyData, record.publicKeyData)
    }

    /// The stored copies of this key's id that hold this key, or none when its material
    /// fits several stored keys that differ from each other (it is ambiguous which one it is).
    func storedTargets(in stored: [KeyRecord]) -> [KeyRecord] {
        func agree<Value: Equatable>(_ lhs: Value?, _ rhs: Value?) -> Bool {
            guard let lhs, let rhs else { return true }
            return lhs == rhs
        }
        let compatible = stored.filter { isCompatible(with: $0) }
        for (index, first) in compatible.enumerated() {
            for second in compatible[(index + 1)...]
            where !agree(first.fingerprint, second.fingerprint) || !agree(first.publicKeyData, second.publicKeyData) {
                return []
            }
        }
        return compatible
    }

    /// Compares the private key itself with what this device stores, because the fingerprint and
    /// public key in the archive are only claims. The public part of the file is a claim too, so
    /// a stored private key is never overwritten by other bytes, even when that part agrees.
    func privateKeyFit(to stored: [KeyRecord], secureStore: SecureStoreAdapter) throws -> PrivateKeyFit {
        guard let privateKeyData else { return .writable }
        let publicKey = try? OpenSSHPrivateKeyParser.publicKeyInfo(privateKeyData).data
        var fit = PrivateKeyFit.writable
        for record in stored {
            guard let held = try secureStore.secret(
                for: record.keychainID, label: "the private key \(record.displayName)"
            ) else {
                // Nothing to overwrite, but the key must still be the one the record names.
                guard let publicKey else { continue }
                let isRecordsKey = record.publicKeyData.map { $0 == publicKey }
                    ?? record.fingerprint.map { $0 == OpenSSHPublicKeyParser.fingerprint(for: publicKey) }
                    ?? true
                guard isRecordsKey else { return .different }
                continue
            }
            guard held != privateKeyData else { continue }
            guard let heldKey = try? OpenSSHPrivateKeyParser.publicKeyInfo(held), heldKey.data == publicKey else {
                return .different
            }
            fit = .sameKey
        }
        return fit
    }

    /// This copy with the identifying fields another copy of the same key carries.
    func filledIn(from other: ArchivedKey) -> ArchivedKey {
        var copy = self
        copy.fingerprint = fingerprint ?? other.fingerprint
        copy.publicKeyData = publicKeyData ?? other.publicKeyData
        return copy
    }

    /// Carries a fingerprint or public key, so it can be told apart from another key. Present
    /// means non-nil, as `isSameKey` and `isCompatible` read it. Among incoming copies an
    /// unidentified copy only clusters with other unidentified ones, by private bytes (D21).
    var isIdentified: Bool {
        fingerprint != nil || publicKeyData != nil
    }

    var skippedCopy: ImportPlan.SkippedCopy {
        ImportPlan.SkippedCopy(label: name, fingerprint: fingerprint)
    }
}

private struct ArchivedCertificate: Codable {
    var id: UUID
    var name: String
    var certType: String
    var publicKeyData: Data
    var fingerprint: String?
    var comment: String?
    var principals: [String]
    var validAfter: Date?
    var validBefore: Date?
    var signerKeyID: String?
}

struct ArchivedKnownHost: Codable {
    var id: UUID
    var hostname: String
    var port: Int
    var keyFingerprint: String
    var keyType: String
    /// Absent in archives made before it was archived, and when the record has none.
    var publicKeyLine: String?
    var createdAt: Date
}

private extension ArchivedKnownHost {
    /// The host with its fingerprint in the padded form that connecting stores, and without a key
    /// line that is not the pinned key: a later known_hosts export would hand out the wrong key.
    var normalized: ArchivedKnownHost {
        var host = self
        host.keyFingerprint = ImportPlan.paddedFingerprint(keyFingerprint)
        if let publicKeyLine, !isPinnedKey(publicKeyLine) {
            host.publicKeyLine = nil
        }
        return host
    }

    private func isPinnedKey(_ line: String) -> Bool {
        guard !line.contains(where: \.isNewline), let key = OpenSSHPublicKeyParser.parse(line) else { return false }
        return key.type == keyType
            && ImportPlan.canonicalFingerprint("SHA256:\(OpenSSHPublicKeyParser.fingerprint(for: key.data))")
            == ImportPlan.canonicalFingerprint(keyFingerprint)
    }
}

private struct ArchivedWorkplace: Codable {
    var id: UUID
    var name: String
    var serverIDs: [UUID]
}

private struct ArchivedSnippet: Codable {
    var id: UUID
    var name: String
    var command: String
    var createdAt: Date
    var sortOrderValue: Int?
    var insertModeRaw: String?
    var sendModeRaw: String?
}

private struct TermexArchiveEnvelope: Codable {
    var version: Int
    var createdAt: Date
    var salt: Data
    var iterations: Int
    var sealedBox: Data
}

struct TermexArchiveManifestPolicy {
    let archiveVersion: Int
    let payloadVersion: Int

    init(archiveVersion: Int = 2, payloadVersion: Int = 2) {
        self.archiveVersion = archiveVersion
        self.payloadVersion = payloadVersion
    }

    func validateArchiveVersion(_ version: Int) throws {
        guard version <= archiveVersion else {
            throw TermexArchiveTransferError.futureArchiveVersion(version)
        }
    }

    func validatePayloadVersion(_ version: Int) throws {
        guard version <= payloadVersion else {
            throw TermexArchiveTransferError.futureArchiveVersion(version)
        }
    }

    fileprivate func counts(for payload: TermexArchivePayload) -> TermexArchiveCountsV2 {
        TermexArchiveCountsV2(
            servers: payload.servers.count,
            keys: payload.keys.count,
            certificates: payload.certificates.count,
            knownHosts: payload.knownHosts.count,
            workplaces: payload.workplaces.count
        )
    }

    func makeManifest(
        appVersion: String,
        createdAt: Date,
        counts: TermexArchiveCountsV2,
        plaintext: Data
    ) -> TermexArchiveManifestV2 {
        TermexArchiveManifestV2(
            appVersion: appVersion,
            archiveVersion: archiveVersion,
            createdAt: createdAt,
            counts: counts,
            checksum: TermexArchiveChecksumV2(
                algorithm: "sha256",
                payloadDigest: Data(SHA256.hash(data: plaintext))
            )
        )
    }

    func validate(
        _ manifest: TermexArchiveManifestV2,
        plaintext: Data,
        payloadCounts: TermexArchiveCountsV2
    ) throws {
        guard manifest.checksum.algorithm == "sha256" else {
            throw TermexArchiveTransferError.invalidArchive
        }

        guard Data(SHA256.hash(data: plaintext)) == manifest.checksum.payloadDigest else {
            throw TermexArchiveTransferError.invalidArchive
        }

        guard manifest.counts == payloadCounts else {
            throw TermexArchiveTransferError.invalidArchive
        }
    }
}

struct TermexArchiveKnownHostRestorePlan {
    var state: TermexArchiveKnownHostRestoreState
    var duplicatesToDelete: [KnownHostRecord]
}

/// A trusted host key as the restore rule sees it: a plain value, so a plan can be
/// computed without touching the stored records.
struct TermexArchiveTrustedHost: Equatable, Sendable {
    var id: UUID
    var endpointKey: KnownHostEndpointKey
    var keyFingerprint: String

    init(id: UUID, endpointKey: KnownHostEndpointKey, keyFingerprint: String) {
        self.id = id
        self.endpointKey = endpointKey
        self.keyFingerprint = keyFingerprint
    }

    init(_ record: KnownHostRecord) {
        self.init(id: record.id, endpointKey: record.endpointKey, keyFingerprint: record.keyFingerprint)
    }
}

struct TermexArchiveKnownHostRestoreState {
    fileprivate var byID: [UUID: TermexArchiveTrustedHost]
    fileprivate var byEndpoint: [KnownHostEndpointKey: TermexArchiveTrustedHost]

    mutating func recordTrusted(_ host: TermexArchiveTrustedHost) {
        byID[host.id] = host
        byEndpoint[host.endpointKey] = host
    }
}

enum TermexArchiveKnownHostRestoreDecision {
    case insert
    case unchanged(TermexArchiveTrustedHost)
    case skipConflict(TermexArchiveTrustedHost)
}

struct TermexArchiveRestorePolicy {
    func exportKnownHosts(_ records: [KnownHostRecord]) -> [KnownHostRecord] {
        Dictionary(grouping: records, by: \.endpointKey)
            .values
            .compactMap { records -> KnownHostRecord? in
                records.min {
                    if $0.createdAt != $1.createdAt {
                        return $0.createdAt < $1.createdAt
                    }
                    return $0.id.uuidString < $1.id.uuidString
                }
            }
            .sorted {
                if $0.hostname != $1.hostname {
                    return $0.hostname.localizedCaseInsensitiveCompare($1.hostname) == .orderedAscending
                }
                if $0.port != $1.port {
                    return $0.port < $1.port
                }
                return $0.id.uuidString < $1.id.uuidString
            }
    }

    func prepareKnownHosts(_ records: [KnownHostRecord]) -> TermexArchiveKnownHostRestorePlan {
        var state = TermexArchiveKnownHostRestoreState(byID: [:], byEndpoint: [:])
        var duplicatesToDelete: [KnownHostRecord] = []

        for records in Dictionary(grouping: records, by: \.endpointKey).values {
            let sortedRecords = records.sorted {
                if $0.createdAt != $1.createdAt {
                    return $0.createdAt < $1.createdAt
                }
                return $0.id.uuidString < $1.id.uuidString
            }
            guard let keep = sortedRecords.first else { continue }
            state.recordTrusted(TermexArchiveTrustedHost(keep))
            duplicatesToDelete.append(contentsOf: sortedRecords.dropFirst())
        }

        return TermexArchiveKnownHostRestorePlan(state: state, duplicatesToDelete: duplicatesToDelete)
    }

    /// A trusted key is never replaced or moved: the same key for its endpoint (in any
    /// hostname spelling) is unchanged, and a different key, or the same id for another
    /// endpoint, is a conflict.
    func resolveKnownHost(
        _ knownHost: ArchivedKnownHost,
        state: TermexArchiveKnownHostRestoreState
    ) -> TermexArchiveKnownHostRestoreDecision {
        let endpointKey = KnownHostRecord.endpointKey(hostname: knownHost.hostname, port: knownHost.port)
        if let trustedByID = state.byID[knownHost.id], trustedByID.endpointKey != endpointKey {
            return .skipConflict(trustedByID)
        }
        guard let trusted = state.byEndpoint[endpointKey] else {
            return .insert
        }
        let action = ImportPlan.hostKeyAction(
            trustedFingerprint: trusted.keyFingerprint,
            incomingFingerprint: knownHost.keyFingerprint
        )
        return action == .unchanged ? .unchanged(trusted) : .skipConflict(trusted)
    }

    func importKnownHosts(_ knownHosts: [ArchivedKnownHost]) -> [ArchivedKnownHost] {
        knownHosts.sorted {
            if $0.createdAt != $1.createdAt {
                return $0.createdAt < $1.createdAt
            }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
}

private extension SecureStoreAdapter {
    /// The stored secret, or nil when this device holds none. Throws when it cannot be read now.
    func secret(for keychainID: String?, label: String) throws -> Data? {
        switch lookUp(keychainID) {
        case .found(let data):
            return data
        case .missing:
            return nil
        case .unavailable:
            throw TermexArchiveTransferError.inaccessibleSecret(label)
        }
    }
}

private struct SecureStoreTransaction {
    // Imports only ever write secrets. An archive without a secret leaves the device's own
    // secret in place, and unbinding a password from a changed route clears the record's
    // reference only: the Keychain item is never deleted (D21), so a wrong unbind costs
    // one password prompt and never loses data.

    private let store: SecureStoreAdapter
    private var orderedIDs: [String] = []
    private var writes: [String: Data] = [:]
    /// What each identifier held before the import; nil when it held nothing.
    private var backups: [String: Data?] = [:]

    init(store: SecureStoreAdapter) {
        self.store = store
    }

    mutating func stageSave(id: String, data: Data) {
        if writes[id] == nil {
            orderedIDs.append(id)
        }
        writes[id] = data
    }

    mutating func commit() throws {
        for id in orderedIDs {
            try captureBackupIfNeeded(for: id)
            guard let data = writes[id] else { continue }
            try store.save(id, data)
        }
    }

    mutating func rollback() {
        for id in orderedIDs.reversed() {
            guard let backup = backups[id] else { continue }
            if let data = backup {
                try? store.save(id, data)
            } else {
                store.delete(id)
            }
        }
        backups.removeAll()
    }

    private mutating func captureBackupIfNeeded(for id: String) throws {
        guard backups[id] == nil else { return }
        if store.presenceStatus(id) == .missing {
            backups[id] = .some(nil)
        } else if let data = store.read(id) {
            backups[id] = data
        } else {
            throw TermexArchiveTransferError.inaccessibleSecret("secure storage item")
        }
    }
}

private struct TermexArchivePayloadBuilder {
    let manifestPolicy: TermexArchiveManifestPolicy
    let restorePolicy: TermexArchiveRestorePolicy
    let secureStore: SecureStoreAdapter

    func build(from context: ModelContext) throws -> TermexArchivePayload {
        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        let certificates = try context.fetch(FetchDescriptor<CertificateRecord>())
        let knownHosts = try context.fetch(FetchDescriptor<KnownHostRecord>())
        let workplaces = try context.fetch(FetchDescriptor<Workplace>())
        let snippets = try context.fetch(FetchDescriptor<Snippet>())

        let keyByKeychainID = Dictionary(keys.map { ($0.keychainID, $0) }, uniquingKeysWith: { first, _ in first })

        let archivedServers = try servers.map { server in
            ArchivedServer(
                id: server.id,
                name: server.name,
                hostname: server.hostname,
                port: server.port,
                username: server.username,
                authModeRaw: server.authModeRaw,
                identitiesOnly: server.identitiesOnly,
                portForwards: server.portForwards,
                jumpHostID: server.jumpHostID,
                usePersistentTmux: server.usePersistentTmux,
                tmuxWorkingDirectory: server.tmuxWorkingDirectory,
                startupCommand: server.startupCommand,
                startupSnippetIDs: server.startupSnippetIDs,
                startupSnippetCommands: server.startupSnippetCommands,
                environmentVariables: server.environmentVariables,
                preferredKeyRecordIDs: server.preferredKeyIDs.compactMap { keyByKeychainID[$0]?.id },
                preferredCertificateIDs: server.preferredCertificateIDs,
                passwordData: try secureStore.secret(for: server.passwordKeychainID, label: "the password for \(server.displayName)"),
                settings: ArchivedServerSettings(server)
            )
        }

        let archivedKeys = try keys.map { key in
            ArchivedKey(
                id: key.id,
                name: key.name,
                keyType: key.keyType,
                publicKeyData: key.publicKeyData,
                fingerprint: key.fingerprint,
                comment: key.comment,
                certificateIDs: key.certificateIDs,
                privateKeyData: try secureStore.secret(for: key.keychainID, label: "the private key \(key.displayName)"),
                passphraseData: try secureStore.secret(for: key.passphraseKeychainID, label: "the saved passphrase for \(key.displayName)")
            )
        }

        let archivedCertificates = certificates.map { certificate in
            ArchivedCertificate(
                id: certificate.id,
                name: certificate.name,
                certType: certificate.certType,
                publicKeyData: certificate.publicKeyData,
                fingerprint: certificate.fingerprint,
                comment: certificate.comment,
                principals: certificate.principals,
                validAfter: certificate.validAfter,
                validBefore: certificate.validBefore,
                signerKeyID: certificate.signerKeyID
            )
        }

        let archivedKnownHosts = restorePolicy.exportKnownHosts(knownHosts)
            .map { record in
                ArchivedKnownHost(
                    id: record.id,
                    hostname: record.hostname,
                    port: record.port,
                    keyFingerprint: record.keyFingerprint,
                    keyType: record.keyType,
                    publicKeyLine: record.publicKeyLine,
                    createdAt: record.createdAt
                )
            }

        let archivedWorkplaces = workplaces.map { workplace in
            ArchivedWorkplace(id: workplace.id, name: workplace.name, serverIDs: workplace.serverIDs)
        }

        let archivedSnippets = snippets.map { snippet in
            ArchivedSnippet(
                id: snippet.id,
                name: snippet.name,
                command: snippet.command,
                createdAt: snippet.createdAt,
                sortOrderValue: snippet.sortOrderValue,
                insertModeRaw: snippet.insertModeRaw,
                sendModeRaw: snippet.sendModeRaw
            )
        }

        // Every record is exported, including several records that share an id (synced
        // stores can hold them); import decides which copies are the same item.
        return TermexArchivePayload(
            version: manifestPolicy.payloadVersion,
            createdAt: Date(),
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown",
            servers: archivedServers,
            keys: archivedKeys,
            certificates: archivedCertificates,
            knownHosts: archivedKnownHosts,
            workplaces: archivedWorkplaces,
            snippets: archivedSnippets,
            digestSalt: TermexArchiveTransfer.randomData(count: 32)
        )
    }
}

/// Decides whether an archive update keeps a server's login target: the route its saved
/// password travels and the destination it is offered to, resolved as `resolveConfig(for:)`
/// and `resolveProxyHops` (SSHConnectionResolution.swift) do. ssh_config
/// values count as well as the saved ones, which is stricter than the resolver; each
/// ProxyJump token is resolved through ssh_config and linked to every saved server it can
/// stand for, since the connection may use that server's route and login; the jump host profile (every stored copy
/// of its id) is resolved the same way, recursively. The route before the import uses the
/// stored profiles; the route after uses them as the archive updates them, so a gateway
/// edited in place under the same id changes the route of every server behind it.
@MainActor
private final class LoginTargets {
    fileprivate struct Profile {
        var id: UUID
        var name: String
        var hostname: String
        var port: Int
        var username: String
        var jumpHostID: UUID?

        init(_ record: ServerProfile) {
            id = record.id
            name = record.name
            hostname = record.hostname
            port = record.port
            username = record.username
            jumpHostID = record.jumpHostID
        }

        init(_ server: ArchivedServer) {
            id = server.id
            name = server.name
            hostname = server.hostname
            port = server.port
            username = server.username
            jumpHostID = server.jumpHostID
        }
    }

    private struct Endpoint: Hashable {
        var hostname: String
        var port: Int
        var username: String
    }

    private enum JumpHost: Hashable {
        case none
        case missing
        case cycle(UUID)
        /// Each stored copy of the jump host's id, resolved.
        case copies(Set<Route>)
    }

    private struct Route: Hashable {
        var destination: Endpoint
        /// The saved values win over ssh_config when connecting, so a change to them is a new route
        /// even where ssh_config gives the same destination for the name.
        var saved: Endpoint
        var proxyJump: [Endpoint]
        /// For each ProxyJump token, also those of the hosts it names, the saved servers with its host as name or address, resolved.
        var linkedJumpHosts: [Set<Route>]
        var jumpHost: JumpHost
        /// Hosts whose ssh_config lookup failed. Part of the route, so the same failure on
        /// both sides compares equal and a rename with unreadable ssh_config does not.
        var unreadable: [String]
    }

    private let lookup: (String) throws -> ResolvedHostConfig?
    private var cache: [String: Result<ResolvedHostConfig?, Error>] = [:]
    private let before: [UUID: [Profile]]
    private let after: [UUID: [Profile]]

    /// `stored` must be captured before the import changes any record.
    init(lookup: @escaping (String) throws -> ResolvedHostConfig?, stored: [ServerProfile], incoming: [ArchivedServer]) {
        self.lookup = lookup
        let storedProfiles = Dictionary(grouping: stored.map(Profile.init), by: \.id)
        var updated = storedProfiles
        for server in incoming {
            // The import writes the archive profile onto every stored copy of the id.
            updated[server.id] = [Profile(server)]
        }
        before = storedProfiles
        after = updated
    }

    func isSame(_ record: ServerProfile, as server: ArchivedServer) -> Bool {
        guard keepsDestination(record, as: server) else { return false }
        return route(Profile(record), in: before, visited: []) == route(Profile(server), in: after, visited: [])
    }

    /// Whether the server itself still connects to the same host, login and jump host. An edit to
    /// the jump host's own profile does not count here, unlike in `isSame`.
    func keepsDestination(_ record: ServerProfile, as server: ArchivedServer) -> Bool {
        // The profile's own destination fields must match exactly (stricter than the resolver);
        // the name matters only through ssh_config.
        guard record.hostname == server.hostname,
              record.port == server.port,
              record.username == server.username,
              record.jumpHostID == server.jumpHostID else {
            return false
        }
        return route(Profile(record), in: before, visited: []).destination
            == route(Profile(server), in: after, visited: []).destination
    }

    /// For a stored server the archive does not carry: whether the archive changes its route
    /// through a jump host profile it edits, saved with the server or named by ssh_config.
    func routeChanged(_ record: ServerProfile) -> Bool {
        let profile = Profile(record)
        return route(profile, in: before, visited: []) != route(profile, in: after, visited: [])
    }

    private func route(_ profile: Profile, in profiles: [UUID: [Profile]], visited: Set<UUID>) -> Route {
        var unreadable: [String] = []
        let config = resolveConfig(name: profile.name, hostname: profile.hostname, unreadable: &unreadable)
        var proxyJump: [Endpoint] = []
        var linkedProfiles: [[Profile]] = []
        let visited = visited.union([profile.id])
        // The first host of the list is reached over its own ProxyJump, so nested tokens count too.
        var tokens = config?.proxyJump ?? []
        var next = 0
        while next < tokens.count {
            let parsed = parseProxyJumpToken(tokens[next])
            next += 1
            let hop = resolve(parsed.host, unreadable: &unreadable)
            let nested = (hop?.proxyJump ?? []).filter { !tokens.contains($0) }
            tokens.append(contentsOf: nested)
            let names = Set([parsed.host, hop?.hostName ?? parsed.host].map { $0.lowercased() })
            linkedProfiles.append(profiles.values.joined().filter {
                !visited.contains($0.id)
                    && (names.contains($0.name.lowercased()) || names.contains($0.hostname.lowercased()))
            })
            proxyJump.append(Endpoint(
                hostname: hop?.hostName ?? parsed.host,
                port: parsed.port ?? hop?.port ?? 22,
                username: parsed.user ?? hop?.user ?? profile.username
            ))
        }
        // Linked servers do not expand each other: with many of them that would never end.
        let linkedIDs = visited.union(linkedProfiles.joined().map(\.id))
        let linkedJumpHosts = linkedProfiles.map { linked in
            Set(linked.map { route($0, in: profiles, visited: linkedIDs) })
        }
        var jumpHost = JumpHost.none
        if let jumpHostID = profile.jumpHostID {
            if visited.contains(jumpHostID) {
                jumpHost = .cycle(jumpHostID)
            } else if let copies = profiles[jumpHostID], !copies.isEmpty {
                jumpHost = .copies(Set(copies.map { route($0, in: profiles, visited: visited) }))
            } else {
                jumpHost = .missing
            }
        }
        return Route(
            destination: Endpoint(
                hostname: config?.hostName ?? profile.hostname,
                port: config?.port ?? profile.port,
                username: config?.user ?? profile.username
            ),
            saved: Endpoint(hostname: profile.hostname, port: profile.port, username: profile.username),
            proxyJump: proxyJump,
            linkedJumpHosts: linkedJumpHosts,
            jumpHost: jumpHost,
            unreadable: unreadable
        )
    }

    private func resolveConfig(name: String, hostname: String, unreadable: inout [String]) -> ResolvedHostConfig? {
        resolveSavedConfig(name: name, hostname: hostname) { host in
            resolve(host, unreadable: &unreadable)
        }
    }

    private func resolve(_ host: String, unreadable: inout [String]) -> ResolvedHostConfig? {
        let result = cache[host] ?? Result { try lookup(host) }
        cache[host] = result
        switch result {
        case .success(let config):
            return config
        case .failure:
            unreadable.append(host)
            return nil
        }
    }
}

@MainActor
enum TermexArchiveTransfer {
    /// Applies to exports only: archives made with a shorter password must still import.
    nonisolated static let minimumExportPasswordLength = 12

    private nonisolated static let archiveExtension = "termexarchive"
    private nonisolated static let archiveDirectoryName = "TermexServerArchives"
    private nonisolated static let archiveRetention: TimeInterval = 24 * 60 * 60
    private nonisolated static let manifestPolicy = TermexArchiveManifestPolicy()
    private static let restorePolicy = TermexArchiveRestorePolicy()
    /// Versions released before the higher maximum below accept no more than this. Raise it to at
    /// least 600,000 once that maximum has been out for one or two releases.
    private nonisolated static let pbkdf2Iterations = 500_000
    private nonisolated static let minimumPBKDF2Iterations = 50_000
    /// Bounds the work a hostile file can ask for, with room for a higher export cost later.
    private nonisolated static let maximumPBKDF2Iterations = 2_000_000
    /// Import refuses a larger file, so export must not hand one out.
    nonisolated static let maximumArchiveBytes = 8 * 1024 * 1024
    private static let validPorts = 1...65_535

    /// Names the secrets that an archive exported now could not restore, or nil when there are none:
    /// secrets this device does not hold, and Secure Enclave keys, which cannot leave their device.
    static func exportWarning(
        from context: ModelContext,
        secureStore: SecureStoreAdapter = .live
    ) throws -> String? {
        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        let missing = SecretInventory.catalog(servers: servers, keys: keys).missingEntries(secureStore: secureStore)
        func missingNames(_ kind: SecretInventory.SecretKind) -> [String] {
            missing.filter { $0.kind == kind }.map(\.recordName)
        }
        let enclaveKeys = keys.filter { key in
            secureStore.read(key.keychainID).map { SecureEnclaveKeyStore.isStoredReference($0) } ?? false
        }
        let groups: [(title: String, names: [String])] = [
            ("Private keys not on this device", missingNames(.privateKey)),
            ("Saved passphrases not on this device", missingNames(.keyPassphrase)),
            ("Passwords not on this device", missingNames(.serverPassword)),
            ("Secure Enclave keys, which work only on the device that made them", enclaveKeys.map(\.displayName))
        ]
        let lines = groups.filter { !$0.names.isEmpty }.map { "\($0.title): \($0.names.joined(separator: ", "))." }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func exportArchive(from context: ModelContext, password: String) throws -> URL {
        try exportArchive(from: context, password: password, secureStore: .live)
    }

    /// Tests pass their own `folder` and `now`.
    static func exportArchive(
        from context: ModelContext,
        password: String,
        secureStore: SecureStoreAdapter,
        in folder: URL? = nil,
        now: Date = Date()
    ) throws -> URL {
        let password = try validatedExportPassword(password)
        return try writeArchive(
            makePayload(from: context, secureStore: secureStore), password: password, in: folder, now: now
        )
    }

    /// Exports without blocking the screen while the key is derived. When the calling task is
    /// cancelled, no archive is left behind.
    static func exportArchiveInBackground(
        from context: ModelContext,
        password: String,
        in folder: URL? = nil,
        now: Date = Date()
    ) async throws -> URL {
        let password = try validatedExportPassword(password)
        let payload = try makePayload(from: context, secureStore: .live)
        let url = try await Task.detached(priority: .userInitiated) {
            try Self.writeArchive(payload, password: password, in: folder, now: now)
        }.value
        guard !Task.isCancelled else {
            ExportFolder.remove(url)
            throw CancellationError()
        }
        return url
    }

    /// The password as an export uses it, without surrounding spaces. Throws when it is too weak.
    static func validatedExportPassword(_ password: String) throws -> String {
        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPassword.isEmpty else {
            throw TermexArchiveTransferError.emptyPassword
        }
        guard trimmedPassword.count >= minimumExportPasswordLength else {
            throw TermexArchiveTransferError.passwordTooShort(minimum: minimumExportPasswordLength)
        }
        return trimmedPassword
    }

    private static func makePayload(
        from context: ModelContext,
        secureStore: SecureStoreAdapter
    ) throws -> TermexArchivePayload {
        try TermexArchivePayloadBuilder(
            manifestPolicy: manifestPolicy,
            restorePolicy: restorePolicy,
            secureStore: secureStore
        ).build(from: context)
    }

    private nonisolated static func writeArchive(
        _ payload: TermexArchivePayload,
        password: String,
        in base: URL?,
        now: Date
    ) throws -> URL {
        try cleanupGeneratedArchives(in: base, removeAll: false)
        let base = base ?? archiveBaseURL()

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try encoder.encode(payload)
        let envelope = try encrypt(plaintext, password: password)
        let manifest = manifestPolicy.makeManifest(
            appVersion: payload.appVersion,
            createdAt: now,
            counts: manifestPolicy.counts(for: payload),
            plaintext: plaintext
        )
        let document = TermexArchiveDocumentV2(manifest: manifest, envelope: envelope)
        // Only the final bytes tell the size: Base64 and escaped slashes add about a third to the payload.
        let archiveData = try encoder.encode(document)
        guard isWithinSizeLimit(archiveData.count) else {
            throw TermexArchiveTransferError.exportTooLarge(maximumBytes: maximumArchiveBytes)
        }

        return try ExportFolder.write(in: base) { folder in
            // The file only waits for the share sheet, so it must not reach a device backup.
            var folder = folder
            var folderValues = URLResourceValues()
            folderValues.isExcludedFromBackup = true
            try? folder.setResourceValues(folderValues)
            let archiveURL = folder.appendingPathComponent(archiveName(at: now), isDirectory: false)
            try archiveData.write(to: archiveURL, options: [.atomic, .completeFileProtection])
            return archiveURL
        }
    }

    static func importArchive(from url: URL, password: String, into context: ModelContext) throws -> TermexImportSummary {
        try importArchive(from: url, password: password, into: context, secureStore: .live)
    }

    /// Imports everything in the archive that is not a conflict. Conflicts stay
    /// unapplied and are reported through the summary's plan and text.
    static func importArchive(
        from url: URL,
        password: String,
        into context: ModelContext,
        secureStore: SecureStoreAdapter,
        options: TermexArchiveImportOptions = TermexArchiveImportOptions()
    ) throws -> TermexImportSummary {
        try importPayload(
            readPayload(from: url, password: password), into: context, secureStore: secureStore, options: options
        )
    }

    /// Imports without blocking the screen while the file is decrypted. The records change on the
    /// main actor in one step; when the calling task is cancelled before that, nothing changes.
    static func importArchiveInBackground(
        from url: URL,
        password: String,
        into context: ModelContext,
        secureStore: SecureStoreAdapter = .live
    ) async throws -> TermexImportSummary {
        let payload = try await Task.detached(priority: .userInitiated) {
            try Self.readPayload(from: url, password: password)
        }.value
        try Task.checkCancellation()
        return try importPayload(
            payload, into: context, secureStore: secureStore, options: TermexArchiveImportOptions()
        )
    }

    private static func importPayload(
        _ payload: TermexArchivePayload,
        into context: ModelContext,
        secureStore: SecureStoreAdapter,
        options: TermexArchiveImportOptions
    ) throws -> TermexImportSummary {
        let prepared = try makePlan(for: payload, in: context, secureStore: secureStore, options: options)
        return try apply(prepared.plan, payload: prepared.payload, into: context, secureStore: secureStore, options: options)
    }

    private nonisolated static func readPayload(from url: URL, password: String) throws -> TermexArchivePayload {
        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPassword.isEmpty else {
            throw TermexArchiveTransferError.emptyPassword
        }

        let fileData = try readArchiveData(from: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let document = try? decoder.decode(TermexArchiveDocumentV2.self, from: fileData) {
            try manifestPolicy.validateArchiveVersion(document.manifest.archiveVersion)

            let plaintext = try decrypt(document.envelope, password: trimmedPassword)
            let payload = try decoder.decode(TermexArchivePayload.self, from: plaintext)
            try manifestPolicy.validatePayloadVersion(payload.version)
            try manifestPolicy.validate(
                document.manifest,
                plaintext: plaintext,
                payloadCounts: manifestPolicy.counts(for: payload)
            )
            return payload
        }

        guard let envelope = try? decoder.decode(TermexArchiveEnvelope.self, from: fileData) else {
            throw TermexArchiveTransferError.invalidArchive
        }
        try manifestPolicy.validateArchiveVersion(envelope.version)
        let plaintext = try decrypt(envelope, password: trimmedPassword)
        let payload = try decoder.decode(TermexArchivePayload.self, from: plaintext)
        try manifestPolicy.validatePayloadVersion(payload.version)
        return payload
    }

    /// Builds the import plan and the payload it describes. Repeated ids are reduced to one
    /// copy each (the one carrying secrets, else the first). For keys with different material
    /// under one id, the copy matching this device's copy is kept (else most secrets, else the
    /// first) and the others are skipped and reported. Servers and port forwards with an impossible
    /// port, and private keys that are not the key this device holds, are left out and reported.
    private static func makePlan(
        for payload: TermexArchivePayload,
        in context: ModelContext,
        secureStore: SecureStoreAdapter,
        options: TermexArchiveImportOptions
    ) throws -> (plan: ImportPlan, payload: TermexArchivePayload) {
        var plan = ImportPlan()
        var payload = payload
        payload.certificates = plan.uniqueIncoming(payload.certificates, kind: .certificate, id: \.id)
        let storedKeys = try context.fetch(FetchDescriptor<KeyRecord>())
        let storedKeysByID = Dictionary(grouping: storedKeys, by: \.id)
        payload.keys = plan.uniqueIncoming(
            payload.keys, kind: .key, id: \.id, secretCount: \.secretCount,
            sameItem: { $0.isSameKey(as: $1) },
            merge: { $0.filledIn(from: $1) },
            matchesExisting: { key in storedKeysByID[key.id].map { !key.storedTargets(in: $0).isEmpty } },
            identified: \.isIdentified,
            describe: \.skippedCopy
        )
        payload.keys = try payload.keys.compactMap { key -> ArchivedKey? in
            if let privateKeyData = key.privateKeyData, SecureEnclaveKeyStore.isStoredReference(privateKeyData),
               !options.canOpenSecureEnclaveKey(privateKeyData) {
                plan.rejections.append(ImportPlan.Rejection(
                    reason: .secureEnclaveKey, label: key.name.isEmpty ? key.keyType : key.name
                ))
                return nil
            }
            let stored = key.storedTargets(in: storedKeysByID[key.id] ?? [])
            switch try key.privateKeyFit(to: stored, secureStore: secureStore) {
            case .writable:
                // A passphrase without its private key cannot be matched to the key this device
                // holds, so it replaces nothing that this device has saved.
                guard key.privateKeyData == nil, key.passphraseData != nil,
                      stored.contains(where: { holdsSecrets(of: $0, in: secureStore) }) else { return key }
                var withoutPassphrase = key
                withoutPassphrase.passphraseData = nil
                return withoutPassphrase
            case .sameKey:
                // The archived passphrase belongs to the archived bytes, so both stay out.
                var withoutSecrets = key
                withoutSecrets.privateKeyData = nil
                withoutSecrets.passphraseData = nil
                return withoutSecrets
            case .different:
                plan.rejections.append(ImportPlan.Rejection(
                    reason: .differentPrivateKey, label: key.name.isEmpty ? key.keyType : key.name
                ))
                return nil
            }
        }
        payload.servers = payload.servers.filter { server in
            guard !validPorts.contains(server.port) else { return true }
            plan.rejections.append(ImportPlan.Rejection(reason: .serverPort, label: server.displayName))
            return false
        }
        payload.servers = plan.uniqueIncoming(payload.servers, kind: .server, id: \.id, secretCount: \.secretCount)
        for index in payload.servers.indices {
            let server = payload.servers[index]
            payload.servers[index].portForwards = server.portForwards.filter { forward in
                // A dynamic forward has no target.
                guard !validPorts.contains(forward.bindPort)
                    || (forward.type != .dynamic && !validPorts.contains(forward.targetPort)) else { return true }
                plan.rejections.append(ImportPlan.Rejection(
                    reason: .forwardPort, label: "\(server.displayName) (\(forward.summary))"
                ))
                return false
            }
        }
        payload.knownHosts = plan.uniqueIncoming(payload.knownHosts, kind: .knownHost, id: \.id).map(\.normalized)
        payload.workplaces = plan.uniqueIncoming(payload.workplaces, kind: .workplace, id: \.id)
        payload.snippets = payload.snippets.map { plan.uniqueIncoming($0, kind: .snippet, id: \.id) }

        let certificates = plan.groupExisting(try context.fetch(FetchDescriptor<CertificateRecord>()), kind: .certificate, id: \.id)
        let keys = plan.groupExisting(storedKeys, kind: .key, id: \.id)
        let storedServers = try context.fetch(FetchDescriptor<ServerProfile>())
        let servers = plan.groupExisting(storedServers, kind: .server, id: \.id)
        let workplaces = plan.groupExisting(try context.fetch(FetchDescriptor<Workplace>()), kind: .workplace, id: \.id)
        let snippets = payload.snippets == nil
            ? [:]
            : plan.groupExisting(try context.fetch(FetchDescriptor<Snippet>()), kind: .snippet, id: \.id)

        for certificate in payload.certificates {
            plan.entries.append(ImportPlan.Entry(
                kind: .certificate, id: certificate.id, label: certificate.name,
                action: certificates[certificate.id] == nil ? .add : .update
            ))
        }

        for key in payload.keys {
            // Only the stored copies that are this key are written; other keys sharing the id stay untouched.
            let existing = key.storedTargets(in: keys[key.id] ?? [])
            plan.entries.append(ImportPlan.Entry(
                kind: .key, id: key.id, label: key.name,
                action: existing.isEmpty ? .add : .update,
                secrets: [
                    secretChange(.privateKey, incoming: key.privateKeyData, hasExisting: !existing.isEmpty),
                    secretChange(.passphrase, incoming: key.passphraseData, hasExisting: existing.contains { $0.passphraseKeychainID != nil })
                ].compactMap { $0 }
            ))
        }

        let loginTargets = LoginTargets(lookup: options.configLookup, stored: storedServers, incoming: payload.servers)
        for server in payload.servers {
            let existing = servers[server.id] ?? []
            let withPassword = existing.filter { $0.passwordKeychainID != nil }
            var password = secretChange(.password, incoming: server.passwordData, hasExisting: !withPassword.isEmpty)
            if password?.action == .keepExisting, withPassword.contains(where: { !loginTargets.isSame($0, as: server) }) {
                password = ImportPlan.SecretChange(kind: .password, action: .unbind)
            }
            plan.entries.append(ImportPlan.Entry(
                kind: .server, id: server.id, label: server.name,
                action: existing.isEmpty ? .add : .update,
                secrets: [password].compactMap { $0 }
            ))
        }

        // A server the archive leaves out still changes route when the archive edits a jump
        // host in its chain; its password is unbound the same way.
        let incomingServerIDs = Set(payload.servers.map(\.id))
        var routeChecked = Set<UUID>()
        for record in storedServers where !incomingServerIDs.contains(record.id) && routeChecked.insert(record.id).inserted {
            let copies = servers[record.id] ?? []
            guard copies.contains(where: { $0.passwordKeychainID != nil && loginTargets.routeChanged($0) }) else { continue }
            plan.entries.append(ImportPlan.Entry(
                kind: .server, id: record.id, label: record.name, action: .update,
                secrets: [ImportPlan.SecretChange(kind: .password, action: .unbind)]
            ))
        }

        var knownHostState = restorePolicy.prepareKnownHosts(try context.fetch(FetchDescriptor<KnownHostRecord>())).state
        for knownHost in restorePolicy.importKnownHosts(payload.knownHosts) {
            let endpointKey = KnownHostRecord.endpointKey(hostname: knownHost.hostname, port: knownHost.port)
            let action: ImportPlan.Action
            switch restorePolicy.resolveKnownHost(knownHost, state: knownHostState) {
            case .insert:
                action = .add
                knownHostState.recordTrusted(TermexArchiveTrustedHost(
                    id: knownHost.id, endpointKey: endpointKey, keyFingerprint: knownHost.keyFingerprint
                ))
            case .unchanged:
                action = .unchanged
            case .skipConflict(let trusted):
                action = trusted.endpointKey == endpointKey
                    ? .conflict(.hostKeyChanged(trustedFingerprint: trusted.keyFingerprint, incomingFingerprint: knownHost.keyFingerprint))
                    : .conflict(.hostKeyIDInUse(trustedEndpoint: trusted.endpointKey))
            }
            plan.entries.append(ImportPlan.Entry(
                kind: .knownHost, id: knownHost.id, label: "\(knownHost.hostname):\(knownHost.port)", action: action
            ))
        }

        for workplace in payload.workplaces {
            plan.entries.append(ImportPlan.Entry(
                kind: .workplace, id: workplace.id, label: workplace.name,
                action: workplaces[workplace.id] == nil ? .add : .update
            ))
        }

        for snippet in payload.snippets ?? [] {
            plan.entries.append(ImportPlan.Entry(
                kind: .snippet, id: snippet.id, label: snippet.name,
                action: snippets[snippet.id] == nil ? .add : .update
            ))
        }

        return (plan, payload)
    }

    /// Whether this device holds the record's private key or passphrase, or may hold one that
    /// cannot be read now.
    private static func holdsSecrets(of record: KeyRecord, in secureStore: SecureStoreAdapter) -> Bool {
        let ids: [String?] = [record.keychainID, record.passphraseKeychainID]
        return ids.compactMap { $0 }.contains { secureStore.presenceStatus($0) != .missing }
    }

    private static func secretChange(
        _ kind: ImportPlan.SecretKind,
        incoming: Data?,
        hasExisting: Bool
    ) -> ImportPlan.SecretChange? {
        if incoming != nil {
            return ImportPlan.SecretChange(kind: kind, action: .store)
        }
        return hasExisting ? ImportPlan.SecretChange(kind: kind, action: .keepExisting) : nil
    }

    /// Performs the plan's `add` and `update` entries; every record sharing an id is updated
    /// alike (for keys, every record that holds the incoming key). Secrets the archive lacks are
    /// kept, except a server password whose route changes, including a stored server the archive
    /// leaves out that sits behind a jump host it edits: only its binding is cleared; the
    /// Keychain item is never deleted (D21).
    private static func apply(
        _ plan: ImportPlan,
        payload: TermexArchivePayload,
        into context: ModelContext,
        secureStore: SecureStoreAdapter,
        options: TermexArchiveImportOptions
    ) throws -> TermexImportSummary {
        var summary = TermexImportSummary(plan: plan)
        summary.serversWithoutSettings = payload.servers.filter { $0.settings == nil }.count
        summary.archiveLacksSnippets = payload.snippets == nil
        let autosaveWasEnabled = context.autosaveEnabled
        context.autosaveEnabled = false
        defer {
            context.autosaveEnabled = autosaveWasEnabled
        }

        var writes: [ImportPlan.ItemKind: Set<UUID>] = [:]
        for entry in plan.entries where entry.action == .add || entry.action == .update {
            writes[entry.kind, default: []].insert(entry.id)
        }
        var secureTransaction = SecureStoreTransaction(store: secureStore)

        do {
            let existingServers = Dictionary(grouping: try context.fetch(FetchDescriptor<ServerProfile>()), by: \.id)
            let existingKeys = Dictionary(grouping: try context.fetch(FetchDescriptor<KeyRecord>()), by: \.id)
            let existingCertificates = Dictionary(grouping: try context.fetch(FetchDescriptor<CertificateRecord>()), by: \.id)
            let existingWorkplaces = Dictionary(grouping: try context.fetch(FetchDescriptor<Workplace>()), by: \.id)
            let existingSnippets = payload.snippets == nil
                ? [:]
                : Dictionary(grouping: try context.fetch(FetchDescriptor<Snippet>()), by: \.id)

            for duplicate in restorePolicy.prepareKnownHosts(try context.fetch(FetchDescriptor<KnownHostRecord>())).duplicatesToDelete {
                context.delete(duplicate)
            }

            // A key the archive leaves out or skips keeps pointing servers at this device's copy.
            var keychainIDsByKeyRecordID = existingKeys.compactMapValues { records in
                preferredKeychainID(records.map(\.keychainID), secureStore: secureStore)
            }

            for certificate in payload.certificates where writes[.certificate]?.contains(certificate.id) == true {
                let records = upsert(
                    existingCertificates[certificate.id], into: context,
                    inserted: &summary.insertedCertificates, updated: &summary.updatedCertificates
                ) {
                    CertificateRecord(
                        id: certificate.id,
                        name: certificate.name,
                        certType: certificate.certType,
                        publicKeyData: certificate.publicKeyData
                    )
                }
                for record in records {
                    record.name = certificate.name
                    record.certType = certificate.certType
                    record.publicKeyData = certificate.publicKeyData
                    record.fingerprint = certificate.fingerprint
                    record.comment = certificate.comment
                    record.principals = certificate.principals
                    record.validAfter = certificate.validAfter
                    record.validBefore = certificate.validBefore
                    record.signerKeyID = certificate.signerKeyID
                }
            }

            for key in payload.keys where writes[.key]?.contains(key.id) == true {
                // Never write one key's bytes into another key's slot: only stored copies that are
                // this key are updated. The plan only keeps a key that matches one when the id is stored.
                let stored = existingKeys[key.id] ?? []
                let compatible = key.storedTargets(in: stored)
                guard stored.isEmpty || !compatible.isEmpty else { continue }
                let records = upsert(
                    compatible, into: context,
                    inserted: &summary.insertedKeys, updated: &summary.updatedKeys
                ) {
                    KeyRecord(id: key.id, name: key.name, keyType: key.keyType, keychainID: UUID().uuidString)
                }
                for record in records {
                    record.name = key.name
                    record.keyType = key.keyType
                    // A copy without these fields says nothing about them; keep what the device knows.
                    record.publicKeyData = key.publicKeyData ?? record.publicKeyData
                    record.fingerprint = key.fingerprint ?? record.fingerprint
                    record.comment = key.comment
                    record.certificateIDs = key.certificateIDs

                    if let privateKeyData = key.privateKeyData {
                        secureTransaction.stageSave(id: record.keychainID, data: privateKeyData)
                    }
                    if let passphraseData = key.passphraseData {
                        let passphraseKeychainID = record.passphraseKeychainID ?? UUID().uuidString
                        secureTransaction.stageSave(id: passphraseKeychainID, data: passphraseData)
                        record.passphraseKeychainID = passphraseKeychainID
                    }
                }
                keychainIDsByKeyRecordID[key.id] = key.privateKeyData != nil
                    ? records.map(\.keychainID).min()
                    : preferredKeychainID(records.map(\.keychainID), secureStore: secureStore)
            }

            let loginTargets = LoginTargets(
                lookup: options.configLookup, stored: Array(existingServers.values.joined()), incoming: payload.servers
            )
            for server in payload.servers where writes[.server]?.contains(server.id) == true {
                let records = upsert(
                    existingServers[server.id], into: context,
                    inserted: &summary.insertedServers, updated: &summary.updatedServers
                ) {
                    ServerProfile(
                        id: server.id,
                        name: server.name,
                        hostname: server.hostname,
                        port: server.port,
                        username: server.username
                    )
                }
                var unboundThisServer = false
                var disabledForwardingForThisServer = false
                var enabledForwardingForThisServer = false
                for record in records {
                    let loginTargetChanged = !loginTargets.isSame(record, as: server)
                    let destinationChanged = !loginTargets.keepsDestination(record, as: server)
                    record.name = server.name
                    record.hostname = server.hostname
                    record.port = server.port
                    record.username = server.username
                    record.authModeRaw = server.authModeRaw
                    record.identitiesOnly = server.identitiesOnly
                    record.portForwards = server.portForwards
                    record.jumpHostID = server.jumpHostID
                    record.usePersistentTmux = server.usePersistentTmux
                    record.tmuxWorkingDirectory = server.tmuxWorkingDirectory
                    record.startupCommand = server.startupCommand
                    // Archives made before 3.1 do not know these fields; keep what the device has.
                    if let startupSnippetIDs = server.startupSnippetIDs {
                        record.startupSnippetIDs = startupSnippetIDs
                    }
                    if let startupSnippetCommands = server.startupSnippetCommands {
                        record.startupSnippetCommands = startupSnippetCommands
                    }
                    if let environmentVariables = server.environmentVariables {
                        record.environmentVariables = environmentVariables
                    }
                    record.preferredKeyIDs = server.preferredKeyRecordIDs.compactMap { keychainIDsByKeyRecordID[$0] }
                    record.preferredCertificateIDs = server.preferredCertificateIDs

                    if let passwordData = server.passwordData {
                        // A new destination needs a new identifier. Another device may still hold the
                        // old server's password under the old one and would send it there.
                        let passwordKeychainID = (loginTargetChanged ? nil : record.passwordKeychainID)
                            ?? UUID().uuidString
                        secureTransaction.stageSave(id: passwordKeychainID, data: passwordData)
                        record.passwordKeychainID = passwordKeychainID
                    } else if loginTargetChanged, record.passwordKeychainID != nil {
                        // Never offer this device's password to a different destination. Only the
                        // binding is cleared; the Keychain item stays (D21).
                        record.passwordKeychainID = nil
                        unboundThisServer = true
                    }
                    let previousForwarding = record.agentForwardingOverride
                    let allowedForwarding = previousForwarding == true
                    server.settings?.apply(to: record)
                    if server.settings?.agentForwardingOverride == true {
                        // The archive allows it for the destination that the archive carries.
                        if destinationChanged || !allowedForwarding {
                            enabledForwardingForThisServer = true
                        }
                    } else if destinationChanged, allowedForwarding {
                        // Off rather than unset: unset falls back to ssh_config and the app default.
                        record.agentForwardingOverride = false
                        disabledForwardingForThisServer = true
                    } else if previousForwarding == false, record.agentForwardingOverride == nil {
                        // Switched off on this device; unset would let ssh_config switch it on.
                        record.agentForwardingOverride = false
                    }
                }
                if unboundThisServer {
                    summary.unboundServerPasswords += 1
                }
                if disabledForwardingForThisServer {
                    summary.disabledAgentForwarding += 1
                }
                if enabledForwardingForThisServer {
                    summary.enabledAgentForwarding += 1
                }
            }
            let incomingServerIDs = Set(payload.servers.map(\.id))
            for entry in plan.entries where entry.kind == .server && !incomingServerIDs.contains(entry.id) {
                var unboundThisServer = false
                for record in existingServers[entry.id] ?? []
                where record.passwordKeychainID != nil && loginTargets.routeChanged(record) {
                    record.passwordKeychainID = nil
                    unboundThisServer = true
                }
                if unboundThisServer {
                    summary.unboundServerPasswords += 1
                }
            }
            for knownHost in payload.knownHosts where writes[.knownHost]?.contains(knownHost.id) == true {
                context.insert(KnownHostRecord(
                    id: knownHost.id,
                    hostname: knownHost.hostname,
                    port: knownHost.port,
                    keyFingerprint: knownHost.keyFingerprint,
                    keyType: knownHost.keyType,
                    publicKeyLine: knownHost.publicKeyLine,
                    createdAt: knownHost.createdAt
                ))
                summary.insertedKnownHosts += 1
            }
            for conflict in plan.conflicts where conflict.kind == .knownHost {
                Log.diagnosticsError("Skipped conflicting archive known host \(conflict.label): \(conflict.action). The trusted key was kept.")
            }

            for workplace in payload.workplaces where writes[.workplace]?.contains(workplace.id) == true {
                let records = upsert(
                    existingWorkplaces[workplace.id], into: context,
                    inserted: &summary.insertedWorkplaces, updated: &summary.updatedWorkplaces
                ) {
                    Workplace(id: workplace.id, name: workplace.name)
                }
                for record in records {
                    record.name = workplace.name
                    record.serverIDs = workplace.serverIDs
                }
            }

            for snippet in payload.snippets ?? [] where writes[.snippet]?.contains(snippet.id) == true {
                let records = upsert(
                    existingSnippets[snippet.id], into: context,
                    inserted: &summary.insertedSnippets, updated: &summary.updatedSnippets
                ) {
                    Snippet(id: snippet.id, name: snippet.name, command: snippet.command, createdAt: snippet.createdAt)
                }
                for record in records {
                    record.name = snippet.name
                    record.command = snippet.command
                    record.sortOrderValue = snippet.sortOrderValue
                    record.insertModeRaw = snippet.insertModeRaw
                    record.sendModeRaw = snippet.sendModeRaw
                }
            }

            try secureTransaction.commit()
            try options.saveModel(context)
            return summary
        } catch {
            secureTransaction.rollback()
            if context.hasChanges {
                context.rollback()
            }
            throw error
        }
    }

    /// Same-id copies synced from other devices carry their own keychain ids and usually only
    /// one has a secret here: that one, else the lowest id.
    private static func preferredKeychainID(_ keychainIDs: [String], secureStore: SecureStoreAdapter) -> String? {
        let sorted = keychainIDs.sorted()
        return sorted.first { secureStore.presenceStatus($0) == .present } ?? sorted.first
    }

    /// Returns every existing record for an id, or inserts one new record.
    private static func upsert<Record: PersistentModel>(
        _ existing: [Record]?,
        into context: ModelContext,
        inserted: inout Int,
        updated: inout Int,
        make: () -> Record
    ) -> [Record] {
        if let existing, !existing.isEmpty {
            updated += 1
            return existing
        }
        let record = make()
        context.insert(record)
        inserted += 1
        return [record]
    }

    private nonisolated static func encrypt(_ plaintext: Data, password: String) throws -> TermexArchiveEnvelope {
        let salt = randomData(count: 16)
        let keyData = pbkdf2SHA256(
            password: Data(password.utf8),
            salt: salt,
            iterations: pbkdf2Iterations,
            keyLength: 32
        )
        let key = SymmetricKey(data: keyData)
        let sealedBox = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealedBox.combined else {
            throw TermexArchiveTransferError.invalidArchive
        }
        return TermexArchiveEnvelope(
            version: manifestPolicy.payloadVersion,
            createdAt: Date(),
            salt: salt,
            iterations: pbkdf2Iterations,
            sealedBox: combined
        )
    }

    private nonisolated static func decrypt(_ envelope: TermexArchiveEnvelope, password: String) throws -> Data {
        guard envelope.iterations >= minimumPBKDF2Iterations,
              envelope.iterations <= maximumPBKDF2Iterations else {
            throw TermexArchiveTransferError.unsupportedSecurityParameters
        }
        let keyData = pbkdf2SHA256(
            password: Data(password.utf8),
            salt: envelope.salt,
            iterations: envelope.iterations,
            keyLength: 32
        )
        let key = SymmetricKey(data: keyData)

        do {
            let sealedBox = try AES.GCM.SealedBox(combined: envelope.sealedBox)
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            throw TermexArchiveTransferError.invalidPassword
        }
    }

    private nonisolated static func pbkdf2SHA256(password: Data, salt: Data, iterations: Int, keyLength: Int) -> Data {
        var derived = Data(count: keyLength)
        let status = derived.withUnsafeMutableBytes { derivedBytes in
            password.withUnsafeBytes { passwordBytes in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.bindMemory(to: Int8.self).baseAddress,
                        password.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        derivedBytes.bindMemory(to: UInt8.self).baseAddress,
                        keyLength
                    )
                }
            }
        }
        precondition(status == kCCSuccess, "PBKDF2 derivation failed: \(status)")
        return derived
    }

    fileprivate nonisolated static func randomData(count: Int) -> Data {
        Data((0..<count).map { _ in UInt8.random(in: 0...UInt8.max) })
    }

    /// The one size rule for export and import.
    nonisolated static func isWithinSizeLimit(_ byteCount: Int) -> Bool {
        byteCount <= maximumArchiveBytes
    }

    private nonisolated static func readArchiveData(from url: URL) throws -> Data {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = values.fileSize,
           !isWithinSizeLimit(fileSize) {
            throw TermexArchiveTransferError.archiveTooLarge
        }
        return try Data(contentsOf: url)
    }

    /// Let a test exercise launch cleanup without sharing either directory with the host.
    @TaskLocal nonisolated static var archiveRoots: (support: URL, caches: URL)?

    private nonisolated static func archiveBaseURL() -> URL {
        let baseURL = archiveRoots?.support
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return baseURL.appendingPathComponent(archiveDirectoryName, isDirectory: true)
    }

    /// Archives were written to Caches (purgeable, unprotected) before v3.2;
    /// sweep any that remain there.
    private nonisolated static func legacyArchiveBaseURL() -> URL {
        let baseURL = archiveRoots?.caches
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return baseURL.appendingPathComponent(archiveDirectoryName, isDirectory: true)
    }

    private nonisolated static func archiveName(at date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        let timestamp = formatter.string(from: date).replacingOccurrences(of: ":", with: "-")
        return "\(timestamp).\(archiveExtension)"
    }

    /// Removes archives left behind when the app ended while the share sheet was open. For the app
    /// launch, when no share sheet can be using one. Tests pass their own `folder`.
    static func removeLeftoverArchives(in folder: URL? = nil) {
        do {
            try cleanupGeneratedArchives(in: folder, removeAll: true)
        } catch {
            Log.diagnosticsError("Failed to remove leftover archives: \(error.localizedDescription)")
        }
    }

    /// Without a `folder` this cleans the app's own one, and only then the place that earlier versions used.
    private nonisolated static func cleanupGeneratedArchives(in folder: URL?, removeAll: Bool) throws {
        let fileManager = FileManager.default
        if folder == nil { try? fileManager.removeItem(at: legacyArchiveBaseURL()) }
        let baseURL = folder ?? archiveBaseURL()

        guard fileManager.fileExists(atPath: baseURL.path) else { return }
        if removeAll {
            // The whole folder, so that an unfinished write under a hidden name goes too.
            try fileManager.removeItem(at: baseURL)
            return
        }

        let entries = try fileManager.contentsOfDirectory(
            at: baseURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )

        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey])
            let modifiedAt = values?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(modifiedAt) > archiveRetention {
                do {
                    try fileManager.removeItem(at: entry)
                } catch {
                    Log.diagnosticsError("Failed to prune cached archive \(entry.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
    }
}
