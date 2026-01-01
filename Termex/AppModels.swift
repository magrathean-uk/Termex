import Foundation
import SwiftData

@Model
final class ServerRecord {
    @Attribute(.unique) var id: UUID
    var name: String
    var hostname: String
    var port: Int
    var username: String
    var authMethodData: Data
    var agentForwardingEnabled: Bool
    var jumpHostID: UUID?
    var themeID: UUID?
    var fontName: String?
    var fontSize: Double
    var portForwardRulesData: Data
    var publicKeyKeychainID: String?
    var publicKeyName: String?
    var publicKeyFingerprint: String?
    var distroRaw: String?
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        hostname: String,
        port: Int = 22,
        username: String,
        authMethod: AuthMethod = .none,
        agentForwardingEnabled: Bool = true,
        jumpHostID: UUID? = nil,
        themeID: UUID? = nil,
        fontName: String? = nil,
        fontSize: Double = 12,
        portForwardRules: [PortForwardRule] = [],
        publicKeyKeychainID: String? = nil,
        publicKeyName: String? = nil,
        publicKeyFingerprint: String? = nil,
        distroRaw: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.hostname = hostname
        self.port = port
        self.username = username
        self.authMethodData = (try? JSONEncoder().encode(authMethod)) ?? Data()
        self.agentForwardingEnabled = agentForwardingEnabled
        self.jumpHostID = jumpHostID
        self.themeID = themeID
        self.fontName = fontName
        self.fontSize = fontSize
        self.portForwardRulesData = (try? JSONEncoder().encode(portForwardRules)) ?? Data()
        self.publicKeyKeychainID = publicKeyKeychainID
        self.publicKeyName = publicKeyName
        self.publicKeyFingerprint = publicKeyFingerprint
        self.distroRaw = distroRaw
        self.createdAt = createdAt
    }

    var hostConfig: HostConfig {
        let authMethod = (try? JSONDecoder().decode(AuthMethod.self, from: authMethodData)) ?? .none
        let rules = (try? JSONDecoder().decode([PortForwardRule].self, from: portForwardRulesData)) ?? []
        return HostConfig(
            id: id,
            displayName: name,
            hostname: hostname,
            port: port,
            username: username,
            authMethod: authMethod,
            agentForwardingEnabled: agentForwardingEnabled,
            jumpHostID: jumpHostID,
            portForwardRules: rules,
            publicKeyKeychainID: publicKeyKeychainID,
            publicKeyName: publicKeyName,
            publicKeyFingerprint: publicKeyFingerprint,
            distro: distro
        )
    }

    func update(from config: HostConfig) {
        name = config.displayName
        hostname = config.hostname
        port = config.port
        username = config.username
        authMethodData = (try? JSONEncoder().encode(config.authMethod)) ?? Data()
        agentForwardingEnabled = config.agentForwardingEnabled
        jumpHostID = config.jumpHostID
        portForwardRulesData = (try? JSONEncoder().encode(config.portForwardRules)) ?? Data()
        publicKeyKeychainID = config.publicKeyKeychainID
        publicKeyName = config.publicKeyName
        publicKeyFingerprint = config.publicKeyFingerprint
        distro = config.distro
    }

    var distro: DistroFamily? {
        get { distroRaw.flatMap(DistroFamily.init(rawValue:)) }
        set { distroRaw = newValue?.rawValue }
    }
}

@Model
final class ClipRecord {
    @Attribute(.unique) var id: UUID
    var title: String
    var command: String
    var serverID: UUID?
    var createdAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        command: String,
        serverID: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.command = command
        self.serverID = serverID
        self.createdAt = createdAt
    }
}

@Model
final class ThemeRecord {
    @Attribute(.unique) var id: UUID
    var name: String
    var backgroundHex: String
    var foregroundHex: String
    var cursorHex: String
    var ansiPaletteData: Data

    static let defaultANSIPaletteHex: [String] = [
        "000000", "C91B00", "00C200", "C7C400", "0225C7", "C930C7", "00C5C7", "C7C7C7",
        "686868", "FF6E67", "5FFA68", "FFFB67", "6871FF", "FF76FF", "5FFDFF", "FFFFFF"
    ]

    var ansiPaletteHex: [String] {
        get {
            (try? JSONDecoder().decode([String].self, from: ansiPaletteData)) ?? Self.defaultANSIPaletteHex
        }
        set {
            ansiPaletteData = (try? JSONEncoder().encode(newValue)) ?? Data()
        }
    }

    init(
        id: UUID = UUID(),
        name: String,
        backgroundHex: String,
        foregroundHex: String,
        cursorHex: String,
        ansiPaletteHex: [String] = ThemeRecord.defaultANSIPaletteHex
    ) {
        self.id = id
        self.name = name
        self.backgroundHex = backgroundHex
        self.foregroundHex = foregroundHex
        self.cursorHex = cursorHex
        self.ansiPaletteData = (try? JSONEncoder().encode(ansiPaletteHex)) ?? Data()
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
}
