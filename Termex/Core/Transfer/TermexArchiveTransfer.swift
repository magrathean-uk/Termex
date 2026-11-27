import CommonCrypto
import ConfigKit
import Crypto
import Foundation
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
    /// Servers whose login target (see `LoginTargets`) changed without a password in the archive; their
    /// device password was detached and will be asked for on next connect.
    var unboundServerPasswords = 0
    /// The plan this import applied; conflicts in it were left unapplied.
    var plan = ImportPlan()

    var summaryText: String {
        let parts = [
            countText(insertedServers + updatedServers, noun: "server"),
            countText(insertedKeys + updatedKeys, noun: "key"),
            countText(insertedCertificates + updatedCertificates, noun: "certificate"),
            countText(insertedKnownHosts, noun: "known host"),
            countText(insertedWorkplaces + updatedWorkplaces, noun: "workplace")
        ].filter { !$0.hasPrefix("0 ") }

        var text = parts.isEmpty ? "Archive imported." : "Imported \(parts.joined(separator: ", "))."
        let conflicts = plan.conflicts.count
        if conflicts > 0 {
            text += " Skipped \(countText(conflicts, noun: "conflicting host key")); the keys this device already trusts were kept."
        }
        if unboundServerPasswords > 0 {
            text += " Cleared the saved password for \(countText(unboundServerPasswords, noun: "server")) whose route (host, port, username, jump host chain or ssh_config) changed; you will be asked for it on next connect."
        }
        let skippedKeys = plan.duplicates.filter { $0.kind == .key }.flatMap(\.skipped)
        if !skippedKeys.isEmpty {
            let list = skippedKeys
                .map { "\($0.label) (\($0.fingerprint ?? "no fingerprint"))" }
                .joined(separator: ", ")
            let verb = skippedKeys.count == 1 ? "shares" : "share"
            text += " Skipped \(countText(skippedKeys.count, noun: "key")) that \(verb) an id with a different key: \(list)."
        }
        let repeated = plan.duplicates.filter { $0.source == .incoming }.reduce(0) { $0 + $1.count - 1 }
        if repeated > 0 {
            text += " Ignored \(countText(repeated, noun: "repeated archive item"))."
        }
        return text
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
    case passwordMismatch
    case invalidArchive
    case invalidPassword
    case futureArchiveVersion(Int)
    case inaccessibleSecret(String)
    case archiveTooLarge
    case unsupportedSecurityParameters

    var errorDescription: String? {
        switch self {
        case .emptyPassword:
            return "Enter an archive password first."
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
}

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
}

private extension ArchivedServer {
    var secretCount: Int { passwordData == nil ? 0 : 1 }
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

    /// This copy with the identifying fields another copy of the same key carries.
    func filledIn(from other: ArchivedKey) -> ArchivedKey {
        var copy = self
        copy.fingerprint = fingerprint ?? other.fingerprint
        copy.publicKeyData = publicKeyData ?? other.publicKeyData
        return copy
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
    var createdAt: Date
}

private struct ArchivedWorkplace: Codable {
    var id: UUID
    var name: String
    var serverIDs: [UUID]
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

typealias TermexArchiveSecureStore = SecureStoreAdapter

private struct SecureStoreTransaction {
    /// An archive without a secret leaves the device's own secret in place. The only
    /// delete is a server password detached from a changed login target that no other
    /// record references; it runs after the records are saved (`commitDeletes`), so a
    /// failed or interrupted import can leave an orphaned item but never a record
    /// pointing at a deleted secret.
    private enum Mutation {
        case save(Data)
        case saveSensitive(Data)
    }

    private struct Backup {
        var data: Data?
        var status: LocalSecureStore.SecretPresenceStatus
    }

    private let store: SecureStoreAdapter
    private var orderedIDs: [String] = []
    private var mutations: [String: Mutation] = [:]
    private var backups: [String: Backup] = [:]
    private var deletes: [String] = []

    init(store: SecureStoreAdapter) {
        self.store = store
    }

    mutating func stageSave(id: String, data: Data, sensitive: Bool) {
        stage(id: id, mutation: sensitive ? .saveSensitive(data) : .save(data))
    }

    mutating func stageDelete(id: String) {
        deletes.append(id)
    }

    /// Call only after the records that stopped referencing these items are saved.
    func commitDeletes() {
        for id in deletes {
            store.delete(id)
        }
    }

    mutating func commit() throws {
        for id in orderedIDs {
            try captureBackupIfNeeded(for: id)
            guard let mutation = mutations[id] else { continue }
            try apply(mutation, to: id)
        }
    }

    mutating func rollback() {
        for id in orderedIDs.reversed() {
            guard let backup = backups[id] else { continue }
            switch backup.status {
            case .missing:
                store.delete(id)
            case .present:
                if let data = backup.data {
                    if case .saveSensitive = mutations[id] {
                        try? store.saveSensitive(id, data)
                    } else {
                        try? store.save(id, data)
                    }
                } else {
                    store.delete(id)
                }
            case .unavailable:
                break
            }
        }
        backups.removeAll()
    }

    private mutating func stage(id: String, mutation: Mutation) {
        if mutations[id] == nil {
            orderedIDs.append(id)
        }
        mutations[id] = mutation
    }

    private mutating func captureBackupIfNeeded(for id: String) throws {
        guard backups[id] == nil else { return }
        let status = store.presenceStatus(id)
        switch status {
        case .missing:
            backups[id] = Backup(data: nil, status: .missing)
        case .present:
            guard let data = store.read(id) else {
                throw TermexArchiveTransferError.inaccessibleSecret("secure storage item")
            }
            backups[id] = Backup(data: data, status: .present)
        case .unavailable:
            throw TermexArchiveTransferError.inaccessibleSecret("secure storage item")
        }
    }

    private func apply(_ mutation: Mutation, to id: String) throws {
        switch mutation {
        case .save(let data):
            try store.save(id, data)
        case .saveSensitive(let data):
            try store.saveSensitive(id, data)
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
                passwordData: try secureData(for: server.passwordKeychainID, label: "the password for \(server.displayName)")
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
                privateKeyData: try secureData(for: key.keychainID, label: "the private key \(key.displayName)"),
                passphraseData: try secureData(for: key.passphraseKeychainID, label: "the saved passphrase for \(key.displayName)")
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
                    createdAt: record.createdAt
                )
            }

        let archivedWorkplaces = workplaces.map { workplace in
            ArchivedWorkplace(id: workplace.id, name: workplace.name, serverIDs: workplace.serverIDs)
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
            workplaces: archivedWorkplaces
        )
    }

    private func secureData(for keychainID: String?, label: String) throws -> Data? {
        guard let keychainID else { return nil }
        if let data = secureStore.read(keychainID) {
            return data
        }

        switch secureStore.presenceStatus(keychainID) {
        case .missing:
            return nil
        case .present, .unavailable:
            throw TermexArchiveTransferError.inaccessibleSecret(label)
        }
    }
}

/// Decides whether an archive update keeps a server's login target: the route its saved
/// password travels and the destination it is offered to, resolved as `resolveConfig(for:)`
/// and `resolveProxyHops` (SSHConnectionResolution.swift) do. ssh_config, looked up by the
/// trimmed name first and then the hostname, overrides HostName, Port and User; each
/// ProxyJump token is resolved through ssh_config; the jump host profile (every stored copy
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
        case cycle
        /// Each stored copy of the jump host's id, resolved.
        case copies(Set<Route>)
    }

    private struct Route: Hashable {
        var destination: Endpoint
        var proxyJump: [Endpoint]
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
        // The profile's own destination fields must match exactly (stricter than the resolver);
        // the name matters only through ssh_config.
        guard record.hostname == server.hostname,
              record.port == server.port,
              record.username == server.username,
              record.jumpHostID == server.jumpHostID else {
            return false
        }
        return route(Profile(record), in: before, visited: []) == route(Profile(server), in: after, visited: [])
    }

    /// For a stored server the archive does not carry: whether the archive changes its route
    /// through a jump host profile it edits.
    func routeChanged(_ record: ServerProfile) -> Bool {
        guard record.jumpHostID != nil else { return false }
        let profile = Profile(record)
        return route(profile, in: before, visited: []) != route(profile, in: after, visited: [])
    }

    private func route(_ profile: Profile, in profiles: [UUID: [Profile]], visited: Set<UUID>) -> Route {
        var unreadable: [String] = []
        let config = resolveConfig(name: profile.name, hostname: profile.hostname, unreadable: &unreadable)
        var proxyJump: [Endpoint] = []
        for token in config?.proxyJump ?? [] {
            let parsed = parseProxyJumpToken(token)
            let hop = resolve(parsed.host, unreadable: &unreadable)
            proxyJump.append(Endpoint(
                hostname: hop?.hostName ?? parsed.host,
                port: parsed.port ?? hop?.port ?? 22,
                username: parsed.user ?? hop?.user ?? profile.username
            ))
        }
        var jumpHost = JumpHost.none
        if let jumpHostID = profile.jumpHostID {
            let visited = visited.union([profile.id])
            if visited.contains(jumpHostID) {
                jumpHost = .cycle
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
            proxyJump: proxyJump,
            jumpHost: jumpHost,
            unreadable: unreadable
        )
    }

    private func resolveConfig(name: String, hostname: String, unreadable: inout [String]) -> ResolvedHostConfig? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty, let config = resolve(trimmedName, unreadable: &unreadable) {
            return config
        }
        return resolve(hostname, unreadable: &unreadable)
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
    private static let archiveExtension = "termexarchive"
    private static let archiveDirectoryName = "TermexServerArchives"
    private static let archiveRetention: TimeInterval = 24 * 60 * 60
    private static let manifestPolicy = TermexArchiveManifestPolicy()
    private static let restorePolicy = TermexArchiveRestorePolicy()
    private static let pbkdf2Iterations = 200_000
    private static let minimumPBKDF2Iterations = 50_000
    private static let maximumPBKDF2Iterations = 500_000
    private static let maximumArchiveBytes = 8 * 1024 * 1024

    static func exportArchive(from context: ModelContext, password: String) throws -> URL {
        try exportArchive(from: context, password: password, secureStore: .live)
    }

    static func exportArchive(
        from context: ModelContext,
        password: String,
        secureStore: SecureStoreAdapter
    ) throws -> URL {
        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPassword.isEmpty else {
            throw TermexArchiveTransferError.emptyPassword
        }

        try cleanupGeneratedArchives(removeAll: false)

        let payload = try TermexArchivePayloadBuilder(
            manifestPolicy: manifestPolicy,
            restorePolicy: restorePolicy,
            secureStore: secureStore
        ).build(from: context)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try encoder.encode(payload)
        let envelope = try encrypt(plaintext, password: trimmedPassword)
        let manifest = manifestPolicy.makeManifest(
            appVersion: payload.appVersion,
            createdAt: Date(),
            counts: manifestPolicy.counts(for: payload),
            plaintext: plaintext
        )
        let document = TermexArchiveDocumentV2(manifest: manifest, envelope: envelope)

        let archiveURL = archiveBaseURL()
            .appendingPathComponent(archiveName(), isDirectory: false)
        try FileManager.default.createDirectory(
            at: archiveBaseURL(),
            withIntermediateDirectories: true
        )
        let archiveData = try encoder.encode(document)
        try archiveData.write(to: archiveURL, options: [.atomic, .completeFileProtection])
        return archiveURL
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
        let payload = try readPayload(from: url, password: password)
        let prepared = try makePlan(for: payload, in: context, options: options)
        return try apply(prepared.plan, payload: prepared.payload, into: context, secureStore: secureStore, options: options)
    }

    /// Computes what importing the archive would change, without writing anything.
    static func planImport(
        from url: URL,
        password: String,
        into context: ModelContext,
        options: TermexArchiveImportOptions = TermexArchiveImportOptions()
    ) throws -> ImportPlan {
        try makePlan(for: readPayload(from: url, password: password), in: context, options: options).plan
    }

    private static func readPayload(from url: URL, password: String) throws -> TermexArchivePayload {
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
    /// first) and the others are skipped and reported.
    private static func makePlan(
        for payload: TermexArchivePayload,
        in context: ModelContext,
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
            describe: \.skippedCopy
        )
        payload.servers = plan.uniqueIncoming(payload.servers, kind: .server, id: \.id, secretCount: \.secretCount)
        payload.knownHosts = plan.uniqueIncoming(payload.knownHosts, kind: .knownHost, id: \.id)
        payload.workplaces = plan.uniqueIncoming(payload.workplaces, kind: .workplace, id: \.id)

        let certificates = plan.groupExisting(try context.fetch(FetchDescriptor<CertificateRecord>()), kind: .certificate, id: \.id)
        let keys = plan.groupExisting(storedKeys, kind: .key, id: \.id)
        let storedServers = try context.fetch(FetchDescriptor<ServerProfile>())
        let servers = plan.groupExisting(storedServers, kind: .server, id: \.id)
        let workplaces = plan.groupExisting(try context.fetch(FetchDescriptor<Workplace>()), kind: .workplace, id: \.id)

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

        return (plan, payload)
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
    /// leaves out that sits behind a jump host it edits: the password is detached, and its
    /// Keychain item deleted when nothing else references it.
    private static func apply(
        _ plan: ImportPlan,
        payload: TermexArchivePayload,
        into context: ModelContext,
        secureStore: SecureStoreAdapter,
        options: TermexArchiveImportOptions
    ) throws -> TermexImportSummary {
        var summary = TermexImportSummary(plan: plan)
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
                        secureTransaction.stageSave(id: record.keychainID, data: privateKeyData, sensitive: true)
                    }
                    if let passphraseData = key.passphraseData {
                        let passphraseKeychainID = record.passphraseKeychainID ?? UUID().uuidString
                        secureTransaction.stageSave(id: passphraseKeychainID, data: passphraseData, sensitive: true)
                        record.passphraseKeychainID = passphraseKeychainID
                    }
                }
                keychainIDsByKeyRecordID[key.id] = key.privateKeyData != nil
                    ? records.map(\.keychainID).min()
                    : preferredKeychainID(records.map(\.keychainID), secureStore: secureStore)
            }

            var unboundPasswordIDs: [String] = []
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
                for record in records {
                    let loginTargetChanged = !loginTargets.isSame(record, as: server)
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
                    record.startupSnippetIDs = server.startupSnippetIDs ?? []
                    record.startupSnippetCommands = server.startupSnippetCommands ?? []
                    record.environmentVariables = server.environmentVariables ?? []
                    record.preferredKeyIDs = server.preferredKeyRecordIDs.compactMap { keychainIDsByKeyRecordID[$0] }
                    record.preferredCertificateIDs = server.preferredCertificateIDs

                    if let passwordData = server.passwordData {
                        let passwordKeychainID = record.passwordKeychainID ?? UUID().uuidString
                        secureTransaction.stageSave(id: passwordKeychainID, data: passwordData, sensitive: false)
                        record.passwordKeychainID = passwordKeychainID
                    } else if loginTargetChanged, let passwordKeychainID = record.passwordKeychainID {
                        // Never offer this device's password to a different destination.
                        record.passwordKeychainID = nil
                        unboundPasswordIDs.append(passwordKeychainID)
                        unboundThisServer = true
                    }
                }
                if unboundThisServer {
                    summary.unboundServerPasswords += 1
                }
            }
            let incomingServerIDs = Set(payload.servers.map(\.id))
            for entry in plan.entries where entry.kind == .server && !incomingServerIDs.contains(entry.id) {
                var unboundThisServer = false
                for record in existingServers[entry.id] ?? [] where loginTargets.routeChanged(record) {
                    guard let passwordKeychainID = record.passwordKeychainID else { continue }
                    record.passwordKeychainID = nil
                    unboundPasswordIDs.append(passwordKeychainID)
                    unboundThisServer = true
                }
                if unboundThisServer {
                    summary.unboundServerPasswords += 1
                }
            }
            if !unboundPasswordIDs.isEmpty {
                // Delete a detached password only when no record still points at it.
                let allServers = existingServers.values.joined()
                let allKeys = existingKeys.values.joined()
                var referenced = Set(allServers.compactMap(\.passwordKeychainID))
                referenced.formUnion(allKeys.map(\.keychainID))
                referenced.formUnion(allKeys.compactMap(\.passphraseKeychainID))
                for passwordKeychainID in Set(unboundPasswordIDs).subtracting(referenced).sorted() {
                    secureTransaction.stageDelete(id: passwordKeychainID)
                }
            }

            for knownHost in payload.knownHosts where writes[.knownHost]?.contains(knownHost.id) == true {
                context.insert(KnownHostRecord(
                    id: knownHost.id,
                    hostname: knownHost.hostname,
                    port: knownHost.port,
                    keyFingerprint: knownHost.keyFingerprint,
                    keyType: knownHost.keyType,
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

            try secureTransaction.commit()
            try options.saveModel(context)
            secureTransaction.commitDeletes()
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

    private static func encrypt(_ plaintext: Data, password: String) throws -> TermexArchiveEnvelope {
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

    private static func decrypt(_ envelope: TermexArchiveEnvelope, password: String) throws -> Data {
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

    private static func pbkdf2SHA256(password: Data, salt: Data, iterations: Int, keyLength: Int) -> Data {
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

    private static func randomData(count: Int) -> Data {
        Data((0..<count).map { _ in UInt8.random(in: 0...UInt8.max) })
    }

    private static func readArchiveData(from url: URL) throws -> Data {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = values.fileSize,
           fileSize > maximumArchiveBytes {
            throw TermexArchiveTransferError.archiveTooLarge
        }
        return try Data(contentsOf: url)
    }

    private static func archiveBaseURL() -> URL {
        let baseURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return baseURL.appendingPathComponent(archiveDirectoryName, isDirectory: true)
    }

    /// Archives were written to Caches (purgeable, unprotected) before v3.2;
    /// sweep any that remain there.
    private static func legacyArchiveBaseURL() -> URL {
        let baseURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return baseURL.appendingPathComponent(archiveDirectoryName, isDirectory: true)
    }

    private static func archiveName() -> String {
        let formatter = ISO8601DateFormatter()
        let timestamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        return "\(timestamp).\(archiveExtension)"
    }

    private static func cleanupGeneratedArchives(removeAll: Bool) throws {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: legacyArchiveBaseURL())
        let baseURL = archiveBaseURL()

        guard fileManager.fileExists(atPath: baseURL.path) else { return }

        let entries = try fileManager.contentsOfDirectory(
            at: baseURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )

        for entry in entries {
            if removeAll {
                do {
                    try fileManager.removeItem(at: entry)
                } catch {
                    Log.diagnosticsError("Failed to remove cached archive \(entry.lastPathComponent): \(error.localizedDescription)")
                }
                continue
            }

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
