import Foundation
import SwiftData
import Crypto
@preconcurrency import NIOSSH

protocol KnownHostsTrustValidating: Sendable {
    func validate(
        hostname: String,
        port: Int,
        publicKey: NIOSSHPublicKey,
        container: ModelContainer
    ) async throws
}

enum KnownHostsError: LocalizedError {
    case keyMismatch(hostname: String, port: Int, expected: String, received: String)
    case trustDenied(hostname: String, port: Int)
    case persistenceFailed(action: String)

    var errorDescription: String? {
        switch self {
        case .keyMismatch(let hostname, let port, let expected, let received):
            return "Host key mismatch for \(hostname):\(port). Expected \(expected), got \(received)."
        case .trustDenied(let hostname, let port):
            return "Host key not trusted for \(hostname):\(port)."
        case .persistenceFailed(let action):
            return "Couldn't \(action) the known host entry."
        }
    }
}

actor KnownHostsStore: KnownHostsTrustValidating {
    static let shared = KnownHostsStore()

    struct EndpointResolution {
        let matchedRecord: KnownHostRecord?
        let canonicalRecord: KnownHostRecord?
        let duplicateRecords: [KnownHostRecord]
    }

    func validate(hostname: String, port: Int, publicKey: NIOSSHPublicKey, container: ModelContainer)
        async throws
    {
        let (fingerprint, keyType) = fingerprintDetails(for: publicKey)
        try await validate(
            KnownHostTrustRequest(
                hostname: hostname,
                port: port,
                fingerprint: fingerprint,
                keyType: keyType
            ),
            container: container
        )
    }

    func validate(_ trustRequest: KnownHostTrustRequest, container: ModelContainer) async throws {
        let context = ModelContext(container)

        let existingRecords: [KnownHostRecord]
        do {
            existingRecords = try fetchRecords(
                hostname: trustRequest.hostname,
                port: trustRequest.port,
                context: context
            )
        } catch {
            throw KnownHostsError.persistenceFailed(action: "load")
        }

        let resolution = Self.resolveEndpointRecords(
            existingRecords,
            receivedFingerprint: trustRequest.fingerprint
        )
        if let existing = resolution.matchedRecord {
            try persistResolvedEndpoint(
                resolution,
                keep: existing,
                keyType: trustRequest.keyType,
                action: "save",
                context: context
            )
            return
        }
        if let existing = resolution.canonicalRecord {
            throw KnownHostsError.keyMismatch(
                hostname: trustRequest.hostname,
                port: trustRequest.port,
                expected: existing.keyFingerprint,
                received: trustRequest.fingerprint
            )
        }

        let decision = await KnownHostsPromptCoordinator.shared.requestDecision(for: trustRequest)

        guard decision else {
            throw KnownHostsError.trustDenied(hostname: trustRequest.hostname, port: trustRequest.port)
        }

        // Re-fetch after the prompt so another connection can win the TOFU race and
        // persist the same host key before the user taps Trust here. That closes the
        // changed-host-key window without inserting a second conflicting record.
        let refreshedRecords: [KnownHostRecord]
        do {
            refreshedRecords = try fetchRecords(
                hostname: trustRequest.hostname,
                port: trustRequest.port,
                context: context
            )
        } catch {
            throw KnownHostsError.persistenceFailed(action: "load")
        }
        let refreshedResolution = Self.resolveEndpointRecords(
            refreshedRecords,
            receivedFingerprint: trustRequest.fingerprint
        )
        if let existing = refreshedResolution.matchedRecord {
            try persistResolvedEndpoint(
                refreshedResolution,
                keep: existing,
                keyType: trustRequest.keyType,
                action: "save",
                context: context
            )
            return
        }
        if let existing = refreshedResolution.canonicalRecord {
            throw KnownHostsError.keyMismatch(
                hostname: trustRequest.hostname,
                port: trustRequest.port,
                expected: existing.keyFingerprint,
                received: trustRequest.fingerprint
            )
        }

        let record = KnownHostRecord(
            hostname: trustRequest.hostname,
            port: trustRequest.port,
            keyFingerprint: trustRequest.fingerprint,
            keyType: trustRequest.keyType
        )
        context.insert(record)
        do {
            try context.save()
        } catch {
            throw KnownHostsError.persistenceFailed(action: "save")
        }
    }

    func removeEntry(hostname: String, port: Int, container: ModelContainer) throws {
        let context = ModelContext(container)
        let existingRecords: [KnownHostRecord]
        do {
            existingRecords = try fetchRecords(hostname: hostname, port: port, context: context)
        } catch {
            throw KnownHostsError.persistenceFailed(action: "load")
        }
        if !existingRecords.isEmpty {
            for existing in existingRecords {
                context.delete(existing)
            }
            do {
                try context.save()
            } catch {
                throw KnownHostsError.persistenceFailed(action: "remove")
            }
        }
    }

    // MARK: - Private Helpers

    private func fetchRecords(hostname: String, port: Int, context: ModelContext) throws -> [KnownHostRecord] {
        let descriptor = FetchDescriptor<KnownHostRecord>(
            predicate: #Predicate { $0.hostname == hostname && $0.port == port }
        )
        return try context.fetch(descriptor)
    }

    private func persistResolvedEndpoint(
        _ resolution: EndpointResolution,
        keep record: KnownHostRecord,
        keyType: String,
        action: String,
        context: ModelContext
    ) throws {
        var needsSave = false
        if record.keyType != keyType {
            record.keyType = keyType
            needsSave = true
        }
        for duplicate in resolution.duplicateRecords where duplicate.id != record.id {
            context.delete(duplicate)
            needsSave = true
        }
        guard needsSave else { return }
        do {
            try context.save()
        } catch {
            throw KnownHostsError.persistenceFailed(action: action)
        }
    }

    static func resolveEndpointRecords(
        _ records: [KnownHostRecord],
        receivedFingerprint: String
    ) -> EndpointResolution {
        let sortedRecords = records.sorted {
            if $0.createdAt != $1.createdAt {
                return $0.createdAt < $1.createdAt
            }
            return $0.id.uuidString < $1.id.uuidString
        }

        guard let canonicalRecord = sortedRecords.first else {
            return EndpointResolution(
                matchedRecord: nil,
                canonicalRecord: nil,
                duplicateRecords: []
            )
        }

        let duplicates = sortedRecords.filter { $0.id != canonicalRecord.id }
        if canonicalRecord.keyFingerprint == receivedFingerprint {
            return EndpointResolution(
                matchedRecord: canonicalRecord,
                canonicalRecord: canonicalRecord,
                duplicateRecords: duplicates
            )
        }
        return EndpointResolution(
            matchedRecord: nil,
            canonicalRecord: canonicalRecord,
            duplicateRecords: duplicates
        )
    }

    private func fingerprintDetails(for key: NIOSSHPublicKey) -> (String, String) {
        let openSSHKey = String(openSSHPublicKey: key)
        let parts = openSSHKey.split(separator: " ")
        let keyType = parts.first.map(String.init) ?? "Unknown"
        guard parts.count > 1,
              let keyData = Data(base64Encoded: String(parts[1])) else {
            return ("Unknown", keyType)
        }

        let digest = SHA256.hash(data: keyData)
        let fingerprint = "SHA256:\(Data(digest).base64EncodedString())"
        return (fingerprint, keyType)
    }
}
