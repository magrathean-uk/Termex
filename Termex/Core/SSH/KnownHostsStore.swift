import Foundation
import SwiftData
import Crypto
@preconcurrency import NIOSSH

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

actor KnownHostsStore {
    static let shared = KnownHostsStore()

    func validate(hostname: String, port: Int, publicKey: NIOSSHPublicKey, container: ModelContainer)
        async throws
    {
        let (fingerprint, keyType) = fingerprintDetails(for: publicKey)
        let context = ModelContext(container)

        let descriptor = FetchDescriptor<KnownHostRecord>(
            predicate: #Predicate { $0.hostname == hostname && $0.port == port }
        )
        let existing: KnownHostRecord?
        do {
            existing = try context.fetch(descriptor).first
        } catch {
            throw KnownHostsError.persistenceFailed(action: "load")
        }

        if let existing {
            guard existing.keyFingerprint == fingerprint else {
                throw KnownHostsError.keyMismatch(
                    hostname: hostname,
                    port: port,
                    expected: existing.keyFingerprint,
                    received: fingerprint
                )
            }
            return
        }

        let decision = await KnownHostsPromptCoordinator.shared.requestDecision(
            hostname: hostname,
            port: port,
            fingerprint: fingerprint,
            keyType: keyType
        )

        guard decision else {
            throw KnownHostsError.trustDenied(hostname: hostname, port: port)
        }

        let record = KnownHostRecord(
            hostname: hostname,
            port: port,
            keyFingerprint: fingerprint,
            keyType: keyType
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
        let descriptor = FetchDescriptor<KnownHostRecord>(
            predicate: #Predicate { $0.hostname == hostname && $0.port == port }
        )
        let existing: KnownHostRecord?
        do {
            existing = try context.fetch(descriptor).first
        } catch {
            throw KnownHostsError.persistenceFailed(action: "load")
        }
        if let existing {
            context.delete(existing)
            do {
                try context.save()
            } catch {
                throw KnownHostsError.persistenceFailed(action: "remove")
            }
        }
    }

    // MARK: - Private Helpers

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
