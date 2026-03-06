import Foundation
import SwiftData
import Crypto
@preconcurrency import NIOSSH

enum KnownHostsError: LocalizedError {
    case keyMismatch(hostname: String, port: Int, expected: String, received: String)
    case trustDenied(hostname: String, port: Int)

    var errorDescription: String? {
        switch self {
        case .keyMismatch(let hostname, let port, let expected, let received):
            return "Host key mismatch for \(hostname):\(port). Expected \(expected), got \(received)."
        case .trustDenied(let hostname, let port):
            return "Host key not trusted for \(hostname):\(port)."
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
        let existing = (try? context.fetch(descriptor))?.first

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
        try? context.save()
    }

    func removeEntry(hostname: String, port: Int, container: ModelContainer) throws {
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<KnownHostRecord>(
            predicate: #Predicate { $0.hostname == hostname && $0.port == port }
        )
        if let existing = (try? context.fetch(descriptor))?.first {
            context.delete(existing)
            try context.save()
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
