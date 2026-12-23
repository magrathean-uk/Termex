import Foundation
import SwiftData
@testable import Termex

/// The stored fields of every model as Termex 2027.1.0 shipped them. Frozen: a store
/// written with these types stands in for the file on a user's device, so they must not
/// follow a change to the app's models.
enum ReleasedStoreSchema {
    static let syncedTypes: [any PersistentModel.Type] = [
        ServerProfile.self, KeyRecord.self, CertificateRecord.self, Workplace.self, Snippet.self,
    ]
    static let localTypes: [any PersistentModel.Type] = [
        KnownHostRecord.self, TransferRecord.self, SessionLogEntry.self,
    ]

    /// The two files of that release, in a folder of the test's own.
    static func makeContainer(in directory: URL) throws -> ModelContainer {
        try ModelContainer(
            for: Schema(syncedTypes + localTypes),
            configurations: [
                ModelConfiguration(
                    "SyncedData",
                    schema: Schema(syncedTypes),
                    url: directory.appendingPathComponent("SyncedData.store"),
                    cloudKitDatabase: .none
                ),
                ModelConfiguration(
                    "LocalData",
                    schema: Schema(localTypes),
                    url: directory.appendingPathComponent("LocalData.store"),
                    cloudKitDatabase: .none
                ),
            ]
        )
    }

    @Model
    final class ServerProfile {
        var id: UUID = UUID()
        var name: String = ""
        var hostname: String = ""
        var port: Int = 22
        var username: String = ""
        var passwordKeychainID: String?
        var authModeRaw: String = "password"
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
        var isFavorite: Bool = false

        init() {}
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

        init() {}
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

        init() {}
    }

    @Model
    final class Workplace {
        var id: UUID = UUID()
        var name: String = ""
        var serverIDsData: Data = Data()

        init() {}
    }

    @Model
    final class Snippet {
        var id: UUID = UUID()
        var name: String = ""
        var command: String = ""
        var createdAt: Date = Date()
        var sortOrderValue: Int? = 0
        var insertModeRaw: String? = "send"
        var sendModeRaw: String? = "enter"

        init() {}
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

        init() {}
    }

    @Model
    final class TransferRecord {
        enum Kind: String, Codable {
            case upload
            case download
        }

        enum State: String, Codable {
            case queued
            case running
            case paused
            case resumable
            case retrying
            case completedVerified
            case completedUnverified
            case failed
            case cancelled
        }

        @Attribute(.unique) var id: UUID = UUID()
        var serverID: String = ""
        var kind: Kind = Kind.upload
        var localPath: String = ""
        var remotePath: String = ""
        var bytesTotal: Int64 = 0
        var bytesTransferred: Int64 = 0
        var state: State = State.queued
        var failureReason: String?
        var sha256Local: String?
        var sha256Remote: String?
        var createdAt: Date = Date()
        var finishedAt: Date?
        var batchID: UUID = UUID()
        var batchSize: Int = 1
        var resumeOffset: Int64 = 0
        var temporaryPath: String?
        var retryCount: Int = 0
        var lastErrorAt: Date?
        var isResumable: Bool = false

        init() {}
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
            serverID: UUID,
            hostname: String,
            title: String,
            transcript: String,
            comment: String,
            isBookmarked: Bool,
            createdAt: Date,
            updatedAt: Date
        ) {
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
}
