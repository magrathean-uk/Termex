import Foundation
import SwiftData

/// The records as Termex 2.0.1 stored them. Frozen: it only reads files that earlier
/// versions left behind, so it must not follow changes to the present models. The class
/// names are the entity names in those files.
enum EarlierStoreSchema {
    static var schema: Schema {
        Schema([
            ServerProfile.self,
            KeyRecord.self,
            CertificateRecord.self,
            KnownHostRecord.self,
            Workplace.self,
            Snippet.self,
        ])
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
        /// The default is for 1.x files, which do not have this field.
        var usePersistentTmux: Bool = false
        var tmuxWorkingDirectory: String?
        var startupCommand: String?

        init(
            id: UUID,
            name: String,
            hostname: String,
            port: Int,
            username: String,
            authModeRaw: String,
            identitiesOnly: Bool = false
        ) {
            self.id = id
            self.name = name
            self.hostname = hostname
            self.port = port
            self.username = username
            self.authModeRaw = authModeRaw
            self.identitiesOnly = identitiesOnly
        }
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

        init(id: UUID, name: String, keyType: String, keychainID: String) {
            self.id = id
            self.name = name
            self.keyType = keyType
            self.keychainID = keychainID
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

        init(id: UUID, name: String, certType: String, publicKeyData: Data) {
            self.id = id
            self.name = name
            self.certType = certType
            self.publicKeyData = publicKeyData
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

        init(id: UUID, hostname: String, port: Int, keyFingerprint: String, keyType: String, createdAt: Date) {
            self.id = id
            self.hostname = hostname
            self.port = port
            self.keyFingerprint = keyFingerprint
            self.keyType = keyType
            self.createdAt = createdAt
        }
    }

    @Model
    final class Workplace {
        var id: UUID
        var name: String
        var serverIDsData: Data

        init(id: UUID, name: String, serverIDsData: Data) {
            self.id = id
            self.name = name
            self.serverIDsData = serverIDsData
        }
    }

    @Model
    final class Snippet {
        var id: UUID
        var name: String
        var command: String
        var createdAt: Date

        init(id: UUID, name: String, command: String, createdAt: Date) {
            self.id = id
            self.name = name
            self.command = command
            self.createdAt = createdAt
        }
    }
}
