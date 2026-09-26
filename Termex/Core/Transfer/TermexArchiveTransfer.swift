import CommonCrypto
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
    var insertedKnownHosts = 0
    var updatedKnownHosts = 0
    var insertedWorkplaces = 0
    var updatedWorkplaces = 0

    var summaryText: String {
        let parts = [
            countText(insertedServers + updatedServers, noun: "server"),
            countText(insertedKeys + updatedKeys, noun: "key"),
            countText(insertedCertificates + updatedCertificates, noun: "certificate"),
            countText(insertedKnownHosts + updatedKnownHosts, noun: "known host"),
            countText(insertedWorkplaces + updatedWorkplaces, noun: "workplace")
        ].filter { !$0.hasPrefix("0 ") }

        return parts.isEmpty ? "Archive imported." : "Imported \(parts.joined(separator: ", "))."
    }

    private func countText(_ count: Int, noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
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

struct TermexArchiveKnownHostRestoreState {
    fileprivate var byID: [UUID: KnownHostRecord]
    fileprivate var byEndpoint: [KnownHostEndpointKey: KnownHostRecord]
    fileprivate var insertedEndpointRecordIDs: Set<UUID> = []

    mutating func recordRestored(_ record: KnownHostRecord, endpointKey: KnownHostEndpointKey, inserted: Bool) {
        byID[record.id] = record
        byEndpoint[endpointKey] = record
        if inserted {
            insertedEndpointRecordIDs.insert(record.id)
        }
    }
}

enum TermexArchiveKnownHostRestoreDecision {
    case update(KnownHostRecord)
    case insert
    case skipConflict(KnownHostRecord)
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
        var byID: [UUID: KnownHostRecord] = [:]
        var byEndpoint: [KnownHostEndpointKey: KnownHostRecord] = [:]
        var duplicatesToDelete: [KnownHostRecord] = []

        for records in Dictionary(grouping: records, by: \.endpointKey).values {
            let sortedRecords = records.sorted {
                if $0.createdAt != $1.createdAt {
                    return $0.createdAt < $1.createdAt
                }
                return $0.id.uuidString < $1.id.uuidString
            }
            guard let keep = sortedRecords.first else { continue }
            byID[keep.id] = keep
            byEndpoint[keep.endpointKey] = keep
            duplicatesToDelete.append(contentsOf: sortedRecords.dropFirst())
        }

        return TermexArchiveKnownHostRestorePlan(
            state: TermexArchiveKnownHostRestoreState(byID: byID, byEndpoint: byEndpoint),
            duplicatesToDelete: duplicatesToDelete
        )
    }

    func resolveKnownHost(
        _ knownHost: ArchivedKnownHost,
        state: TermexArchiveKnownHostRestoreState
    ) -> TermexArchiveKnownHostRestoreDecision {
        let endpointKey = KnownHostRecord.endpointKey(hostname: knownHost.hostname, port: knownHost.port)
        if let existingRecordByID = state.byID[knownHost.id] {
            return .update(existingRecordByID)
        }
        guard let existingRecordByEndpoint = state.byEndpoint[endpointKey] else {
            return .insert
        }
        if state.insertedEndpointRecordIDs.contains(existingRecordByEndpoint.id)
            || existingRecordByEndpoint.keyFingerprint == knownHost.keyFingerprint {
            return .update(existingRecordByEndpoint)
        }
        return .skipConflict(existingRecordByEndpoint)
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
    private enum Mutation {
        case save(Data)
        case saveSensitive(Data)
        case delete
    }

    private struct Backup {
        var data: Data?
        var status: LocalSecureStore.SecretPresenceStatus
    }

    private let store: SecureStoreAdapter
    private var orderedIDs: [String] = []
    private var mutations: [String: Mutation] = [:]
    private var backups: [String: Backup] = [:]

    init(store: SecureStoreAdapter) {
        self.store = store
    }

    mutating func stageSave(id: String, data: Data, sensitive: Bool) {
        stage(id: id, mutation: sensitive ? .saveSensitive(data) : .save(data))
    }

    mutating func stageDelete(id: String) {
        stage(id: id, mutation: .delete)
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
                    try? store.save(id, data)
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
        case .delete:
            store.delete(id)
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

        let keyByKeychainID = Dictionary(uniqueKeysWithValues: keys.map { ($0.keychainID, $0) })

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

    static func importArchive(
        from url: URL,
        password: String,
        into context: ModelContext,
        secureStore: SecureStoreAdapter
    ) throws -> TermexImportSummary {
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
            return try applyPayload(payload, into: context, secureStore: secureStore)
        }

        guard let envelope = try? decoder.decode(TermexArchiveEnvelope.self, from: fileData) else {
            throw TermexArchiveTransferError.invalidArchive
        }
        try manifestPolicy.validateArchiveVersion(envelope.version)
        let plaintext = try decrypt(envelope, password: trimmedPassword)
        let payload = try decoder.decode(TermexArchivePayload.self, from: plaintext)
        try manifestPolicy.validatePayloadVersion(payload.version)
        return try applyPayload(payload, into: context, secureStore: secureStore)
    }

    private static func applyPayload(
        _ payload: TermexArchivePayload,
        into context: ModelContext,
        secureStore: SecureStoreAdapter
    ) throws -> TermexImportSummary {
        var summary = TermexImportSummary()
        let autosaveWasEnabled = context.autosaveEnabled
        context.autosaveEnabled = false
        defer {
            context.autosaveEnabled = autosaveWasEnabled
        }

        var secureTransaction = SecureStoreTransaction(store: secureStore)

        do {
            let existingServers = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<ServerProfile>()).map { ($0.id, $0) })
            let existingKeys = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<KeyRecord>()).map { ($0.id, $0) })
            let existingCertificates = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<CertificateRecord>()).map { ($0.id, $0) })
            let fetchedKnownHosts = try context.fetch(FetchDescriptor<KnownHostRecord>())
            let existingWorkplaces = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<Workplace>()).map { ($0.id, $0) })

            var knownHostPlan = restorePolicy.prepareKnownHosts(fetchedKnownHosts)
            for duplicate in knownHostPlan.duplicatesToDelete {
                context.delete(duplicate)
            }

            var keychainIDsByKeyRecordID: [UUID: String] = [:]
            var countedKnownHostInsertIDs = Set<UUID>()
            var countedKnownHostUpdateIDs = Set<UUID>()

            for certificate in payload.certificates {
                let record = existingCertificates[certificate.id]
                    ?? {
                        let newRecord = CertificateRecord(
                            id: certificate.id,
                            name: certificate.name,
                            certType: certificate.certType,
                            publicKeyData: certificate.publicKeyData
                        )
                        context.insert(newRecord)
                        summary.insertedCertificates += 1
                        return newRecord
                    }()

                if existingCertificates[certificate.id] != nil {
                    summary.updatedCertificates += 1
                }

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

            for key in payload.keys {
                let record = existingKeys[key.id]
                    ?? {
                        let keychainID = UUID().uuidString
                        let newRecord = KeyRecord(
                            id: key.id,
                            name: key.name,
                            keyType: key.keyType,
                            keychainID: keychainID
                        )
                        context.insert(newRecord)
                        summary.insertedKeys += 1
                        return newRecord
                    }()

                if existingKeys[key.id] != nil {
                    summary.updatedKeys += 1
                }

                record.name = key.name
                record.keyType = key.keyType
                record.publicKeyData = key.publicKeyData
                record.fingerprint = key.fingerprint
                record.comment = key.comment
                record.certificateIDs = key.certificateIDs

                if let privateKeyData = key.privateKeyData {
                    secureTransaction.stageSave(id: record.keychainID, data: privateKeyData, sensitive: true)
                } else {
                    secureTransaction.stageDelete(id: record.keychainID)
                }

                if let passphraseData = key.passphraseData {
                    let passphraseKeychainID = record.passphraseKeychainID ?? UUID().uuidString
                    secureTransaction.stageSave(id: passphraseKeychainID, data: passphraseData, sensitive: true)
                    record.passphraseKeychainID = passphraseKeychainID
                } else if let existingPassphraseID = record.passphraseKeychainID {
                    secureTransaction.stageDelete(id: existingPassphraseID)
                    record.passphraseKeychainID = nil
                }

                keychainIDsByKeyRecordID[record.id] = record.keychainID
            }

            for server in payload.servers {
                let record = existingServers[server.id]
                    ?? {
                        let newRecord = ServerProfile(
                            id: server.id,
                            name: server.name,
                            hostname: server.hostname,
                            port: server.port,
                            username: server.username
                        )
                        context.insert(newRecord)
                        summary.insertedServers += 1
                        return newRecord
                    }()

                if existingServers[server.id] != nil {
                    summary.updatedServers += 1
                }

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
                } else if let existingPasswordID = record.passwordKeychainID {
                    secureTransaction.stageDelete(id: existingPasswordID)
                    record.passwordKeychainID = nil
                }
            }

            for knownHost in restorePolicy.importKnownHosts(payload.knownHosts) {
                let endpointKey = KnownHostRecord.endpointKey(hostname: knownHost.hostname, port: knownHost.port)
                let decision = restorePolicy.resolveKnownHost(knownHost, state: knownHostPlan.state)
                let existingRecord: KnownHostRecord?
                let record: KnownHostRecord
                switch decision {
                case .update(let existing):
                    existingRecord = existing
                    record = existing
                case .insert:
                    existingRecord = nil
                    record = {
                        let newRecord = KnownHostRecord(
                            id: knownHost.id,
                            hostname: knownHost.hostname,
                            port: knownHost.port,
                            keyFingerprint: knownHost.keyFingerprint,
                            keyType: knownHost.keyType,
                            createdAt: knownHost.createdAt
                        )
                        context.insert(newRecord)
                        if countedKnownHostInsertIDs.insert(newRecord.id).inserted {
                            summary.insertedKnownHosts += 1
                        }
                        return newRecord
                    }()
                case .skipConflict(let conflictingRecord):
                    Log.diagnosticsError(
                        "Skipped conflicting archive known host for \(knownHost.hostname):\(knownHost.port). Local fingerprint \(conflictingRecord.keyFingerprint) kept over imported fingerprint \(knownHost.keyFingerprint)."
                    )
                    continue
                }

                if existingRecord != nil && countedKnownHostUpdateIDs.insert(record.id).inserted {
                    summary.updatedKnownHosts += 1
                }

                record.hostname = knownHost.hostname
                record.port = knownHost.port
                record.keyFingerprint = knownHost.keyFingerprint
                record.keyType = knownHost.keyType
                record.createdAt = knownHost.createdAt

                knownHostPlan.state.recordRestored(record, endpointKey: endpointKey, inserted: existingRecord == nil)
            }

            for workplace in payload.workplaces {
                let record = existingWorkplaces[workplace.id]
                    ?? {
                        let newRecord = Workplace(id: workplace.id, name: workplace.name)
                        context.insert(newRecord)
                        summary.insertedWorkplaces += 1
                        return newRecord
                    }()

                if existingWorkplaces[workplace.id] != nil {
                    summary.updatedWorkplaces += 1
                }

                record.name = workplace.name
                record.serverIDs = workplace.serverIDs
            }

            try secureTransaction.commit()
            try context.save()
            return summary
        } catch {
            secureTransaction.rollback()
            if context.hasChanges {
                context.rollback()
            }
            throw error
        }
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
