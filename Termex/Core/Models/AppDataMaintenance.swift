import Foundation
import SwiftData
import os

private let maintenanceLog = Logger(subsystem: "com.magrathean.Termex", category: "AppDataMaintenance")

struct AppDataMaintenanceResult {
    var removedKeyReferences = 0
    var removedCertificateReferences = 0
    var removedJumpHostReferences = 0
    var removedJumpHostCycles = 0
    var removedWorkplaceServerReferences = 0
    var removedKeyCertificateReferences = 0
    var failedStaleRunningTransfers = 0
    var missingLocalSecrets: [MissingLocalSecretReference] = []

    var didMutate: Bool {
        removedKeyReferences > 0
            || removedCertificateReferences > 0
            || removedJumpHostReferences > 0
            || removedJumpHostCycles > 0
            || removedWorkplaceServerReferences > 0
            || removedKeyCertificateReferences > 0
            || failedStaleRunningTransfers > 0
    }

    var hasMissingLocalSecrets: Bool {
        !missingLocalSecrets.isEmpty
    }

    var summary: String {
        [
            removedKeyReferences > 0 ? "key refs=\(removedKeyReferences)" : nil,
            removedCertificateReferences > 0 ? "cert refs=\(removedCertificateReferences)" : nil,
            removedJumpHostReferences > 0 ? "jump refs=\(removedJumpHostReferences)" : nil,
            removedJumpHostCycles > 0 ? "jump cycles=\(removedJumpHostCycles)" : nil,
            removedWorkplaceServerReferences > 0 ? "workplace refs=\(removedWorkplaceServerReferences)" : nil,
            removedKeyCertificateReferences > 0 ? "key->cert refs=\(removedKeyCertificateReferences)" : nil,
            failedStaleRunningTransfers > 0 ? "stale transfers=\(failedStaleRunningTransfers)" : nil,
            hasMissingLocalSecrets ? "missing secrets=\(missingLocalSecrets.count)" : nil,
        ]
        .compactMap { $0 }
        .joined(separator: ", ")
    }

    var missingLocalSecretsSummary: String {
        [
            missingLocalSecretsCount(for: .serverPassword) > 0
                ? "server passwords=\(missingLocalSecretsCount(for: .serverPassword))" : nil,
            missingLocalSecretsCount(for: .privateKey) > 0
                ? "private keys=\(missingLocalSecretsCount(for: .privateKey))" : nil,
            missingLocalSecretsCount(for: .keyPassphrase) > 0
                ? "key passphrases=\(missingLocalSecretsCount(for: .keyPassphrase))" : nil,
        ]
        .compactMap { $0 }
        .joined(separator: ", ")
    }

    func missingLocalSecretsCount(for kind: MissingLocalSecretReference.Kind) -> Int {
        missingLocalSecrets.reduce(into: 0) { count, issue in
            if issue.kind == kind {
                count += 1
            }
        }
    }

    func missingLocalSecretsMessage(maxNames: Int = 3) -> String {
        guard hasMissingLocalSecrets else { return "" }

        var names: [String] = []
        for issue in missingLocalSecrets {
            guard !names.contains(issue.recordName) else { continue }
            names.append(issue.recordName)
            if names.count == maxNames {
                break
            }
        }
        var message = "Termex found \(missingLocalSecrets.count) synced credential reference"
        message += missingLocalSecrets.count == 1 ? "" : "s"
        message += " without a matching local secret. Server records were kept, but you will need to re-enter passwords or passphrases, or re-import keys on this device before connecting."

        if !names.isEmpty {
            message += " Affected: \(names.joined(separator: ", "))."
            if missingLocalSecrets.count > maxNames {
                message += " +\(missingLocalSecrets.count - maxNames) more."
            }
        }

        message += " This can happen when server metadata syncs through iCloud while secrets stay device-local."
        return message
    }
}

struct MissingLocalSecretReference: Hashable, Identifiable {
    enum Kind: String, Hashable {
        case serverPassword
        case privateKey
        case keyPassphrase
    }

    let kind: Kind
    let recordID: UUID
    let recordName: String

    var id: String {
        "\(kind.rawValue):\(recordID.uuidString)"
    }
}

enum ServerGraphValidator {
    static func createsCycle(serverID: UUID?, selectedJumpHostID: UUID?, in servers: [ServerProfile]) -> Bool {
        guard let selectedJumpHostID else { return false }
        // Synced stores can hold several records with one id, each with its own jump host,
        // so follow every copy: a cycle through any of them counts. The answer does not
        // depend on fetch order.
        var jumpHostIDs: [UUID: Set<UUID>] = [:]
        for server in servers {
            jumpHostIDs[server.id, default: []].formUnion(server.jumpHostID.map { [$0] } ?? [])
        }
        if let serverID {
            jumpHostIDs[serverID] = [selectedJumpHostID]
        }
        var onPath: Set<UUID> = []
        var finished: Set<UUID> = []

        func reachesCycle(from id: UUID) -> Bool {
            if onPath.contains(id) { return true }
            if finished.contains(id) { return false }
            onPath.insert(id)
            defer {
                onPath.remove(id)
                finished.insert(id)
            }
            return jumpHostIDs[id, default: []].contains { reachesCycle(from: $0) }
        }

        return reachesCycle(from: serverID ?? selectedJumpHostID)
    }

    static func validationMessage(serverID: UUID?, selectedJumpHostID: UUID?, in servers: [ServerProfile]) -> String? {
        guard createsCycle(serverID: serverID, selectedJumpHostID: selectedJumpHostID, in: servers) else {
            return nil
        }

        if serverID == nil {
            return "This jump-host chain already contains a cycle. Pick another server or clear the existing cycle first."
        }
        return "This jump-host selection would create a cycle. Choose another server."
    }
}

@MainActor
@discardableResult
func migrateStaleRunningTransfers(in context: ModelContext) throws -> Int {
    let records = try context.fetch(FetchDescriptor<TransferRecord>())
        .filter { $0.state == .running }
    for record in records {
        record.state = .failed
        record.failureReason = "appTerminated"
        record.finishedAt = .now
    }
    if records.isEmpty == false {
        try context.save()
    }
    return records.count
}

@MainActor
enum AppDataMaintenance {
    @discardableResult
    static func deleteTransferRecords(for serverID: UUID, in context: ModelContext) throws -> Int {
        let id = serverID.uuidString
        let records = try context.fetch(FetchDescriptor<TransferRecord>(
            predicate: #Predicate { $0.serverID == id }
        ))
        for record in records {
            context.delete(record)
        }
        if !records.isEmpty {
            try context.save()
        }
        return records.count
    }

    static func repairDanglingReferences(
        in context: ModelContext,
        secureStore: SecureStoreAdapter = .live
    ) throws -> AppDataMaintenanceResult {
        var result = AppDataMaintenanceResult()
        result.failedStaleRunningTransfers = try migrateStaleRunningTransfers(in: context)

        let servers = try context.fetch(FetchDescriptor<ServerProfile>())
        let keys = try context.fetch(FetchDescriptor<KeyRecord>())
        let certificates = try context.fetch(FetchDescriptor<CertificateRecord>())
        let workplaces = try context.fetch(FetchDescriptor<Workplace>())

        let validServerIDs = Set(servers.map(\.id))
        let validKeyIDs = Set(keys.map(\.keychainID))
        let validCertificateIDs = Set(certificates.map(\.id))

        for key in keys {
            let existing = key.certificateIDs
            let filtered = existing.filter { validCertificateIDs.contains($0) }
            let removed = existing.count - filtered.count
            if removed > 0 {
                key.certificateIDs = filtered
                result.removedKeyCertificateReferences += removed
            }
        }

        for server in servers {
            result.removedKeyReferences += server.retainOnlyPreferredKeyIDs(validKeyIDs)
            result.removedCertificateReferences += server.retainOnlyPreferredCertificateIDs(validCertificateIDs)

            if let jumpHostID = server.jumpHostID, !validServerIDs.contains(jumpHostID) {
                server.jumpHostID = nil
                result.removedJumpHostReferences += 1
                continue
            }

            if let jumpHostID = server.jumpHostID,
               ServerGraphValidator.createsCycle(serverID: server.id, selectedJumpHostID: jumpHostID, in: servers) {
                server.jumpHostID = nil
                result.removedJumpHostCycles += 1
            }
        }

        for workplace in workplaces {
            result.removedWorkplaceServerReferences += workplace.retainOnlyServerIDs(validServerIDs)
        }

        result.missingLocalSecrets = SecretInventory.catalog(
            servers: servers,
            keys: keys
        ).missingLocalSecretReferences(secureStore: secureStore)

        if result.didMutate {
            try context.save()
            maintenanceLog.info("Repaired persisted app data: \(result.summary, privacy: .public)")
        }

        if result.hasMissingLocalSecrets {
            maintenanceLog.warning("Detected device-local secret gaps: \(result.missingLocalSecretsSummary, privacy: .public)")
        }

        return result
    }
}
