import Foundation
import SwiftData

@Model
final class TransferRecord {
    enum Kind: String, Codable {
        case upload
        case download
    }

    enum State: String, Codable {
        case queued
        case running
        case completedVerified
        case completedUnverified
        case failed
        case cancelled
    }

    @Attribute(.unique) var id: UUID
    var serverID: String
    var kind: Kind
    var localPath: String
    var remotePath: String
    var bytesTotal: Int64
    var bytesTransferred: Int64
    var state: State
    var failureReason: String?
    var sha256Local: String?
    var sha256Remote: String?
    var createdAt: Date
    var finishedAt: Date?
    var batchID: UUID
    var batchSize: Int

    init(
        id: UUID = UUID(),
        serverID: String,
        kind: Kind,
        localPath: String,
        remotePath: String,
        bytesTotal: Int64,
        createdAt: Date = .now
    ) {
        self.id = id
        self.serverID = serverID
        self.kind = kind
        self.localPath = localPath
        self.remotePath = remotePath
        self.bytesTotal = bytesTotal
        self.bytesTransferred = 0
        self.state = .queued
        self.createdAt = createdAt
        self.batchID = UUID()
        self.batchSize = 1
    }
}
