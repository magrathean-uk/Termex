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
    case inaccessibleSecret(String)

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
        case .inaccessibleSecret(let label):
            return "Couldn't read \(label) from secure storage. Unlock the device and try again."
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

private struct ArchivedKnownHost: Codable {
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

@MainActor
enum TermexArchiveTransfer {
    private static let archiveExtension = "termexarchive"
    private static let archiveDirectoryName = "TermexServerArchives"
    private static let archiveRetention: TimeInterval = 7 * 24 * 60 * 60
    private static let payloadVersion = 1
    private static let pbkdf2Iterations = 200_000

    static func exportArchive(from context: ModelContext, password: String) throws -> URL {
        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPassword.isEmpty else {
            throw TermexArchiveTransferError.emptyPassword
        }

        try cleanupGeneratedArchives(removeAll: false)

        let payload = try buildPayload(from: context)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try encoder.encode(payload)
        let envelope = try encrypt(plaintext, password: trimmedPassword)

        let archiveURL = archiveBaseURL()
            .appendingPathComponent(archiveName(), isDirectory: false)
        try FileManager.default.createDirectory(
            at: archiveBaseURL(),
            withIntermediateDirectories: true
        )
        let envelopeData = try encoder.encode(envelope)
        try envelopeData.write(to: archiveURL, options: .atomic)
        return archiveURL
    }

    static func importArchive(from url: URL, password: String, into context: ModelContext) throws -> TermexImportSummary {
        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPassword.isEmpty else {
            throw TermexArchiveTransferError.emptyPassword
        }

        let fileData = try readArchiveData(from: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        guard let envelope = try? decoder.decode(TermexArchiveEnvelope.self, from: fileData) else {
            throw TermexArchiveTransferError.invalidArchive
        }
        guard envelope.version == payloadVersion else {
            throw TermexArchiveTransferError.invalidArchive
        }

        let plaintext = try decrypt(envelope, password: trimmedPassword)
        let payload = try decoder.decode(TermexArchivePayload.self, from: plaintext)
        guard payload.version == payloadVersion else {
            throw TermexArchiveTransferError.invalidArchive
        }
        return try applyPayload(payload, into: context)
    }

    private static func buildPayload(from context: ModelContext) throws -> TermexArchivePayload {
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

        let archivedKnownHosts = knownHosts.map { record in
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
            version: payloadVersion,
            createdAt: Date(),
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown",
            servers: archivedServers,
            keys: archivedKeys,
            certificates: archivedCertificates,
            knownHosts: archivedKnownHosts,
            workplaces: archivedWorkplaces
        )
    }

    private static func applyPayload(_ payload: TermexArchivePayload, into context: ModelContext) throws -> TermexImportSummary {
        var summary = TermexImportSummary()

        let existingServers = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<ServerProfile>()).map { ($0.id, $0) })
        let existingKeys = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<KeyRecord>()).map { ($0.id, $0) })
        let existingCertificates = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<CertificateRecord>()).map { ($0.id, $0) })
        let existingKnownHosts = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<KnownHostRecord>()).map { ($0.id, $0) })
        let existingWorkplaces = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<Workplace>()).map { ($0.id, $0) })

        var keychainIDsByKeyRecordID: [UUID: String] = [:]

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
                try LocalSecureStore.saveSensitive(id: record.keychainID, data: privateKeyData)
            } else {
                LocalSecureStore.delete(id: record.keychainID)
            }

            if let passphraseData = key.passphraseData {
                let passphraseKeychainID = record.passphraseKeychainID ?? UUID().uuidString
                try LocalSecureStore.saveSensitive(id: passphraseKeychainID, data: passphraseData)
                record.passphraseKeychainID = passphraseKeychainID
            } else if let existingPassphraseID = record.passphraseKeychainID {
                LocalSecureStore.delete(id: existingPassphraseID)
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
            record.preferredKeyIDs = server.preferredKeyRecordIDs.compactMap { keychainIDsByKeyRecordID[$0] }
            record.preferredCertificateIDs = server.preferredCertificateIDs

            if let passwordData = server.passwordData {
                let passwordKeychainID = record.passwordKeychainID ?? UUID().uuidString
                try LocalSecureStore.save(id: passwordKeychainID, data: passwordData)
                record.passwordKeychainID = passwordKeychainID
            } else if let existingPasswordID = record.passwordKeychainID {
                LocalSecureStore.delete(id: existingPasswordID)
                record.passwordKeychainID = nil
            }
        }

        for knownHost in payload.knownHosts {
            let record = existingKnownHosts[knownHost.id]
                ?? {
                    let newRecord = KnownHostRecord(
                        id: knownHost.id,
                        hostname: knownHost.hostname,
                        port: knownHost.port,
                        keyFingerprint: knownHost.keyFingerprint,
                        keyType: knownHost.keyType,
                        createdAt: knownHost.createdAt
                    )
                    context.insert(newRecord)
                    summary.insertedKnownHosts += 1
                    return newRecord
                }()

            if existingKnownHosts[knownHost.id] != nil {
                summary.updatedKnownHosts += 1
            }

            record.hostname = knownHost.hostname
            record.port = knownHost.port
            record.keyFingerprint = knownHost.keyFingerprint
            record.keyType = knownHost.keyType
            record.createdAt = knownHost.createdAt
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

        try context.save()
        return summary
    }

    private static func secureData(for keychainID: String?, label: String) throws -> Data? {
        guard let keychainID else { return nil }
        if let data = LocalSecureStore.read(id: keychainID) {
            return data
        }

        switch LocalSecureStore.presenceStatus(id: keychainID) {
        case .missing:
            return nil
        case .present, .unavailable:
            throw TermexArchiveTransferError.inaccessibleSecret(label)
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
            version: payloadVersion,
            createdAt: Date(),
            salt: salt,
            iterations: pbkdf2Iterations,
            sealedBox: combined
        )
    }

    private static func decrypt(_ envelope: TermexArchiveEnvelope, password: String) throws -> Data {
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
        let key = SymmetricKey(data: password)
        let blocks = Int(ceil(Double(keyLength) / Double(SHA256.byteCount)))
        var derived = Data()

        for blockIndex in 1...blocks {
            var saltBlock = salt
            var block = UInt32(blockIndex).bigEndian
            withUnsafeBytes(of: &block) { saltBlock.append(contentsOf: $0) }

            var accumulator = Data(HMAC<SHA256>.authenticationCode(for: saltBlock, using: key))
            var previous = accumulator

            if iterations > 1 {
                for _ in 1..<iterations {
                    previous = Data(HMAC<SHA256>.authenticationCode(for: previous, using: key))
                    xorInPlace(&accumulator, with: previous)
                }
            }

            derived.append(accumulator)
        }

        return derived.prefix(keyLength)
    }

    private static func xorInPlace(_ lhs: inout Data, with rhs: Data) {
        let lhsBytes = [UInt8](lhs)
        let rhsBytes = [UInt8](rhs)
        let mixed = zip(lhsBytes, rhsBytes).map(^)
        lhs = Data(mixed)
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
        return try Data(contentsOf: url)
    }

    private static func archiveBaseURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(archiveDirectoryName, isDirectory: true)
    }

    private static func archiveName() -> String {
        let formatter = ISO8601DateFormatter()
        let timestamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        return "\(timestamp).\(archiveExtension)"
    }

    private static func cleanupGeneratedArchives(removeAll: Bool) throws {
        let fileManager = FileManager.default
        let baseURL = archiveBaseURL()

        guard fileManager.fileExists(atPath: baseURL.path) else { return }

        let entries = try fileManager.contentsOfDirectory(
            at: baseURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )

        for entry in entries {
            if removeAll {
                try? fileManager.removeItem(at: entry)
                continue
            }

            let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey])
            let modifiedAt = values?.contentModificationDate ?? .distantPast
            if Date().timeIntervalSince(modifiedAt) > archiveRetention {
                try? fileManager.removeItem(at: entry)
            }
        }
    }
}
