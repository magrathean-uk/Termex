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
        case paused
        case resumable
        case retrying
        case completedVerified
        case completedUnverified
        case failed
        case cancelled
    }

    @Attribute(.unique) var id: UUID = UUID()
    /// Live throughput readout; not persisted (recomputed each run).
    @Transient var bytesPerSecond: Double = 0
    @Transient var etaSeconds: TimeInterval?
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
        self.resumeOffset = 0
        self.temporaryPath = nil
        self.retryCount = 0
        self.lastErrorAt = nil
        self.isResumable = false
    }
}

extension TransferRecord {
    /// False for an upload whose staged copy is gone, for example after a
    /// cancel: there is nothing left to send.
    var canRetry: Bool {
        kind == .download || FileManager.default.fileExists(atPath: localPath)
    }
}
