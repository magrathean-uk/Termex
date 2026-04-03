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

    var didMutate: Bool {
        removedKeyReferences > 0
            || removedCertificateReferences > 0
            || removedJumpHostReferences > 0
            || removedJumpHostCycles > 0
            || removedWorkplaceServerReferences > 0
            || removedKeyCertificateReferences > 0
    }

    var summary: String {
        [
            removedKeyReferences > 0 ? "key refs=\(removedKeyReferences)" : nil,
            removedCertificateReferences > 0 ? "cert refs=\(removedCertificateReferences)" : nil,
            removedJumpHostReferences > 0 ? "jump refs=\(removedJumpHostReferences)" : nil,
            removedJumpHostCycles > 0 ? "jump cycles=\(removedJumpHostCycles)" : nil,
            removedWorkplaceServerReferences > 0 ? "workplace refs=\(removedWorkplaceServerReferences)" : nil,
            removedKeyCertificateReferences > 0 ? "key->cert refs=\(removedKeyCertificateReferences)" : nil,
        ]
        .compactMap { $0 }
        .joined(separator: ", ")
    }
}

enum ServerGraphValidator {
    static func createsCycle(serverID: UUID?, selectedJumpHostID: UUID?, in servers: [ServerProfile]) -> Bool {
        guard let selectedJumpHostID else { return false }
        let lookup = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0) })
        var visited: Set<UUID> = serverID.map { [$0] } ?? []
        var currentID: UUID? = selectedJumpHostID

        while let id = currentID {
            if visited.contains(id) {
                return true
            }
            visited.insert(id)
            currentID = lookup[id]?.jumpHostID
        }

        return false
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
enum AppDataMaintenance {
    static func repairDanglingReferences(in context: ModelContext) throws -> AppDataMaintenanceResult {
        var result = AppDataMaintenanceResult()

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

        if result.didMutate {
            try context.save()
            maintenanceLog.info("Repaired persisted app data: \(result.summary, privacy: .public)")
        }

        return result
    }
}
