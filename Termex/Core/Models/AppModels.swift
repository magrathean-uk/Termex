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

enum ConnectionTransport: String, Codable, CaseIterable, Identifiable {
    case ssh
    case mosh
    case eternalTerminal
    case local

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ssh: return "SSH"
        case .mosh: return "Mosh"
        case .eternalTerminal: return "Eternal Terminal"
        case .local: return "Local"
        }
    }
}

enum TerminalTextEncoding: String, Codable, CaseIterable, Identifiable {
    case utf8
    case isoLatin1

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .utf8: return "UTF-8"
        case .isoLatin1: return "ISO Latin 1"
        }
    }
}

struct ServerEnvironmentVariable: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var key: String
    var value: String
    var enabled: Bool

    init(id: UUID = UUID(), key: String, value: String, enabled: Bool = true) {
        self.id = id
        self.key = key
        self.value = value
        self.enabled = enabled
    }
}

@Model
final class ServerProfile {
    var id: UUID = UUID()
    var name: String = ""
    var hostname: String = ""
    var port: Int = 22
    var username: String = ""
    var passwordKeychainID: String?
    var authModeRaw: String = AuthMode.password.rawValue
    var preferredKeyIDsData: Data?
    var preferredCertificateIDsData: Data?
    var identitiesOnly: Bool = false
    var portForwardsData: Data?
    var jumpHostID: UUID?
    var usePersistentTmux: Bool = false
    var tmuxWorkingDirectory: String?
    var startupCommand: String?
    var startupSnippetIDsData: Data?
    var startupSnippetCommandsData: Data?
    var environmentVariablesData: Data?
    var connectionTransportRaw: String?
    var terminalTypeOverride: String?
    var textEncodingRaw: String?
    var mouseReportingOverride: Bool?
    var optionAsMetaOverride: Bool?
    var deleteSendsBackspaceOverride: Bool?
    var forceLineModeOverride: Bool?
    var allowClipboardWritingOverride: Bool?
    var closeOnDisconnectOverride: Bool?
    var keepAliveIntervalOverride: Int?
    var sshfpCheckOverride: Bool?
    var agentForwardingOverride: Bool?
    /// Pinned to the top of the server list. Defaulted for CloudKit-additive safety.
    var isFavorite: Bool = false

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
        startupCommand: String? = nil,
        startupSnippetIDsData: Data? = nil,
        startupSnippetCommandsData: Data? = nil,
        environmentVariablesData: Data? = nil,
        connectionTransportRaw: String? = nil,
        terminalTypeOverride: String? = nil,
        textEncodingRaw: String? = nil,
        mouseReportingOverride: Bool? = nil,
        optionAsMetaOverride: Bool? = nil,
        deleteSendsBackspaceOverride: Bool? = nil,
        forceLineModeOverride: Bool? = nil,
        allowClipboardWritingOverride: Bool? = nil,
        closeOnDisconnectOverride: Bool? = nil,
        keepAliveIntervalOverride: Int? = nil,
        sshfpCheckOverride: Bool? = nil,
        agentForwardingOverride: Bool? = nil,
        isFavorite: Bool = false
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
        self.startupSnippetIDsData = startupSnippetIDsData
        self.startupSnippetCommandsData = startupSnippetCommandsData
        self.environmentVariablesData = environmentVariablesData
        self.connectionTransportRaw = connectionTransportRaw
        self.terminalTypeOverride = terminalTypeOverride
        self.textEncodingRaw = textEncodingRaw
        self.mouseReportingOverride = mouseReportingOverride
        self.optionAsMetaOverride = optionAsMetaOverride
        self.deleteSendsBackspaceOverride = deleteSendsBackspaceOverride
        self.forceLineModeOverride = forceLineModeOverride
        self.allowClipboardWritingOverride = allowClipboardWritingOverride
        self.closeOnDisconnectOverride = closeOnDisconnectOverride
        self.keepAliveIntervalOverride = keepAliveIntervalOverride
        self.sshfpCheckOverride = sshfpCheckOverride
        self.agentForwardingOverride = agentForwardingOverride
        self.isFavorite = isFavorite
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

    var startupSnippetIDs: [UUID] {
        get {
            guard let data = startupSnippetIDsData else { return [] }
            return (try? sharedJSONDecoder.decode([UUID].self, from: data)) ?? []
        }
        set {
            startupSnippetIDsData = try? sharedJSONEncoder.encode(newValue)
        }
    }

    var startupSnippetCommands: [String] {
        get {
            guard let data = startupSnippetCommandsData else { return [] }
            return (try? sharedJSONDecoder.decode([String].self, from: data)) ?? []
        }
        set {
            startupSnippetCommandsData = try? sharedJSONEncoder.encode(newValue)
        }
    }

    var environmentVariables: [ServerEnvironmentVariable] {
        get {
            guard let data = environmentVariablesData else { return [] }
            return (try? sharedJSONDecoder.decode([ServerEnvironmentVariable].self, from: data)) ?? []
        }
        set {
            environmentVariablesData = try? sharedJSONEncoder.encode(newValue)
        }
    }

    var connectionTransport: ConnectionTransport {
        get { ConnectionTransport(rawValue: connectionTransportRaw ?? "") ?? .ssh }
        set { connectionTransportRaw = newValue == .ssh ? nil : newValue.rawValue }
    }

    var textEncoding: TerminalTextEncoding? {
        get {
            guard let textEncodingRaw else { return nil }
            return TerminalTextEncoding(rawValue: textEncodingRaw)
        }
        set {
            textEncodingRaw = newValue?.rawValue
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
    var id: UUID = UUID()
    var name: String = ""
    var keyType: String = ""
    var keychainID: String = ""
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
    var id: UUID = UUID()
    var name: String = ""
    var certType: String = ""
    var publicKeyData: Data = Data()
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
    var id: UUID = UUID()
    var hostname: String = ""
    var port: Int = 22
    var keyFingerprint: String = ""
    var keyType: String = ""
    var publicKeyLine: String?
    var createdAt: Date = Date()

    init(
        id: UUID = UUID(),
        hostname: String,
        port: Int,
        keyFingerprint: String,
        keyType: String,
        publicKeyLine: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.hostname = hostname
        self.port = port
        self.keyFingerprint = keyFingerprint
        self.keyType = keyType
        self.publicKeyLine = publicKeyLine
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
final class SessionLogEntry {
    var id: UUID = UUID()
    var serverID: UUID
    var hostname: String
    var title: String
    var transcript: String
    var comment: String
    var isBookmarked: Bool
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        serverID: UUID,
        hostname: String,
        title: String,
        transcript: String,
        comment: String = "",
        isBookmarked: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.serverID = serverID
        self.hostname = hostname
        self.title = title
        self.transcript = transcript
        self.comment = comment
        self.isBookmarked = isBookmarked
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

@Model
final class Workplace {
    var id: UUID = UUID()
    var name: String = ""
    var serverIDsData: Data = Data()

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
    var id: UUID = UUID()
    var name: String = ""
    var command: String = ""
    var createdAt: Date = Date()
    var sortOrderValue: Int? = 0
    var insertModeRaw: String? = SnippetInsertMode.send.rawValue
    var sendModeRaw: String? = SnippetSendMode.enter.rawValue

    init(
        id: UUID = UUID(),
        name: String,
        command: String,
        createdAt: Date = Date(),
        sortOrder: Int = 0,
        insertModeRaw: String = SnippetInsertMode.send.rawValue,
        sendModeRaw: String = SnippetSendMode.enter.rawValue
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.createdAt = createdAt
        self.sortOrderValue = sortOrder
        self.insertModeRaw = insertModeRaw
        self.sendModeRaw = sendModeRaw
    }

    var displayName: String {
        name.isEmpty ? command.prefix(30) + (command.count > 30 ? "..." : "") : name
    }

    var insertMode: SnippetInsertMode {
        get { SnippetInsertMode(rawValue: insertModeRaw ?? "") ?? .send }
        set { insertModeRaw = newValue.rawValue }
    }

    var sendMode: SnippetSendMode {
        get { SnippetSendMode(rawValue: sendModeRaw ?? "") ?? .enter }
        set { sendModeRaw = newValue.rawValue }
    }

    var sortOrder: Int {
        get { sortOrderValue ?? 0 }
        set { sortOrderValue = newValue }
    }
}

enum SnippetInsertMode: String, Codable, CaseIterable, Identifiable {
    case insert
    case send

    var id: String { rawValue }

    var label: String {
        switch self {
        case .insert: return "Insert"
        case .send: return "Send"
        }
    }
}

enum SnippetSendMode: String, Codable, CaseIterable, Identifiable {
    case none
    case enter
    case controlM

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "None"
        case .enter: return "Enter"
        case .controlM: return "Control-M"
        }
    }
}
