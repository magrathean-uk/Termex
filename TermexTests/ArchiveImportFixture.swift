import CommonCrypto
import CryptoKit
import Foundation
import SwiftData
@testable import Termex

/// Builds hand-written Termex archives (legacy envelope format) so tests control
/// the exact payload, including duplicate ids and absent secrets.
enum ArchiveImportFixture {
    static let password = "fixture-password"
    static let iterations = 50_000

    static func server(
        id: UUID,
        name: String,
        hostname: String = "host.example",
        port: Int = 22,
        username: String = "deploy",
        jumpHostID: UUID? = nil,
        startupCommand: String? = nil,
        passwordData: Data? = nil,
        preferredKeyRecordIDs: [UUID] = [],
        portForwards: [[String: Any]] = [],
        settings: [String: Any]? = nil
    ) -> [String: Any] {
        var server: [String: Any] = [
            "id": id.uuidString,
            "name": name,
            "hostname": hostname,
            "port": port,
            "username": username,
            "authModeRaw": AuthMode.password.rawValue,
            "identitiesOnly": false,
            "portForwards": portForwards,
            "usePersistentTmux": false,
            "preferredKeyRecordIDs": preferredKeyRecordIDs.map(\.uuidString),
            "preferredCertificateIDs": [Any]()
        ]
        if let jumpHostID {
            server["jumpHostID"] = jumpHostID.uuidString
        }
        if let startupCommand {
            server["startupCommand"] = startupCommand
        }
        if let passwordData {
            server["passwordData"] = passwordData.base64EncodedString()
        }
        if let settings {
            server["settings"] = settings
        }
        return server
    }

    static func portForward(type: PortForwardType, bindPort: Int, targetPort: Int) -> [String: Any] {
        [
            "id": UUID().uuidString,
            "type": type.rawValue,
            "bindAddress": "127.0.0.1",
            "bindPort": bindPort,
            "targetAddress": "db.example",
            "targetPort": targetPort
        ]
    }

    static func key(
        id: UUID,
        name: String,
        fingerprint: String? = nil,
        privateKeyData: Data? = nil,
        passphraseData: Data? = nil
    ) -> [String: Any] {
        var key: [String: Any] = [
            "id": id.uuidString,
            "name": name,
            "keyType": "ssh-ed25519",
            "certificateIDs": [Any]()
        ]
        if let fingerprint {
            key["fingerprint"] = fingerprint
        }
        if let privateKeyData {
            key["privateKeyData"] = privateKeyData.base64EncodedString()
        }
        if let passphraseData {
            key["passphraseData"] = passphraseData.base64EncodedString()
        }
        return key
    }

    static func knownHost(
        id: UUID,
        hostname: String,
        port: Int = 22,
        fingerprint: String,
        publicKeyLine: String? = nil,
        createdAt: Date = Date(timeIntervalSince1970: 1_000)
    ) -> [String: Any] {
        var host: [String: Any] = [
            "id": id.uuidString,
            "hostname": hostname,
            "port": port,
            "keyFingerprint": fingerprint,
            "keyType": "ssh-ed25519",
            "createdAt": ISO8601DateFormatter().string(from: createdAt)
        ]
        if let publicKeyLine {
            host["publicKeyLine"] = publicKeyLine
        }
        return host
    }

    static func writeArchive(
        servers: [[String: Any]] = [],
        keys: [[String: Any]] = [],
        knownHosts: [[String: Any]] = [],
        password: String = ArchiveImportFixture.password,
        iterations: Int = ArchiveImportFixture.iterations
    ) throws -> URL {
        let now = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 2_000))
        let payload: [String: Any] = [
            "version": 2,
            "createdAt": now,
            "appVersion": "fixture",
            "servers": servers,
            "keys": keys,
            "certificates": [Any](),
            "knownHosts": knownHosts,
            "workplaces": [Any]()
        ]
        let plaintext = try JSONSerialization.data(withJSONObject: payload)
        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...UInt8.max) })
        let key = SymmetricKey(data: deriveKey(password: password, salt: salt, iterations: iterations))
        let sealed = try XCTUnwrapCombined(AES.GCM.seal(plaintext, using: key).combined)
        let envelope: [String: Any] = [
            "version": 2,
            "createdAt": now,
            "salt": salt.base64EncodedString(),
            "iterations": iterations,
            "sealedBox": sealed.base64EncodedString()
        ]
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("fixture-\(UUID().uuidString).termexarchive")
        try JSONSerialization.data(withJSONObject: envelope).write(to: url, options: .atomic)
        return url
    }

    /// The outer document of an exported archive and its decrypted payload.
    static func readExport(from url: URL, password: String) throws -> (document: [String: Any], payload: [String: Any]) {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        guard let document = object as? [String: Any],
              let envelope = document["envelope"] as? [String: Any],
              let salt = (envelope["salt"] as? String).flatMap({ Data(base64Encoded: $0) }),
              let iterations = envelope["iterations"] as? Int,
              let sealed = (envelope["sealedBox"] as? String).flatMap({ Data(base64Encoded: $0) })
        else { throw CocoaError(.coderInvalidValue) }
        let key = SymmetricKey(data: deriveKey(password: password, salt: salt, iterations: iterations))
        let plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key)
        guard let payload = try JSONSerialization.jsonObject(with: plaintext) as? [String: Any] else {
            throw CocoaError(.coderInvalidValue)
        }
        return (document, payload)
    }

    @MainActor
    static func makeContext() throws -> ModelContext {
        let schema = Schema(TermexModelSchemas.syncedModelTypes + TermexModelSchemas.localModelTypes)
        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: true,
            cloudKitDatabase: .none
        )
        return ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
    }

    private static func XCTUnwrapCombined(_ data: Data?) throws -> Data {
        guard let data else { throw CocoaError(.coderInvalidValue) }
        return data
    }

    private static func deriveKey(password: String, salt: Data, iterations: Int) -> Data {
        let passwordData = Data(password.utf8)
        var derived = Data(count: 32)
        _ = derived.withUnsafeMutableBytes { derivedBytes in
            passwordData.withUnsafeBytes { passwordBytes in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.bindMemory(to: Int8.self).baseAddress,
                        passwordData.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        derivedBytes.bindMemory(to: UInt8.self).baseAddress,
                        32
                    )
                }
            }
        }
        return derived
    }
}

/// In-memory secure store that records deletes.
final class ArchiveImportMemoryStore: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]
    private var deleted: [String] = []

    func seed(_ id: String, _ value: String) {
        lock.withLock { storage[id] = Data(value.utf8) }
    }

    func value(_ id: String) -> String? {
        lock.withLock { storage[id].map { String(decoding: $0, as: UTF8.self) } }
    }

    var deletedIDs: [String] {
        lock.withLock { deleted }
    }

    var adapter: SecureStoreAdapter {
        SecureStoreAdapter(
            read: { [self] id in lock.withLock { storage[id] } },
            presenceStatus: { [self] id in lock.withLock { storage[id] == nil ? .missing : .present } },
            save: { [self] id, data in lock.withLock { storage[id] = data } },
            saveSensitive: { [self] id, data in lock.withLock { storage[id] = data } },
            delete: { [self] id in
                lock.withLock {
                    deleted.append(id)
                    storage.removeValue(forKey: id)
                }
            }
        )
    }
}
