import Foundation
import Security

// MARK: - Keychain Helper

enum KeychainHelper {
    static func save(id: String, data: Data) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: id,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]

        SecItemDelete(query as CFDictionary)
        let status = SecItemAdd(query as CFDictionary, nil)

        if status != errSecSuccess {
            throw KeychainError.saveFailed(status)
        }
    }

    static func read(id: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: id,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecSuccess {
            return result as? Data
        }
        return nil
    }

    static func delete(id: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: id
        ]
        SecItemDelete(query as CFDictionary)
    }

    enum KeychainError: Error {
        case saveFailed(OSStatus)
    }
}

@preconcurrency enum AuthMethod: Codable, Equatable, Hashable {
    case password(keychainID: String)
    case keyFile(path: String, passphraseKeychainID: String?)
    case keyData(keychainID: String, passphraseKeychainID: String?)
    case agent(keychainIDs: [String])
    case none

    private enum CodingKeys: String, CodingKey {
        case password, keyFile, keyData, agent, none
    }

    private enum PassphraseCodingKeys: String, CodingKey {
        case id, passphraseID
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .password(let id):
            hasher.combine(0)
            hasher.combine(id)
        case .keyFile(let path, let passphraseID):
            hasher.combine(1)
            hasher.combine(path)
            hasher.combine(passphraseID)
        case .keyData(let id, let passphraseID):
            hasher.combine(2)
            hasher.combine(id)
            hasher.combine(passphraseID)
        case .agent(let ids):
            hasher.combine(3)
            hasher.combine(ids)
        case .none:
            hasher.combine(4)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .password(let id):
            try container.encode(id, forKey: .password)
        case .keyFile(let path, let passphraseID):
            var nested = container.nestedContainer(keyedBy: PassphraseCodingKeys.self, forKey: .keyFile)
            try nested.encode(path, forKey: .id)
            try nested.encodeIfPresent(passphraseID, forKey: .passphraseID)
        case .keyData(let id, let passphraseID):
            var nested = container.nestedContainer(keyedBy: PassphraseCodingKeys.self, forKey: .keyData)
            try nested.encode(id, forKey: .id)
            try nested.encodeIfPresent(passphraseID, forKey: .passphraseID)
        case .agent(let ids):
            try container.encode(ids, forKey: .agent)
        case .none:
            try container.encode(true, forKey: .none)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try container.decodeIfPresent(String.self, forKey: .password) {
            self = .password(keychainID: id)
        } else if let nested = try? container.nestedContainer(keyedBy: PassphraseCodingKeys.self, forKey: .keyFile) {
            let path = try nested.decode(String.self, forKey: .id)
            let passphraseID = try nested.decodeIfPresent(String.self, forKey: .passphraseID)
            self = .keyFile(path: path, passphraseKeychainID: passphraseID)
        } else if let nested = try? container.nestedContainer(keyedBy: PassphraseCodingKeys.self, forKey: .keyData) {
            let id = try nested.decode(String.self, forKey: .id)
            let passphraseID = try nested.decodeIfPresent(String.self, forKey: .passphraseID)
            self = .keyData(keychainID: id, passphraseKeychainID: passphraseID)
        } else if let ids = try container.decodeIfPresent([String].self, forKey: .agent) {
            self = .agent(keychainIDs: ids)
        } else if container.contains(.none) {
            self = .none
        } else {
            self = .none
        }
    }
}

struct PortForwardRule: Identifiable, Codable, Equatable {
    enum Kind: String, Codable {
        case local
        case remote
        case dynamic
    }

    var id: UUID
    var kind: Kind
    var bindAddress: String
    var bindPort: Int
    var targetHost: String
    var targetPort: Int
    var isEnabled: Bool

    init(
        id: UUID = UUID(),
        kind: Kind,
        bindAddress: String = "127.0.0.1",
        bindPort: Int,
        targetHost: String,
        targetPort: Int,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.bindAddress = bindAddress
        self.bindPort = bindPort
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.isEnabled = isEnabled
    }
}

struct HostConfig: Identifiable, Codable, Equatable {
    var id: UUID
    var displayName: String
    var hostname: String
    var port: Int
    var username: String
    var authMethod: AuthMethod
    var agentForwardingEnabled: Bool
    var jumpHostID: UUID?
    var portForwardRules: [PortForwardRule]
    var publicKeyKeychainID: String?
    var publicKeyName: String?
    var publicKeyFingerprint: String?
    var distro: DistroFamily?

    init(
        id: UUID = UUID(),
        displayName: String,
        hostname: String,
        port: Int = 22,
        username: String,
        authMethod: AuthMethod = .none,
        agentForwardingEnabled: Bool = true,
        jumpHostID: UUID? = nil,
        portForwardRules: [PortForwardRule] = [],
        publicKeyKeychainID: String? = nil,
        publicKeyName: String? = nil,
        publicKeyFingerprint: String? = nil,
        distro: DistroFamily? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.hostname = hostname
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.agentForwardingEnabled = agentForwardingEnabled
        self.jumpHostID = jumpHostID
        self.portForwardRules = portForwardRules
        self.publicKeyKeychainID = publicKeyKeychainID
        self.publicKeyName = publicKeyName
        self.publicKeyFingerprint = publicKeyFingerprint
        self.distro = distro
    }
}

enum ConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case error(message: String)
}

enum DistroFamily: String, Codable, CaseIterable, Identifiable {
    case debian
    case ubuntu
    case fedora
    case rhel
    case suse
    case opensuse
    case arch
    case manjaro

    var id: String { rawValue }

    init?(rawValue: String) {
        switch rawValue.lowercased() {
        case "centos", "almalinux", "rocky", "rhel":
            self = .rhel
        case "pop", "mint", "elementary", "ubuntu":
            self = .ubuntu
        case "sled", "suse":
            self = .suse
        case "debian":
            self = .debian
        case "fedora":
            self = .fedora
        case "opensuse":
            self = .opensuse
        case "arch":
            self = .arch
        case "manjaro":
            self = .manjaro
        default:
            return nil
        }
    }

    var displayName: String {
        switch self {
        case .debian: return "Debian"
        case .ubuntu: return "Ubuntu"
        case .fedora: return "Fedora"
        case .rhel: return "RHEL"
        case .suse: return "SUSE"
        case .opensuse: return "openSUSE"
        case .arch: return "Arch"
        case .manjaro: return "Manjaro"
        }
    }

    static func detect(from output: String) -> DistroFamily? {
        let lines = output.split(separator: "\n")
        var props: [String: String] = [:]

        for line in lines {
            let parts = line.split(separator: "=", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"")))
            }
            if parts.count == 2 {
                props[parts[0]] = parts[1].lowercased()
            }
        }

        if let id = props["ID"] {
            if id.contains("ubuntu") { return .ubuntu }
            if id.contains("debian") { return .debian }
            if id.contains("almalinux") || id.contains("rocky") || id.contains("centos") || id.contains("rhel") { return .rhel }
            if id.contains("fedora") { return .fedora }
            if id.contains("opensuse") { return .opensuse }
            if id.contains("suse") || id.contains("sled") { return .suse }
            if id.contains("manjaro") { return .manjaro }
            if id.contains("arch") { return .arch }
            if id.contains("pop") || id.contains("mint") || id.contains("elementary") { return .ubuntu }
        }

        let lower = output.lowercased()
        if lower.contains("ubuntu") { return .ubuntu }
        if lower.contains("almalinux") || lower.contains("rocky") || lower.contains("centos") { return .rhel }
        if lower.contains("fedora") { return .fedora }
        if lower.contains("debian") { return .debian }
        if lower.contains("rhel") || lower.contains("red hat") { return .rhel }
        if lower.contains("opensuse") { return .opensuse }
        if lower.contains("suse") || lower.contains("sled") { return .suse }
        if lower.contains("manjaro") { return .manjaro }
        if lower.contains("arch") { return .arch }
        if lower.contains("pop") || lower.contains("mint") || lower.contains("elementary") { return .ubuntu }

        return nil
    }
}
