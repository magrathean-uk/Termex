import Foundation
import Crypto

final class SSHAgent {
    struct AgentKey: Identifiable {
        let id: String
        let comment: String
        let material: KeyMaterial
    }

enum KeyMaterial {
        case p256(P256.Signing.PrivateKey)
        case p384(P384.Signing.PrivateKey)
        case p521(P521.Signing.PrivateKey)
        
        var algorithmName: String {
            switch self {
            case .p256:
                return "ecdsa-sha2-nistp256"
            case .p384:
                return "ecdsa-sha2-nistp384"
            case .p521:
                return "ecdsa-sha2-nistp521"
            }
        }

        var curveName: String {
            switch self {
            case .p256:
                return "nistp256"
            case .p384:
                return "nistp384"
            case .p521:
                return "nistp521"
            }
        }

        var publicKeyBytes: Data {
            switch self {
            case .p256(let key):
                return key.publicKey.x963Representation
            case .p384(let key):
                return key.publicKey.x963Representation
            case .p521(let key):
                return key.publicKey.x963Representation
            }
        }
        
        func sign(_ data: Data) throws -> Data {
            switch self {
            case .p256(let key):
                return try key.signature(for: data).rawRepresentation
            case .p384(let key):
                return try key.signature(for: data).rawRepresentation
            case .p521(let key):
                return try key.signature(for: data).rawRepresentation
            }
        }
    }

    private(set) var keys: [AgentKey] = []

    init(keychainIDs: [String]) {
        keys = keychainIDs.compactMap { id in
            guard let data = KeychainHelper.read(id: id),
                  let pem = String(data: data, encoding: .utf8),
                  let material = Self.parseKey(from: pem) else {
                return nil
            }
            return AgentKey(id: id, comment: "Termex Key", material: material)
        }
    }

    init(keyData: [Data]) {
        keys = keyData.compactMap { data in
            guard let pem = String(data: data, encoding: .utf8),
                  let material = Self.parseKey(from: pem) else {
                return nil
            }
            return AgentKey(id: UUID().uuidString, comment: "Termex Key", material: material)
        }
    }

    func identities() -> [AgentKey] {
        keys
    }

    func publicKeyBlob(for key: AgentKey) -> Data {
        var blob = Data()
        blob.append(Self.encodeSSHString(key.material.algorithmName.data(using: .utf8) ?? Data()))
        blob.append(Self.encodeSSHString(key.material.curveName.data(using: .utf8) ?? Data()))
        blob.append(Self.encodeSSHString(key.material.publicKeyBytes))
        return blob
    }

    func key(for keyBlob: Data) -> AgentKey? {
        keys.first { publicKeyBlob(for: $0) == keyBlob }
    }

    func signature(for data: Data, using key: AgentKey) throws -> Data {
        let rawSignature = try key.material.sign(data)
        let (r, s) = Self.splitSignature(rawSignature)

        var signatureBlob = Data()
        signatureBlob.append(Self.encodeSSHString(Self.encodeMPInt(r)))
        signatureBlob.append(Self.encodeSSHString(Self.encodeMPInt(s)))

        var payload = Data()
        payload.append(Self.encodeSSHString(key.material.algorithmName.data(using: .utf8) ?? Data()))
        payload.append(Self.encodeSSHString(signatureBlob))
        return payload
    }

    private static func parseKey(from pem: String) -> KeyMaterial? {
        if let key = try? P256.Signing.PrivateKey(pemRepresentation: pem) {
            return .p256(key)
        }
        if let key = try? P384.Signing.PrivateKey(pemRepresentation: pem) {
            return .p384(key)
        }
        if let key = try? P521.Signing.PrivateKey(pemRepresentation: pem) {
            return .p521(key)
        }
        return nil
    }

    private static func splitSignature(_ raw: Data) -> (Data, Data) {
        let half = raw.count / 2
        let r = raw.prefix(half)
        let s = raw.suffix(half)
        return (Data(r), Data(s))
    }

    private static func encodeSSHString(_ data: Data) -> Data {
        var buffer = Data()
        var length = UInt32(data.count).bigEndian
        buffer.append(Data(bytes: &length, count: MemoryLayout<UInt32>.size))
        buffer.append(data)
        return buffer
    }

    private static func encodeMPInt(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        while bytes.first == 0 && bytes.count > 1 {
            bytes.removeFirst()
        }
        if let first = bytes.first, first & 0x80 != 0 {
            bytes.insert(0, at: 0)
        }
        return Data(bytes)
    }
}
