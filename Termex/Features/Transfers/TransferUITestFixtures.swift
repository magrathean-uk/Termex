import Foundation

enum TransferUITestFixtures {
    private static let demoServerID = "ui-test-demo"

    static var isEnabled: Bool {
        UITestBootstrap.seedsTransfers
    }

    @MainActor
    static func includes(_ record: TransferRecord, serverFilter: String?) -> Bool {
        guard let serverFilter else { return true }
        return record.serverID == serverFilter || (isEnabled && record.serverID == demoServerID)
    }

    @MainActor
    static var active: [TransferRecord] { active(isEnabled: isEnabled) }

    @MainActor
    static var recent: [TransferRecord] { recent(isEnabled: isEnabled) }

    @MainActor
    static func active(isEnabled: Bool) -> [TransferRecord] {
        #if DEBUG
        isEnabled ? seededActive : []
        #else
        []
        #endif
    }

    @MainActor
    static func recent(isEnabled: Bool) -> [TransferRecord] {
        #if DEBUG
        isEnabled ? seededRecent : []
        #else
        []
        #endif
    }

    #if DEBUG
    // Made once: a view reads these on every update, and a record with a new
    // identifier would count as another transfer.
    @MainActor
    private static let seededActive: [TransferRecord] = {
        let record = TransferRecord(
            serverID: demoServerID,
            kind: .upload,
            localPath: "/tmp/upload-demo.bin",
            remotePath: "~/upload-demo.bin",
            bytesTotal: 100,
            createdAt: Date()
        )
        record.state = .running
        record.bytesTransferred = 37
        return [record]
    }()

    @MainActor
    private static let seededRecent: [TransferRecord] = {
        let verified = TransferRecord(
            serverID: demoServerID,
            kind: .download,
            localPath: finishedDownload.path,
            remotePath: "~/verified.log",
            bytesTotal: 4096,
            createdAt: Date().addingTimeInterval(-60)
        )
        verified.state = .completedVerified
        verified.bytesTransferred = 4096
        verified.finishedAt = Date().addingTimeInterval(-50)

        let failed = TransferRecord(
            serverID: demoServerID,
            kind: .upload,
            localPath: "/tmp/failed.tar",
            remotePath: "~/failed.tar",
            bytesTotal: 2048,
            createdAt: Date().addingTimeInterval(-120)
        )
        failed.state = .failed
        failed.bytesTransferred = 1024
        failed.failureReason = "network lost"
        failed.finishedAt = Date().addingTimeInterval(-110)
        return [verified, failed]
    }()

    /// A real file, so that the row of the finished download offers what a real one does.
    private static let finishedDownload: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("verified.log")
        try? Data(repeating: UInt8(ascii: "."), count: 4096).write(to: url)
        return url
    }()
    #endif
}
