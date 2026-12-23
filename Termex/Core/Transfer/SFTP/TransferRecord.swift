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

extension TransferRecord.State {
    /// Waiting for its turn, running or reconnecting: the queue has it.
    var isInProgress: Bool {
        switch self {
        case .queued, .running, .retrying: true
        case .paused, .resumable, .completedVerified, .completedUnverified, .failed, .cancelled: false
        }
    }

    /// In progress, or paused with work left.
    var isUnfinished: Bool {
        switch self {
        case .queued, .running, .retrying, .paused, .resumable: true
        case .completedVerified, .completedUnverified, .failed, .cancelled: false
        }
    }
}

extension TransferRecord {
    /// `failureReason` of a download that is complete but could not be checked.
    static let uncheckedReason = "This server has no tool to check the copy with."
    static let keptBothReason =
        "This server has no tool to check the copy with, so the existing file was kept and the new one was saved beside it."

    /// False for an upload whose staged copy is gone, for example after a
    /// cancel: there is nothing left to send. Also false for a download that
    /// the server cannot check, because another one would end the same way.
    var canRetry: Bool {
        guard kind == .download else { return FileManager.default.fileExists(atPath: localPath) }
        return state != .completedUnverified
            || (failureReason != Self.uncheckedReason && failureReason != Self.keptBothReason)
    }

    /// A finished folder that left something out; `failureReason` says what.
    var isIncompleteCopy: Bool {
        guard state == .completedUnverified, let failureReason else { return false }
        return failureReason != Self.uncheckedReason && failureReason != Self.keptBothReason
    }

    /// The finished download, a file or a folder. Nil when the transfer is not
    /// a finished download, or when the user has moved or deleted the file.
    func downloadedFileURL() -> URL? {
        guard kind == .download, state == .completedVerified || state == .completedUnverified else { return nil }
        let path = AppContainerPath.current(localPath)
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }
}
