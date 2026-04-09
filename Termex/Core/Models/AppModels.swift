import Foundation
import SwiftData

// Shared coders avoid repeated allocation in computed properties
private let sharedJSONEncoder = JSONEncoder()
private let sharedJSONDecoder = JSONDecoder()

struct KnownHostEndpointKey: Codable, Hashable, Sendable {
    var hostname: String
    var port: Int

    init(hostname: String, port: Int) {
        self.hostname = hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.port = port
    }
}

enum PortForwardType: String, Codable, CaseIterable, Identifiable {
    case local
    case remote
    case dynamic

    var id: String { rawValue }

    var label: String {
        switch self {
        case .local: return "Local"
        case .remote: return "Remote"
        case .dynamic: return "Dynamic"
        }
    }
}

struct PortForwardConfig: Codable, Identifiable, Equatable {
    var id: UUID
    var type: PortForwardType
    var bindAddress: String
    var bindPort: Int
    var targetAddress: String
    var targetPort: Int

    init(
        id: UUID = UUID(),
        type: PortForwardType = .local,
        bindAddress: String = "127.0.0.1",
        bindPort: Int = 0,
        targetAddress: String = "127.0.0.1",
        targetPort: Int = 0
    ) {
        self.id = id
        self.type = type
        self.bindAddress = bindAddress
        self.bindPort = bindPort
        self.targetAddress = targetAddress
        self.targetPort = targetPort
    }

    var summary: String {
        switch type {
        case .local:
            return "L \(bindAddress):\(bindPort) → \(targetAddress):\(targetPort)"
        case .remote:
            return "R \(bindAddress):\(bindPort) → \(targetAddress):\(targetPort)"
        case .dynamic:
            return "D \(bindAddress):\(bindPort)"
        }
    }
}

@Model
final class ServerProfile {
    var id: UUID
    var name: String
    var hostname: String
    var port: Int
    var username: String
    var passwordKeychainID: String?
    var authModeRaw: String
    var preferredKeyIDsData: Data?
    var preferredCertificateIDsData: Data?
    var identitiesOnly: Bool
    var portForwardsData: Data?
    var jumpHostID: UUID?
    var usePersistentTmux: Bool
    var tmuxWorkingDirectory: String?
    var startupCommand: String?

    init(
        id: UUID = UUID(),
        name: String,
        hostname: String,
        port: Int = 22,
        username: String,
        passwordKeychainID: String? = nil,
        authModeRaw: String = AuthMode.password.rawValue,
        preferredKeyIDsData: Data? = nil,
        preferredCertificateIDsData: Data? = nil,
        identitiesOnly: Bool = false,
        portForwardsData: Data? = nil,
        jumpHostID: UUID? = nil,
        usePersistentTmux: Bool = false,
        tmuxWorkingDirectory: String? = nil,
        startupCommand: String? = nil
    ) {
        self.id = id
        self.name = name
        self.hostname = hostname
        self.port = port
        self.username = username
        self.passwordKeychainID = passwordKeychainID
        self.authModeRaw = authModeRaw
        self.preferredKeyIDsData = preferredKeyIDsData
        self.preferredCertificateIDsData = preferredCertificateIDsData
        self.identitiesOnly = identitiesOnly
        self.portForwardsData = portForwardsData
        self.jumpHostID = jumpHostID
        self.usePersistentTmux = usePersistentTmux
        self.tmuxWorkingDirectory = tmuxWorkingDirectory
        self.startupCommand = startupCommand
    }

    var displayName: String {
        name.isEmpty ? hostname : name
    }

    var authMode: AuthMode {
        get { AuthMode(rawValue: authModeRaw) ?? .password }
        set { authModeRaw = newValue.rawValue }
    }

    var preferredKeyIDs: [String] {
        get {
            guard let data = preferredKeyIDsData else { return [] }
            return (try? sharedJSONDecoder.decode([String].self, from: data)) ?? []
        }
        set {
            preferredKeyIDsData = try? sharedJSONEncoder.encode(newValue)
        }
    }

    var preferredCertificateIDs: [UUID] {
        get {
            guard let data = preferredCertificateIDsData else { return [] }
            return (try? sharedJSONDecoder.decode([UUID].self, from: data)) ?? []
        }
        set {
            preferredCertificateIDsData = try? sharedJSONEncoder.encode(newValue)
        }
    }

    var portForwards: [PortForwardConfig] {
        get {
            guard let data = portForwardsData else { return [] }
            return (try? sharedJSONDecoder.decode([PortForwardConfig].self, from: data)) ?? []
        }
        set {
            portForwardsData = try? sharedJSONEncoder.encode(newValue)
        }
    }


    @discardableResult
    func removeStaleKeyID(_ keyID: String) -> Bool {
        let existing = preferredKeyIDs
        let filtered = existing.filter { $0 != keyID }
        guard filtered.count != existing.count else { return false }
        preferredKeyIDs = filtered
        return true
    }

    @discardableResult
    func retainOnlyPreferredKeyIDs(_ validIDs: Set<String>) -> Int {
        let existing = preferredKeyIDs
        let filtered = existing.filter { validIDs.contains($0) }
        let removed = existing.count - filtered.count
        if removed > 0 {
            preferredKeyIDs = filtered
        }
        return removed
    }

    @discardableResult
    func removePreferredCertificateID(_ certificateID: UUID) -> Bool {
        let existing = preferredCertificateIDs
        let filtered = existing.filter { $0 != certificateID }
        guard filtered.count != existing.count else { return false }
        preferredCertificateIDs = filtered
        return true
    }

    @discardableResult
    func retainOnlyPreferredCertificateIDs(_ validIDs: Set<UUID>) -> Int {
        let existing = preferredCertificateIDs
        let filtered = existing.filter { validIDs.contains($0) }
        let removed = existing.count - filtered.count
        if removed > 0 {
            preferredCertificateIDs = filtered
        }
        return removed
    }

    @discardableResult
    func clearJumpHost(matching serverID: UUID) -> Bool {
        guard jumpHostID == serverID else { return false }
        jumpHostID = nil
        return true
    }
}

enum AuthMode: String, CaseIterable, Identifiable {
    case password
    case key
    case auto

    var id: String { rawValue }
}

@Model
final class KeyRecord {
    var id: UUID
    var name: String
    var keyType: String
    var keychainID: String
    var passphraseKeychainID: String?
    var publicKeyData: Data?
    var fingerprint: String?
    var comment: String?
    var certificateIDsData: Data?

    init(
        id: UUID = UUID(),
        name: String,
        keyType: String,
        keychainID: String,
        passphraseKeychainID: String? = nil,
        publicKeyData: Data? = nil,
        fingerprint: String? = nil,
        comment: String? = nil,
        certificateIDsData: Data? = nil
    ) {
        self.id = id
        self.name = name
        self.keyType = keyType
        self.keychainID = keychainID
        self.passphraseKeychainID = passphraseKeychainID
        self.publicKeyData = publicKeyData
        self.fingerprint = fingerprint
        self.comment = comment
        self.certificateIDsData = certificateIDsData
    }

    var displayName: String {
        name.isEmpty ? keyType : name
    }

    var certificateIDs: [UUID] {
        get {
            guard let data = certificateIDsData else { return [] }
            return (try? sharedJSONDecoder.decode([UUID].self, from: data)) ?? []
        }
        set {
            certificateIDsData = try? sharedJSONEncoder.encode(newValue)
        }
    }
}

@Model
final class CertificateRecord {
    var id: UUID
    var name: String
    var certType: String
    var publicKeyData: Data
    var fingerprint: String?
    var comment: String?
    var principalsData: Data?
    var validAfter: Date?
    var validBefore: Date?
    var signerKeyID: String?

    init(
        id: UUID = UUID(),
        name: String,
        certType: String,
        publicKeyData: Data,
        fingerprint: String? = nil,
        comment: String? = nil,
        principalsData: Data? = nil,
        validAfter: Date? = nil,
        validBefore: Date? = nil,
        signerKeyID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.certType = certType
        self.publicKeyData = publicKeyData
        self.fingerprint = fingerprint
        self.comment = comment
        self.principalsData = principalsData
        self.validAfter = validAfter
        self.validBefore = validBefore
        self.signerKeyID = signerKeyID
    }

    var displayName: String {
        name.isEmpty ? certType : name
    }

    var principals: [String] {
        get {
            guard let data = principalsData else { return [] }
            return (try? sharedJSONDecoder.decode([String].self, from: data)) ?? []
        }
        set {
            principalsData = try? sharedJSONEncoder.encode(newValue)
        }
    }
}

@Model
final class KnownHostRecord {
    @Attribute(.unique) var id: UUID
    var hostname: String
    var port: Int
    var keyFingerprint: String
    var keyType: String
    var createdAt: Date

    init(
        id: UUID = UUID(),
        hostname: String,
        port: Int,
        keyFingerprint: String,
        keyType: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.hostname = hostname
        self.port = port
        self.keyFingerprint = keyFingerprint
        self.keyType = keyType
        self.createdAt = createdAt
    }

    static func endpointKey(hostname: String, port: Int) -> KnownHostEndpointKey {
        KnownHostEndpointKey(hostname: hostname, port: port)
    }

    var endpointKey: KnownHostEndpointKey {
        Self.endpointKey(hostname: hostname, port: port)
    }
}

@Model
final class Workplace {
    var id: UUID
    var name: String
    var serverIDsData: Data

    init(
        id: UUID = UUID(),
        name: String,
        serverIDsData: Data = Data()
    ) {
        self.id = id
        self.name = name
        self.serverIDsData = serverIDsData
    }

    var serverIDs: [UUID] {
        get {
            (try? sharedJSONDecoder.decode([UUID].self, from: serverIDsData)) ?? []
        }
        set {
            serverIDsData = (try? sharedJSONEncoder.encode(newValue)) ?? Data()
        }
    }


    @discardableResult
    func removeServerID(_ serverID: UUID) -> Bool {
        let existing = serverIDs
        let filtered = existing.filter { $0 != serverID }
        guard filtered.count != existing.count else { return false }
        serverIDs = filtered
        return true
    }

    @discardableResult
    func retainOnlyServerIDs(_ validIDs: Set<UUID>) -> Int {
        let existing = serverIDs
        let filtered = existing.filter { validIDs.contains($0) }
        let removed = existing.count - filtered.count
        if removed > 0 {
            serverIDs = filtered
        }
        return removed
    }
}

@Model
final class Snippet {
    var id: UUID
    var name: String
    var command: String
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        command: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.createdAt = createdAt
    }

    var displayName: String {
        name.isEmpty ? command.prefix(30) + (command.count > 30 ? "..." : "") : name
    }
}
